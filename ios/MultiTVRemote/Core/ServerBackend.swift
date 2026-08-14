//  ServerBackend.swift — le mode serveur vu à travers `TVBackend`.
//
//  Traduction pure : chaque méthode se contente de choisir la route HTTP
//  correspondante de l'`APIClient`. Aucune décision n'est prise ici, et
//  surtout aucune n'est reprise au serveur — le mute en boucle fermée, la
//  sérialisation adb et le moteur de scènes vivent là-bas. Les dupliquer ici,
//  c'est se garantir deux vérités divergentes (server/CLAUDE.md).
//
//  Les erreurs remontent telles quelles : ce sont des `APIError`, dont le
//  message est déjà celui rédigé par le serveur pour l'utilisateur final.

import Foundation

nonisolated struct ServerBackend: TVBackend {
    let api: APIClient

    init(api: APIClient) {
        self.api = api
    }

    init(baseURL: URL) {
        self.init(api: APIClient(baseURL: baseURL))
    }

    var kind: BackendKind { .server(api.baseURL) }

    // MARK: - Lecture

    func snapshot() async throws -> ServerState {
        try await api.state()
    }

    func catalog() async throws -> [CatalogType] {
        try await api.catalog()
    }

    // MARK: - Contrôle d'un appareil

    func press(device: String, key: RemoteKey) async throws {
        try await api.press(device: device, key: key)
    }

    /// L'API HTTP n'expose pas de mute absolu : la route `mute` **est** la
    /// boucle fermée du serveur (lire l'état réel → écrire une valeur absolue →
    /// vérifier). On lui laisse donc la décision au lieu de la refaire ici avec
    /// une lecture datée d'un sondage — ce serait exactement le TOCTOU que
    /// server/CLAUDE.md interdit. En mode serveur, l'AppStore presse la touche.
    func setMuted(device: String, muted: Bool) async throws {
        try await api.press(device: device, key: .mute)
    }

    /// Côté serveur, la mise en veille est la touche `power` : les pilotes y
    /// branchent le KEYCODE_POWER ou la commande d'alimentation Remote v2.
    func standby(device: String) async throws {
        try await api.press(device: device, key: .power)
    }

    func reconnect(device: String) async throws -> ConnectResult {
        try await api.connectADB(device: device)
    }

    func sendPIN(device: String, pin: String) async throws {
        try await api.sendPIN(device: device, pin: pin)
    }

    func setMuteIntent(device: String, muted: Bool) async throws {
        try await api.setMuteIntent(device: device, muted: muted)
    }

    // MARK: - Scènes

    func runScene(id: String) async throws -> SceneRunResult {
        try await api.runScene(id: id)
    }

    // MARK: - Registre d'appareils

    func devices() async throws -> [DeviceRecord] {
        try await api.devices()
    }

    /// L'identifiant du champ `record` est ignoré : c'est le serveur qui le
    /// fabrique, et c'est lui qui porte l'unicité (une TV déjà enregistrée sur
    /// le même hôte:port est refusée avec un message écrit pour l'utilisateur).
    func addDevice(_ record: DeviceRecord) async throws -> DeviceRecord {
        try await api.addDevice(
            name: record.name,
            type: record.type,
            host: record.host,
            room: record.room,
            port: record.port
        )
    }

    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord {
        try await api.updateDevice(id: id, patch: patch)
    }

    func deleteDevice(id: String) async throws {
        try await api.deleteDevice(id: id)
    }

    func renameRoom(from: String, to: String) async throws -> Int {
        try await api.renameRoom(from: from, to: to)
    }

    // MARK: - Scènes personnalisées

    func customScenes() async throws -> [CustomScene] {
        try await api.customScenes()
    }

    /// Deux routes côté serveur, une seule méthode ici : un identifiant vide
    /// signifie « scène qui n'existe pas encore ». C'est le serveur qui numérote
    /// (`scn_ab12cd`), l'app n'invente jamais d'identifiant.
    func saveScene(_ scene: CustomScene) async throws -> CustomScene {
        if scene.id.isEmpty {
            return try await api.createScene(
                label: scene.label,
                room: scene.room,
                actions: scene.actions
            )
        }
        return try await api.updateScene(
            id: scene.id,
            label: scene.label,
            room: scene.room,
            actions: scene.actions
        )
    }

    func deleteScene(id: String) async throws {
        try await api.deleteScene(id: id)
    }

    // MARK: - Découverte

    /// Le balayage part du serveur, pas du téléphone : c'est lui qui est sur le
    /// même réseau que les TV en permanence (en mode direct, ce sera l'inverse).
    func discover() async throws -> DiscoveryResult {
        try await api.discover()
    }
}
