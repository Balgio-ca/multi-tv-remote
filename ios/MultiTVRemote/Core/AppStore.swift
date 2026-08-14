// État de l'application.
//
// Le backend est la vérité : l'app ne devine jamais l'état d'une TV, elle le
// relit. C'est le corollaire direct du mute en boucle fermée (server/CLAUDE.md)
// — une bascule locale « optimiste » ferait réapparaître les solos inversés que
// tout le pilotage s'emploie à éviter. Chaque action est donc suivie d'une
// relecture de l'état complet, jamais d'une mutation locale.
//
// Depuis le mode direct (DIRECT-MODE.md), ce magasin ne sait plus QUI exécute :
// il ne connaît que le protocole `TVBackend`. Le serveur Node et le pilotage
// natif sont interchangeables, et les écrans ne voient pas la différence.

import Foundation
import Observation
import UIKit

/// Où en est la liaison avec le backend.
enum ConnectionState: Equatable, Sendable {
    /// Aucune adresse enregistrée : l'app ne peut rien faire tant qu'on n'en a pas.
    /// N'existe qu'en mode serveur — le mode direct n'a rien à configurer.
    case needsSetup
    /// Backend connu, première réponse pas encore arrivée (ou découverte en cours).
    case searching
    case connected
    /// Message déjà rédigé pour l'utilisateur — affichable tel quel.
    case unreachable(String)
}

/// Qui pilote les TV. Persisté : c'est un choix d'installation, pas une session.
nonisolated enum ControlMode: String, CaseIterable, Sendable {
    /// L'app parle aux TV elle-même. Mode principal : rien à installer.
    case direct
    /// L'app parle au serveur Node, qui parle aux TV.
    case server

    var frenchLabel: String {
        switch self {
        case .direct: "Pilotage direct"
        case .server: "Serveur"
        }
    }
}

struct ToastMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let ok: Bool
}

extension ToastMessage {
    init(_ text: String, ok: Bool = false) {
        self.init(id: UUID(), text: text, ok: ok)
    }
}

@Observable
final class AppStore {

    static let shared = AppStore()

    // MARK: - État observé

    private(set) var connection: ConnectionState = .needsSetup
    private(set) var server: ServerState?
    private(set) var catalog: [CatalogType] = []
    private(set) var customScenes: [CustomScene] = []
    var activeRoom: String?
    private(set) var toast: ToastMessage?

    /// Appareils dont l'utilisateur a repoussé la saisie du code de pairing.
    /// Même règle que la PWA : la modale est plein écran, sans oubli possible
    /// elle bloquerait toute l'interface (y compris la suppression de
    /// l'appareil fautif) tant que le pairing n'aboutit pas.
    private(set) var dismissedPairings: Set<String> = []

    /// Client prêt à l'emploi pour les écrans qui gèrent le registre, les scènes
    /// personnalisées et les réglages. `nil` = rien de configuré (mode serveur
    /// sans adresse) ; en pilotage direct il est toujours présent.
    private(set) var api: BackendClient?

    /// Mode de pilotage courant, persisté dans UserDefaults. La valeur ici n'est
    /// qu'un point de départ : `init()` relit le choix enregistré.
    private(set) var mode: ControlMode = .direct

    /// Adresse du serveur, persistée dans UserDefaults. Conservée même en mode
    /// direct : revenir au serveur ne doit pas obliger à la ressaisir.
    var serverURL: URL? {
        get { storedServerURL }
        set { apply(serverURL: newValue) }
    }

    // MARK: - Interne

    private var storedServerURL: URL?

    /// Qui exécute réellement. Dérivé de `api` pour n'avoir qu'une seule source :
    /// deux copies finiraient par diverger le jour où l'une est reconstruite.
    private var backend: (any TVBackend)? { api?.backend }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var wantsPolling = false
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var observesLifecycle = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var didLoadStatics = false
    @ObservationIgnored private var loadingStatics = false

    // Les réponses d'état peuvent revenir dans le désordre (une relance après
    // action double le sondage en cours). Sans ce compteur, une réponse ancienne
    // écraserait la neuve et le VU-mètre repasserait une seconde sur l'état
    // d'avant l'action.
    @ObservationIgnored private var requestSeq = 0
    @ObservationIgnored private var appliedSeq = 0

