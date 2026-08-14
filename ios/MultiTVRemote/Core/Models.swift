//  Models.swift — miroir du JSON servi par l'API Node (server/src/*).
//
//  Deux partis pris qui expliquent la forme de ce fichier :
//
//  1. `nonisolated` partout. Le projet est en isolation MainActor par défaut :
//     sans cette annotation, la conformité à Codable devient elle aussi isolée
//     et JSONDecoder — générique et non isolé — refuse de l'utiliser. Ces types
//     sont de la donnée immuable, ils n'ont aucune raison d'appartenir au
//     MainActor.
//
//  2. Décodage tolérant. Beaucoup de champs dépendent du pilote (`volume` et
//     `app` n'existent pas sur une Fire TV endormie, `capabilities` peut
//     manquer sur une version plus ancienne du serveur). Un décodage strict
//     ferait échouer TOUT l'écran pour une seule TV mal décrite. Seuls les
//     identifiants restent exigés : sans eux l'objet n'est ni adressable ni
//     affichable dans une liste.

import Foundation

// MARK: - Marque

nonisolated struct Brand: Codable, Hashable, Sendable {
    let name: String
    let tagline: String
}

// MARK: - Appareils (état runtime)

/// Capacités déclarées par le pilote (`server/src/catalog.js`).
/// L'interface ne doit JAMAIS afficher un contrôle absent de cette liste.
nonisolated enum Capability: String, CaseIterable, Sendable {
    case mute, volume, transport, dpad, power, appInfo, pairing, adb
}

nonisolated struct DeviceState: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let name: String
    let type: String            // "androidtv" | "firetv"
    let host: String
    let port: Int?
    let room: String
    let online: Bool
    let awake: Bool
    let paired: Bool
    let pairing: Bool
    let app: String?            // package Android au premier plan
    let volume: Int?            // 0-100, nil si inconnu
    let muted: Bool
    let adb: String             // device|unauthorized|offline|absent|inconnu
    let muteSource: String      // volume|device|events|intent|assumed
    let kind: String
    let capabilities: [String]

    func can(_ c: Capability) -> Bool { capabilities.contains(c.rawValue) }
}

nonisolated struct RoomState: Codable, Hashable, Sendable, Identifiable {
    let name: String
    let devices: [DeviceState]
    var id: String { name }
}

// MARK: - Scènes

nonisolated struct SceneItem: Codable, Hashable, Sendable, Identifiable {
    let id: String              // "solo:dev_x", "silence:Salon", "scn_ab12cd"
    let label: String
    let sub: String?
    let kind: String            // solo|switch|silence|pause|off|custom
    let room: String?           // nil = toutes les pièces
    let deviceId: String?
    let custom: Bool?
}

nonisolated struct ServerState: Codable, Hashable, Sendable {
    let brand: Brand
    let rooms: [RoomState]
    let devices: [DeviceState]
    let scenes: [SceneItem]
}

// MARK: - Registre (fiche sans état runtime)

/// Fiche du registre (POST/PATCH /api/devices) — sans état runtime.
nonisolated struct DeviceRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var type: String
    var host: String
    var port: Int?
    var room: String
}

// MARK: - Scènes personnalisées

nonisolated struct SceneAction: Codable, Hashable, Sendable {
    var deviceId: String
    var action: String          // mute|unmute|play_pause|standby|key
    var key: String?            // requis si action == "key"
}

nonisolated struct CustomScene: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var label: String
    var room: String?
    var actions: [SceneAction]
}

// MARK: - Résultat d'exécution (best-effort)

nonisolated struct SceneError: Codable, Hashable, Sendable, Identifiable {
    let device: String
    let deviceId: String
    let error: String
    var id: String { deviceId }
}

/// Une scène répond toujours 200 : l'échec d'une TV ne condamne pas les autres.
nonisolated struct SceneRunResult: Codable, Hashable, Sendable {
    let ok: Bool
    let errors: [SceneError]
}

// MARK: - Catalogue et guides d'installation

nonisolated struct SetupSection: Codable, Hashable, Sendable, Identifiable {
    let heading: String
    let steps: [String]
    var id: String { heading }
}

nonisolated struct SetupGuide: Codable, Hashable, Sendable {
    let title: String?
    let intro: String?
    let sections: [SetupSection]?
}

nonisolated struct CatalogType: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let label: String
    let brands: [String]?
    let defaultPort: Int?
    let capabilities: [String]?
    let setup: SetupGuide?
}

// MARK: - Découverte réseau

nonisolated struct DiscoveryCandidate: Codable, Hashable, Sendable, Identifiable {
    let host: String
    let port: Int?
    let type: String
    let model: String?
    let ports: [Int]?
    let known: Bool?
    var id: String { host }
}

nonisolated struct DiscoveryResult: Codable, Hashable, Sendable {
    let subnets: [String]
    let candidates: [DiscoveryCandidate]
}

nonisolated struct ConnectResult: Codable, Hashable, Sendable {
    let ok: Bool?
    let adb: String
    let online: Bool?
}

// MARK: - Réglages

nonisolated struct Settings: Codable, Hashable, Sendable {
    let brandName: String
    let tagline: String
}

// MARK: - Touches

