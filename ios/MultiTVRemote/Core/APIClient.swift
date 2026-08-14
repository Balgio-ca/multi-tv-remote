//  APIClient.swift — client HTTP de l'API du serveur Node.
//
//  L'app ne pilote rien elle-même : le mute en boucle fermée, la sérialisation
//  adb et les scènes vivent côté serveur. Ici on se contente de parler HTTP
//  proprement, et surtout de remonter les messages d'erreur du serveur TELS
//  QUELS — ils sont déjà rédigés en français pour l'utilisateur final, les
//  reformuler ne ferait que perdre de l'information (« Autorise le débogage sur
//  la TV » devenu « erreur 502 »).
//
//  `nonisolated` : le projet est en isolation MainActor par défaut ; ce client
//  n'a aucun état d'interface et doit rester appelable depuis n'importe quel
//  contexte (découverte réseau, tâches détachées).

import Foundation

nonisolated enum APIError: LocalizedError, Sendable {
    case badURL
    case transport(String)      // réseau injoignable
    case server(Int, String)    // message FR du serveur, affiché tel quel
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badURL:
            "Adresse du serveur invalide."
        case .transport(let detail):
            "Serveur injoignable — \(detail)"
        case .server(let status, let message):
            message.isEmpty ? "Le serveur a répondu \(status)." : message
        case .decoding(let detail):
            "Réponse du serveur illisible — \(detail)"
        }
    }
}