    private static let urlDefaultsKey = "serverURL"
    private static let modeDefaultsKey = "controlMode"
    private static let pollSeconds = 2.5

    init() {
        if let saved = defaults.string(forKey: Self.urlDefaultsKey),
           let url = URL(string: saved) {
            storedServerURL = url
        }
        // Première installation : pilotage direct. C'est le mode principal du
        // produit et il ne demande rien d'autre que l'app — l'écran « installe
        // Docker sur un NAS » est précisément là qu'on perdait tout le monde.
        // Une installation qui possède déjà une adresse de serveur est en
        // revanche une mise à jour : la basculer en direct lui ferait perdre ses
        // TV sans prévenir, donc on la laisse là où elle était.
        let saved = defaults.string(forKey: Self.modeDefaultsKey).flatMap(ControlMode.init(rawValue:))
        mode = saved ?? (storedServerURL == nil ? .direct : .server)
        rebuildBackend()
    }

    // MARK: - Cycle de vie

    /// Démarre le sondage (2,5 s). Idempotent : appelable à chaque apparition
    /// d'écran sans multiplier les boucles.
    func start() {
        wantsPolling = true
        observeLifecycle()
        syncPolling()
        Task { await self.loadStatics() }
    }

    /// Suspend le sondage. Appelé à la mise en arrière-plan : chaque tour
    /// réveille la radio Wi-Fi pour rien quand l'écran est éteint. En pilotage
    /// direct c'est encore plus vrai — iOS coupe de toute façon les sockets.
    func stop() {
        wantsPolling = false
        pollingTask?.cancel()
        pollingTask = nil
    }

    func refreshNow() async {
        guard let backend else {
            connection = .needsSetup
            return
        }
        requestSeq += 1
        let seq = requestSeq
        do {
            let next = try await backend.snapshot()
            guard seq > appliedSeq else { return }
            appliedSeq = seq
            let wasFailing = failures > 0
            failures = 0
            apply(state: next)
            connection = .connected
            // On sortait du backoff : reprendre la cadence normale tout de
            // suite plutôt que de finir une attente de 30 s déjà entamée.
            if wasFailing { restartPolling() }
        } catch {
            guard seq > appliedSeq else { return }
            appliedSeq = seq
            failures += 1
            // Comme la PWA : on ne déclare la panne qu'au troisième échec
            // d'affilée. Un paquet perdu en Wi-Fi ne doit pas faire clignoter
            // l'écran d'erreur à chaque tour de sonde.
            if failures >= 3 {
                connection = .unreachable(humanMessage(error))
            }
        }
    }

    // MARK: - Mode de pilotage

    /// Bascule direct ↔ serveur. L'état affiché repart de zéro : les TV du mode
    /// précédent n'ont aucune raison d'exister dans l'autre (identifiants,
    /// pièces et appairages sont propres à chaque registre).
    func switchMode(to next: ControlMode) {
        guard next != mode else { return }
        mode = next
        defaults.set(next.rawValue, forKey: Self.modeDefaultsKey)
        rebuildAndReset()
    }

    /// Fabrique du pilotage direct — **seul endroit de l'app qui nomme
    /// l'implémentation**. Quand la vraie couche (ADB + Remote v2) arrivera,
    /// c'est cette ligne qui change, et rien d'autre.
    private func makeDirectBackend() -> any TVBackend {
        DirectBackend()
    }

    // MARK: - Actions

    func fire(_ scene: SceneItem) async {
        guard let backend else { return show("Aucun serveur configuré") }
        Haptics.tap()
        do {
            let result = try await backend.runScene(id: scene.id)
            // Best-effort : une TV hors ligne n'annule pas les autres. On liste
            // les erreurs par appareil, telles que le pilote les a rédigées.
            // Rien à signaler = pas de second retour haptique : la réponse
            // arrive parfois en 50 ms et les deux vibrations se confondraient.
            if !result.errors.isEmpty {
                Haptics.warning()
                show(result.errors.map { "\($0.device) : \($0.error)" }.joined(separator: " · "))
            }
        } catch {
            Haptics.warning()
            show(humanMessage(error))
        }
        await refreshNow()
    }

    func press(_ device: DeviceState, _ key: RemoteKey) async {
        guard let backend else { return show("Aucun serveur configuré") }
        Haptics.tap()
        do {
            try await backend.press(device: device.id, key: key)
        } catch {
            Haptics.warning()
            show(humanMessage(error))
        }
        await refreshNow()
    }

