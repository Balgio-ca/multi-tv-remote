// État de l'application.
//
// Le serveur est la vérité : l'app ne devine jamais l'état d'une TV, elle le
// relit. C'est le corollaire direct du mute en boucle fermée (server/CLAUDE.md)
// — une bascule locale « optimiste » ferait réapparaître les solos inversés que
// tout le serveur s'emploie à éviter. Chaque action est donc suivie d'une
// relecture de /api/state, jamais d'une mutation locale.

import Foundation
import Observation
import UIKit

/// Où en est la liaison avec le serveur.
enum ConnectionState: Equatable, Sendable {
    /// Aucune adresse enregistrée : l'app ne peut rien faire tant qu'on n'en a pas.
    case needsSetup
    /// Adresse connue, première réponse pas encore arrivée (ou découverte en cours).
    case searching
    case connected
    /// Message déjà rédigé pour l'utilisateur — affichable tel quel.
    case unreachable(String)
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

    /// Client prêt à l'emploi pour les écrans qui parlent directement à l'API
    /// (registre, scènes personnalisées, réglages). `nil` = rien de configuré.
    private(set) var api: APIClient?

    /// Adresse du serveur, persistée dans UserDefaults.
    var serverURL: URL? {
        get { storedServerURL }
        set { apply(serverURL: newValue) }
    }

    // MARK: - Interne

    private var storedServerURL: URL?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var wantsPolling = false
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var observesLifecycle = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var didLoadStatics = false
    @ObservationIgnored private var loadingStatics = false

    // Les réponses de /api/state peuvent revenir dans le désordre (une relance
    // après action double le sondage en cours). Sans ce compteur, une réponse
    // ancienne écraserait la neuve et le VU-mètre repasserait une seconde sur
    // l'état d'avant l'action.
    @ObservationIgnored private var requestSeq = 0
    @ObservationIgnored private var appliedSeq = 0

    private static let urlDefaultsKey = "serverURL"
    private static let pollSeconds = 2.5

    init() {
        if let saved = defaults.string(forKey: Self.urlDefaultsKey),
           let url = URL(string: saved) {
            storedServerURL = url
            api = APIClient(baseURL: url)
            connection = .searching
        }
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
    /// réveille la radio Wi-Fi pour rien quand l'écran est éteint.
    func stop() {
        wantsPolling = false
        pollingTask?.cancel()
        pollingTask = nil
    }

    func refreshNow() async {
        guard let api else {
            connection = .needsSetup
            return
        }
        requestSeq += 1
        let seq = requestSeq
        do {
            let next = try await api.state()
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

    // MARK: - Actions

    func fire(_ scene: SceneItem) async {
        guard let api else { return show("Aucun serveur configuré") }
        Haptics.tap()
        do {
            let result = try await api.runScene(id: scene.id)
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
        guard let api else { return show("Aucun serveur configuré") }
        Haptics.tap()
        do {
            try await api.press(device: device.id, key: key)
        } catch {
            Haptics.warning()
            show(humanMessage(error))
        }
        await refreshNow()
    }

    /// Coupe / rétablit le son. C'est une simple touche : la décision (lire →
    /// écrire une valeur absolue → vérifier) appartient au serveur, seul
    /// endroit où elle peut être atomique vis-à-vis du verrou adb.
    func toggleMute(_ device: DeviceState) async {
        await press(device, .mute)
    }

    func connectADB(_ device: DeviceState) async {
        guard let api else { return show("Aucun serveur configuré") }
        Haptics.tap()
        show("Connexion…", ok: true)
        do {
            let result = try await api.connectADB(device: device.id)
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
        guard let api else {
            show("Aucun serveur configuré")
            return false
        }
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Le serveur refuse déjà tout ce qui n'est pas 6 caractères hexa ; ce
        // contrôle local évite l'aller-retour et surtout la perte du code que
        // l'utilisateur est en train de lire sur l'écran de la TV.
        guard normalized.count == 6, normalized.allSatisfy(\.isHexDigit) else {
            Haptics.warning()
            show("Code : 6 caractères (0-9, A-F)")
            return false
        }
        do {
            try await api.sendPIN(device: deviceId, pin: normalized)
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
    /// le serveur croit alors une chose que la TV ne confirme pas.
    func resyncMute(_ device: DeviceState) async {
        guard let api else { return show("Aucun serveur configuré") }
        let target = !device.muted
        Haptics.tap()
        do {
            try await api.setMuteIntent(device: device.id, muted: target)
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
        guard let api, let types = try? await api.catalog() else { return }
        catalog = types
    }

    func reloadCustomScenes() async {
        guard let api, let scenes = try? await api.customScenes() else { return }
        customScenes = scenes
    }

    private func loadStatics() async {
        guard let api, !didLoadStatics, !loadingStatics else { return }
        loadingStatics = true
        defer { loadingStatics = false }
        let types = try? await api.catalog()
        let scenes = try? await api.customScenes()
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
            // Backoff : serveur éteint = 24 requêtes/minute pour rien, radio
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
        guard cleaned != storedServerURL else { return }
        storedServerURL = cleaned
        api = cleaned.map { APIClient(baseURL: $0) }
        if let cleaned {
            defaults.set(cleaned.absoluteString, forKey: Self.urlDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.urlDefaultsKey)
        }
        // Repartir de zéro : garder les tuiles de l'ancien serveur pendant la
        // première réponse du nouveau afficherait des TV qui n'existent pas ici.
        server = nil
        catalog = []
        customScenes = []
        dismissedPairings = []
        activeRoom = nil
        failures = 0
        didLoadStatics = false
        connection = cleaned == nil ? .needsSetup : .searching
        restartPolling()
        if cleaned != nil { Task { await self.loadStatics() } }
    }

    /// Une barre finale change la comparaison d'égalité sans rien changer au
    /// serveur visé : on normalise avant de persister.
    private static func normalize(_ url: URL) -> URL {
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text) ?? url
    }

    /// Les messages du serveur sont déjà en français et pensés pour
    /// l'utilisateur final : on les affiche tels quels, jamais reformulés.
    private func humanMessage(_ error: Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        return (error as NSError).localizedDescription
    }
}