nonisolated struct APIClient: Sendable {
    let baseURL: URL

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    // MARK: - État

    /// Ne lève jamais : sert à décider si un serveur candidat répond.
    func health() async -> Bool {
        guard let url = try? absolute("/healthz") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        guard let (_, response) = try? await Transport.quick.data(for: request) else { return false }
        return Self.isSuccess(response)
    }

    func state() async throws -> ServerState {
        let data = try await get("/api/state")
        return try Self.decode(ServerState.self, from: data)
    }

    func catalog() async throws -> [CatalogType] {
        let data = try await get("/api/catalog")
        return try Self.decode(CatalogPayload.self, from: data).types ?? []
    }

    // MARK: - Contrôle d'un appareil

    func press(device: String, key: RemoteKey) async throws {
        _ = try await send("POST", "/api/device/\(Self.escape(device))/key/\(Self.escape(key.rawValue))")
    }

    func connectADB(device: String) async throws -> ConnectResult {
        let data = try await send("POST", "/api/device/\(Self.escape(device))/connect")
        return try Self.decode(ConnectResult.self, from: data)
    }

    func sendPIN(device: String, pin: String) async throws {
        _ = try await send("POST", "/api/device/\(Self.escape(device))/pin", body: PINBody(pin: pin))
    }

    func setMuteIntent(device: String, muted: Bool) async throws {
        _ = try await send("POST", "/api/device/\(Self.escape(device))/mute", body: MuteBody(muted: muted))
    }

    // MARK: - Scènes

    func runScene(id: String) async throws -> SceneRunResult {
        // L'identifiant contient « : », « * » et des accents (« silence:Salon »).
        // Express relit le segment avec decodeURIComponent : sans encodage
        // complet, « off:* » n'atteindrait jamais la bonne route.
        let data = try await send("POST", "/api/scene/\(Self.escape(id))")
        return try Self.decode(SceneRunResult.self, from: data)
    }

    // MARK: - Registre d'appareils

    func devices() async throws -> [DeviceRecord] {
        let data = try await get("/api/devices")
        return try Self.decode(DevicesPayload.self, from: data).devices ?? []
    }

    func addDevice(name: String, type: String, host: String, room: String, port: Int?) async throws -> DeviceRecord {
        let body = NewDeviceBody(name: name, type: type, host: host, room: room, port: port)
        let data = try await send("POST", "/api/devices", body: body)
        return try Self.decode(DevicePayload.self, from: data).device
    }

    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord {
        let data = try await send("PATCH", "/api/devices/\(Self.escape(id))", body: patch)
        return try Self.decode(DevicePayload.self, from: data).device
    }

    func deleteDevice(id: String) async throws {
        _ = try await send("DELETE", "/api/devices/\(Self.escape(id))")
    }

    /// Renvoie le nombre d'appareils déplacés.
    func renameRoom(from: String, to: String) async throws -> Int {
        let data = try await send("POST", "/api/rooms/rename", body: RenameRoomBody(from: from, to: to))
        return try Self.decode(RenamePayload.self, from: data).updated ?? 0
    }

    // MARK: - Scènes personnalisées

    func customScenes() async throws -> [CustomScene] {
        let data = try await get("/api/scenes/custom")
        return try Self.decode(ScenesPayload.self, from: data).scenes ?? []
    }

    func createScene(label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene {
        let body = SceneBody(label: label, room: room, actions: actions)
        let data = try await send("POST", "/api/scenes/custom", body: body)
        return try Self.decode(ScenePayload.self, from: data).scene
    }

    func updateScene(id: String, label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene {
        let body = SceneBody(label: label, room: room, actions: actions)
        let data = try await send("PATCH", "/api/scenes/custom/\(Self.escape(id))", body: body)
        return try Self.decode(ScenePayload.self, from: data).scene
    }

    func deleteScene(id: String) async throws {
        _ = try await send("DELETE", "/api/scenes/custom/\(Self.escape(id))")
    }

    // MARK: - Réglages

    func settings() async throws -> Settings {
        let data = try await get("/api/settings")
        return try Self.decode(Settings.self, from: data)
    }

    func saveSettings(brandName: String?, tagline: String?) async throws -> Settings {
        let body = SettingsBody(brandName: brandName, tagline: tagline)
        let data = try await send("POST", "/api/settings", body: body)
        return try Self.decode(Settings.self, from: data)
    }

    // MARK: - Découverte

    func discover() async throws -> DiscoveryResult {
        // Un balayage du /24 sur plusieurs ports dure une poignée de secondes :
        // c'est la seule route à qui l'on accorde un délai long.
        let data = try await send("POST", "/api/discover", session: Transport.scan)
        return try Self.decode(DiscoveryResult.self, from: data)
    }

    // MARK: - Plomberie HTTP

    private func get(_ path: String) async throws -> Data {
        try await send("GET", path)
    }

    private func send(_ method: String, _ path: String, session: URLSession = Transport.quick) async throws -> Data {
        try await perform(method, path, body: nil, session: session)
    }

    private func send(_ method: String, _ path: String, body: some Encodable) async throws -> Data {
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(body)
        } catch {
            throw APIError.decoding("requête impossible à encoder")
        }
        return try await perform(method, path, body: encoded, session: Transport.quick)
    }

    private func perform(_ method: String, _ path: String, body: Data?, session: URLSession) async throws -> Data {
        var request = URLRequest(url: try absolute(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(Self.transportReason(error))
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw APIError.server(status, Self.serverMessage(data))
        }
        return data
    }

    private func absolute(_ path: String) throws -> URL {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + path) else { throw APIError.badURL }
        return url
    }

    private static func isSuccess(_ response: URLResponse) -> Bool {
        (200...299).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Les descriptions d'URLError viennent des ressources système et suivent la
    /// localisation de l'app, pas la langue du téléphone : dans une app non
    /// localisée elles ressortent en anglais au milieu d'une interface
    /// française. On traduit donc les cas courants nous-mêmes.
    private static func transportReason(_ error: any Error) -> String {
        guard let error = error as? URLError else { return error.localizedDescription }
        switch error.code {
        case .timedOut: return "le serveur n'a pas répondu à temps"
        case .cannotConnectToHost: return "aucune réponse à cette adresse"
        case .cannotFindHost, .dnsLookupFailed: return "adresse introuvable sur le réseau"
        case .networkConnectionLost: return "connexion interrompue"
        case .notConnectedToInternet: return "aucun réseau — vérifie le Wi-Fi"
        case .badURL, .unsupportedURL: return "adresse du serveur invalide"
        case .secureConnectionFailed, .serverCertificateUntrusted: return "connexion sécurisée refusée"
        case .cancelled: return "requête annulée"
        default: return error.localizedDescription
        }
    }

    /// Le corps d'erreur du serveur est `{ "error": "…" }`, en français.
    private static func serverMessage(_ data: Data) -> String {
        guard let payload = try? JSONDecoder().decode(ErrorPayload.self, from: data),
              let message = payload.error?.trimmingCharacters(in: .whitespacesAndNewlines),
              !message.isEmpty
        else { return "" }
        return message
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw APIError.decoding(Self.describe(error))
        }
    }

    private static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound(let key, _): return "champ « \(key.stringValue) » absent"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return context.debugDescription
        case .dataCorrupted(let context): return context.debugDescription
        @unknown default: return error.localizedDescription
        }
    }

    /// Seuls les caractères non réservés de la RFC 3986 restent bruts : tout le
    /// reste (« : », « * », espaces, accents) est encodé, parce que le serveur
    /// décode chaque segment avec decodeURIComponent.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func escape(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: unreserved) ?? segment
    }
}