/// Touches acceptées par le serveur (`src/keys.js`) — toute autre valeur = 400.
nonisolated enum RemoteKey: String, CaseIterable, Sendable {
    case mute, volDown = "vol_down", volUp = "vol_up"
    case playPause = "play_pause", power
    case up, down, left, right, ok, back, home, menu

    /// Libellés courts : ils s'affichent sur des touches de 44 pt.
    var frenchLabel: String {
        switch self {
        case .mute: "Muet"
        case .volDown: "Vol −"
        case .volUp: "Vol +"
        case .playPause: "Lect."
        case .power: "Alim."
        case .up: "Haut"
        case .down: "Bas"
        case .left: "Gauche"
        case .right: "Droite"
        case .ok: "OK"
        case .back: "Retour"
        case .home: "Accueil"
        case .menu: "Menu"
        }
    }
}

// MARK: - Décodage tolérant
//
// Les `init(from:)` vivent dans des extensions : un initialiseur écrit dans le
// corps d'une structure supprimerait l'initialiseur membre à membre, dont les
// écrans et les aperçus SwiftUI ont besoin pour fabriquer des données d'essai.

private extension KeyedDecodingContainer {
    /// Champ absent, `null` ou d'un autre type → valeur neutre. On ne laisse
    /// jamais un champ secondaire faire tomber le décodage de tout l'état.
    /// (`try?` aplatit l'optionnel : absent et illisible se confondent, ce qui
    /// est exactement le comportement voulu ici.)
    nonisolated func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }

    nonisolated func optional<T: Decodable>(_ key: Key) -> T? {
        try? decodeIfPresent(T.self, forKey: key)
    }
}

extension Brand {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.value(.name, or: "Multi TV Remote")
        tagline = c.value(.tagline, or: "")
    }
}

extension DeviceState {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Seul l'identifiant est exigé : sans lui l'appareil n'est pas
        // commandable, l'afficher serait un mensonge.
        id = try c.decode(String.self, forKey: .id)
        name = c.value(.name, or: id)
        kind = c.value(.kind, or: "")
        type = c.value(.type, or: kind)
        host = c.value(.host, or: "")
        port = c.optional(.port)
        room = c.value(.room, or: "")
        online = c.value(.online, or: false)
        awake = c.value(.awake, or: false)
        // Défauts choisis pour ne jamais ouvrir la modale d'appairage sur une
        // simple absence de champ : elle bloquerait l'écran pour rien.
        paired = c.value(.paired, or: true)
        pairing = c.value(.pairing, or: false)
        app = c.optional(.app)
        volume = c.optional(.volume)
        muted = c.value(.muted, or: false)
        adb = c.value(.adb, or: "inconnu")
        muteSource = c.value(.muteSource, or: "assumed")
        // Aucune capacité connue = aucun contrôle affiché. Deviner ici
        // ressusciterait des boutons qui ne peuvent pas marcher.
        capabilities = c.value(.capabilities, or: [])
    }
}

extension RoomState {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        devices = c.value(.devices, or: [])
    }
}

extension SceneItem {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = c.value(.label, or: id)
        sub = c.optional(.sub)
        kind = c.value(.kind, or: "custom")
        room = c.optional(.room)
        deviceId = c.optional(.deviceId)
        custom = c.optional(.custom)
    }
}

extension ServerState {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brand = c.value(.brand, or: Brand(name: "Multi TV Remote", tagline: ""))
        rooms = c.value(.rooms, or: [])
        devices = c.value(.devices, or: [])
        scenes = c.value(.scenes, or: [])
    }
}

extension DeviceRecord {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.value(.name, or: id)
        type = c.value(.type, or: "androidtv")
        host = c.value(.host, or: "")
        port = c.optional(.port)
        room = c.value(.room, or: "Salon")
    }
}

extension CustomScene {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = c.value(.label, or: id)
        room = c.optional(.room)
        actions = c.value(.actions, or: [])
    }
}

extension SceneError {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = c.value(.device, or: "")
        // L'identifiant sert de clé de liste : à défaut, le nom d'appareil
        // reste stable d'un sondage à l'autre.
        deviceId = c.value(.deviceId, or: device)
        error = c.value(.error, or: "")
    }
}

extension SceneRunResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list: [SceneError] = c.value(.errors, or: [])
        errors = list
        ok = c.value(.ok, or: list.isEmpty)
    }
}

extension SetupSection {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        heading = c.value(.heading, or: "")
        steps = c.value(.steps, or: [])
    }
}

extension CatalogType {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = c.value(.label, or: id)
        brands = c.optional(.brands)
        defaultPort = c.optional(.defaultPort)
        capabilities = c.optional(.capabilities)
        setup = c.optional(.setup)
    }
}

extension DiscoveryCandidate {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(String.self, forKey: .host)
        port = c.optional(.port)
        type = c.value(.type, or: "")
        model = c.optional(.model)
        ports = c.optional(.ports)
        known = c.optional(.known)
    }
}

extension DiscoveryResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subnets = c.value(.subnets, or: [])
        candidates = c.value(.candidates, or: [])
    }
}

extension ConnectResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.optional(.ok)
        adb = c.value(.adb, or: "inconnu")
        online = c.optional(.online)
    }
}

extension Settings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brandName = c.value(.brandName, or: "")
        tagline = c.value(.tagline, or: "")
    }
}