    /// Coupe / rétablit le son. C'est une simple touche : la décision (lire →
    /// écrire une valeur absolue → vérifier) appartient au backend, seul endroit
    /// où elle peut être atomique vis-à-vis du verrou de l'appareil. L'app ne
    /// passe surtout pas par `setMuted` avec l'état qu'elle croit connaître :
    /// il date du dernier sondage, et décider dessus, c'est le TOCTOU que
    /// server/CLAUDE.md interdit.
    func toggleMute(_ device: DeviceState) async {
        await press(device, .mute)
    }

    func connectADB(_ device: DeviceState) async {
        guard let backend else { return show("Aucun serveur configuré") }
        Haptics.tap()
        show("Connexion…", ok: true)
        do {
            let result = try await backend.reconnect(device: device.id)
            // Mêmes libellés que la PWA : ce sont des consignes d'action, pas
            // des codes d'état, et l'utilisateur est devant sa TV.
            let labels = [
                "device": "adb connecté",
                "unauthorized": "Autorise le débogage ADB sur la TV",
                "offline": "TV injoignable — allumée ? débogage réseau activé ?",
                "absent": "adb non installé sur l’hôte",
            ]
            let connected = result.adb == "device"
            show(labels[result.adb] ?? "TV injoignable", ok: connected)
            connected ? Haptics.success() : Haptics.warning()
        } catch {
            Haptics.warning()
            show(humanMessage(error))
        }
        await refreshNow()
    }

    @discardableResult
    func sendPIN(_ deviceId: String, _ code: String) async -> Bool {
        guard let backend else {
            show("Aucun serveur configuré")
            return false
        }
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Le backend refuse déjà tout ce qui n'est pas 6 caractères hexa ; ce
        // contrôle local évite l'aller-retour et surtout la perte du code que
        // l'utilisateur est en train de lire sur l'écran de la TV.
        guard normalized.count == 6, normalized.allSatisfy(\.isHexDigit) else {
            Haptics.warning()
            show("Code : 6 caractères (0-9, A-F)")
            return false
        }
        do {
            try await backend.sendPIN(device: deviceId, pin: normalized)
            Haptics.success()
            show("Code envoyé…", ok: true)
            await refreshNow()
            return true
        } catch {
            Haptics.warning()
            show(humanMessage(error))
            return false
        }
    }

    /// Réaligne le suivi du mute sans toucher à la TV. Utile seulement quand
    /// l'état n'est pas lu sur l'appareil (muteSource `events` ou `intent`) :
    /// le backend croit alors une chose que la TV ne confirme pas.
    func resyncMute(_ device: DeviceState) async {
        guard let backend else { return show("Aucun serveur configuré") }
        let target = !device.muted
        Haptics.tap()
        do {
            try await backend.setMuteIntent(device: device.id, muted: target)
            show(target ? "Suivi : MUET" : "Suivi : ACTIF", ok: true)
        } catch {
            Haptics.warning()
            show(humanMessage(error))
        }
        await refreshNow()
    }

    // MARK: - Pairing

    /// Premier appareil qui réclame un code, hors ceux repoussés.
    var pairingDevice: DeviceState? {
        server?.devices.first { $0.pairing && !dismissedPairings.contains($0.id) }
    }

    func dismissPairing(_ deviceId: String) {
        dismissedPairings.insert(deviceId)
        show("Saisie repoussée — bouton « Saisir le code » sur l’appareil", ok: true)
    }

    /// Rouvre la saisie repoussée (bouton « Saisir le code » du bandeau).
    func requestPairing(_ deviceId: String) {
        dismissedPairings.remove(deviceId)
    }

    // MARK: - Toast