// MARK: - Sessions

private nonisolated enum Transport {
    /// LAN : au-delà de quelques secondes, attendre ment à l'utilisateur —
    /// mieux vaut afficher « injoignable » et laisser le sondage réessayer.
    static let quick = make(timeout: 5)
    static let scan = make(timeout: 30)

    private static func make(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        // Sans cela, iOS met les requêtes en file d'attente au lieu d'échouer
        // quand le Wi-Fi est absent : le sondage se figerait au lieu de
        // basculer l'écran en « injoignable ».
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}

// MARK: - Enveloppes de réponse et corps de requête

private nonisolated struct ErrorPayload: Decodable { let error: String? }
private nonisolated struct CatalogPayload: Decodable { let types: [CatalogType]? }
private nonisolated struct DevicesPayload: Decodable { let devices: [DeviceRecord]? }
private nonisolated struct DevicePayload: Decodable { let device: DeviceRecord }
private nonisolated struct ScenesPayload: Decodable { let scenes: [CustomScene]? }
private nonisolated struct ScenePayload: Decodable { let scene: CustomScene }
private nonisolated struct RenamePayload: Decodable { let updated: Int? }

private nonisolated struct PINBody: Encodable { let pin: String }
private nonisolated struct MuteBody: Encodable { let muted: Bool }
private nonisolated struct RenameRoomBody: Encodable { let from: String; let to: String }

private nonisolated struct NewDeviceBody: Encodable {
    let name: String
    let type: String
    let host: String
    let room: String
    let port: Int?      // omis = port par défaut du type, choisi par le serveur
}

private nonisolated struct SceneBody: Encodable {
    let label: String
    let room: String?
    let actions: [SceneAction]

    enum CodingKeys: String, CodingKey { case label, room, actions }

    // `room` part explicitement à `null` quand il est vide : à la modification,
    // une clé absente laisserait l'ancienne pièce en place et on ne pourrait
    // plus rendre une scène globale (« toutes les pièces »).
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(label, forKey: .label)
        try container.encode(room, forKey: .room)
        try container.encode(actions, forKey: .actions)
    }
}

private nonisolated struct SettingsBody: Encodable {
    let brandName: String?
    let tagline: String?

    enum CodingKeys: String, CodingKey { case brandName, tagline }

    // Ici au contraire, un champ nil doit DISPARAÎTRE : le serveur ne teste que
    // `!== undefined`, si bien qu'un `null` explicite serait enregistré comme
    // la chaîne « null » dans la marque.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(brandName, forKey: .brandName)
        try container.encodeIfPresent(tagline, forKey: .tagline)
    }
}