    func show(_ message: String, ok: Bool = false) {
        let entry = ToastMessage(message, ok: ok)
        toast = entry
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard let self, !Task.isCancelled, self.toast?.id == entry.id else { return }
            self.toast = nil
        }
    }

    func hideToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    // MARK: - Données annexes

    /// Catalogue et scènes personnalisées ne bougent qu'après une action de
    /// l'utilisateur : hors du sondage, chargés une fois puis sur demande.
    func reloadCatalog() async {
        guard let backend, let types = try? await backend.catalog() else { return }
        catalog = types
    }

    func reloadCustomScenes() async {
        guard let backend, let scenes = try? await backend.customScenes() else { return }
        customScenes = scenes
    }

    private func loadStatics() async {
        guard let backend, !didLoadStatics, !loadingStatics else { return }
        loadingStatics = true
        defer { loadingStatics = false }
        let types = try? await backend.catalog()
        let scenes = try? await backend.customScenes()
        if let types { catalog = types }
        if let scenes { customScenes = scenes }
        // Sur échec réseau, on laisse la porte ouverte à un nouvel essai au
        // prochain start() : un catalogue vide masquerait les guides
        // d'installation, seul endroit qui explique comment activer adb.
        didLoadStatics = types != nil && scenes != nil
    }

    // MARK: - Sondage

    private func syncPolling() {
        guard wantsPolling, !inBackground, pollingTask == nil else { return }
        pollingTask = Task { [weak self] in await self?.poll() }
    }

    private func restartPolling() {
        // Appelé depuis la boucle elle-même : l'ancienne tâche verra son
        // sommeil annulé et sortira, la nouvelle a déjà pris le relais.
        pollingTask?.cancel()
        pollingTask = nil
        syncPolling()
    }

    private func poll() async {
        while !Task.isCancelled {
            await refreshNow()
            // Backoff : backend muet = 24 requêtes/minute pour rien, radio
            // réveillée à chaque fois. On desserre jusqu'à 30 s.
            let seconds = failures == 0
                ? Self.pollSeconds
                : min(Self.pollSeconds * Double(1 << min(failures, 4)), 30)
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
        }
    }

    private func observeLifecycle() {
        guard !observesLifecycle else { return }
        observesLifecycle = true
        let center = NotificationCenter.default
        _ = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = true
                self.pollingTask?.cancel()
                self.pollingTask = nil
            }
        }
        _ = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = false
                self.failures = 0
                self.syncPolling()
            }
        }
    }

    // MARK: - Application de l'état

    private func apply(state: ServerState) {
        server = state
        let names = state.rooms.map(\.name)
        let stillThere = activeRoom.map(names.contains) ?? false
        if !stillThere { activeRoom = names.first }
        // Un appareil qui quitte le pairing redevient éligible à la modale :
        // sinon un « Plus tard » d'aujourd'hui masquerait le pairing de demain.
        dismissedPairings = dismissedPairings.filter { id in
            state.devices.contains { $0.id == id && $0.pairing }
        }
    }

    private func apply(serverURL url: URL?) {
        let cleaned = url.map(Self.normalize)
        // Enregistrer une adresse, c'est demander le mode serveur : c'est le
        // seul sens que puisse avoir l'écran « choisir le serveur », et cela
        // laisse une porte de sortie au mode direct sans écran dédié.
        // L'effacer ne change en revanche pas de mode : « Oublier ce serveur »
        // doit continuer à ramener sur l'écran de configuration.
        let nextMode: ControlMode = cleaned == nil ? mode : .server
        guard cleaned != storedServerURL || nextMode != mode else { return }
        storedServerURL = cleaned
        if let cleaned {
            defaults.set(cleaned.absoluteString, forKey: Self.urlDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.urlDefaultsKey)
        }
        if nextMode != mode {
            mode = nextMode
            defaults.set(nextMode.rawValue, forKey: Self.modeDefaultsKey)
        }
        rebuildAndReset()
    }

    /// Construit le backend correspondant au mode courant. Ne touche pas à
    /// l'état affiché : c'est `rebuildAndReset()` qui s'en charge (l'init, lui,
    /// n'a rien à effacer).
    private func rebuildBackend() {
        switch mode {
        case .direct:
            api = BackendClient(backend: makeDirectBackend())
            connection = .searching
        case .server:
            if let url = storedServerURL {
                let http = APIClient(baseURL: url)
                api = BackendClient(backend: ServerBackend(api: http), http: http)
                connection = .searching
            } else {
                api = nil
                connection = .needsSetup
            }
        }
    }

    private func rebuildAndReset() {
        // Repartir de zéro : garder les tuiles du backend précédent pendant la
        // première réponse du nouveau afficherait des TV qui n'existent pas ici.
        server = nil
        catalog = []
        customScenes = []
        dismissedPairings = []
        activeRoom = nil
        failures = 0
        didLoadStatics = false
        // Une réponse encore en vol appartient à l'ancien backend : sans cette
        // invalidation, elle se poserait sur le nouvel écran comme si elle
        // venait de lui.
        appliedSeq = requestSeq
        rebuildBackend()
        restartPolling()
        if api != nil { Task { await self.loadStatics() } }
    }

    /// Une barre finale change la comparaison d'égalité sans rien changer au
    /// serveur visé : on normalise avant de persister.
    private static func normalize(_ url: URL) -> URL {
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text) ?? url
    }

    /// Les messages du backend sont déjà en français et pensés pour
    /// l'utilisateur final : on les affiche tels quels, jamais reformulés.
    private func humanMessage(_ error: Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        // Le pilotage direct lève ses propres erreurs (« Autorise le débogage
        // ADB sur la TV ») : elles sont déjà rédigées, on ne les traduit pas.
        if let localized = (error as? any LocalizedError)?.errorDescription { return localized }
        return (error as NSError).localizedDescription
    }
}

// MARK: - Façade des écrans de gestion

/// Surface historique de l'`APIClient`, redirigée vers le backend courant.
///
/// Quatorze écrans appellent `store.api.…`. Leur imposer une réécriture pour que
/// le mode direct existe reviendrait à noyer le changement de fond dans du
/// bruit : la signature des appels ne bouge donc pas d'une virgule, seul le
/// destinataire change. On ne trouve ici que de la traduction — les décisions
/// appartiennent au backend, jamais à l'app.
nonisolated struct BackendClient: Sendable {

    let backend: any TVBackend

    /// Client HTTP brut, présent uniquement en mode serveur, et réservé à ce que
    /// le protocole `TVBackend` ne porte pas (la marque).
    private let http: APIClient?

    init(backend: any TVBackend, http: APIClient? = nil) {
        self.backend = backend
        self.http = http
    }

    // MARK: - Registre d'appareils

    func devices() async throws -> [DeviceRecord] {
        try await backend.devices()
    }

    func addDevice(name: String, type: String, host: String, room: String, port: Int?) async throws -> DeviceRecord {
        // Identifiant vide : c'est le backend qui le fabrique, l'app n'en
        // invente jamais — un identifiant deviné ne survivrait pas au premier
        // conflit avec le registre.
        let record = DeviceRecord(id: "", name: name, type: type, host: host, port: port, room: room)
        return try await backend.addDevice(record)
    }

    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord {
        try await backend.updateDevice(id: id, patch: patch)
    }

    func deleteDevice(id: String) async throws {
        try await backend.deleteDevice(id: id)
    }

    func renameRoom(from: String, to: String) async throws -> Int {
        try await backend.renameRoom(from: from, to: to)
    }

    // MARK: - Scènes personnalisées

    func customScenes() async throws -> [CustomScene] {
        try await backend.customScenes()
    }

    func createScene(label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene {
        try await backend.saveScene(CustomScene(id: "", label: label, room: room, actions: actions))
    }

    func updateScene(id: String, label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene {
        try await backend.saveScene(CustomScene(id: id, label: label, room: room, actions: actions))
    }

    func deleteScene(id: String) async throws {
        try await backend.deleteScene(id: id)
    }

    // MARK: - Découverte

    func discover() async throws -> DiscoveryResult {
        try await backend.discover()
    }

    // MARK: - Marque

    /// La marque (nom + accroche) est une notion du serveur : elle vit dans son
    /// stockage et habille aussi son interface web. Le protocole `TVBackend` ne
    /// la porte donc pas, et en pilotage direct l'écran de réglages retombe sur
    /// la marque déjà reçue dans l'état — ce qu'il sait faire.
    nonisolated struct BrandUnavailable: LocalizedError, Sendable {
        var errorDescription: String? {
            "La marque se règle depuis le serveur — indisponible en pilotage direct."
        }
    }

    func settings() async throws -> Settings {
        guard let http else { throw BrandUnavailable() }
        return try await http.settings()
    }

    func saveSettings(brandName: String?, tagline: String?) async throws -> Settings {
        guard let http else { throw BrandUnavailable() }
        return try await http.saveSettings(brandName: brandName, tagline: tagline)
    }
}
