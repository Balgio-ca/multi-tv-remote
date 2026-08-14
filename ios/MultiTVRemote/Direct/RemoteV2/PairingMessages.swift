//  PairingMessages.swift — traduction fidèle de `pairing/pairingmessage.proto`
//  (paquet `androidtv-remote`, éprouvé contre du vrai matériel).
//
//  Les numéros de champ sont recopiés du .proto et NE DOIVENT PAS être
//  « rangés » : un numéro faux ne produit pas d'erreur, il produit un champ
//  ignoré par la TV — donc un appairage qui échoue sans message et sans trace.
//
//  Déroulé de l'échange, sur le port 6467 en TLS (voir DIRECT-MODE.md) :
//
//      nous → PairingRequest          (nom du service, nom du client)
//      TV   → PairingRequestAck
//      nous → PairingOption           (hexadécimal, 6 symboles, rôle INPUT)
//      TV   → PairingOption
//      nous → PairingConfiguration    (même encodage, rôle INPUT)
//      TV   → PairingConfigurationAck → la TV affiche le code
//      nous → PairingSecret           (SHA-256, voir DIRECT-MODE.md § secret)
//      TV   → PairingSecretAck        → appairé
//
//  Chaque message voyage dans l'enveloppe `PairingMessage`, qui porte aussi un
//  statut : un statut ≠ 200 arrive AVANT le message utile et doit être traité
//  en premier, sinon on attend indéfiniment une réponse qui ne viendra pas.
//
//  Ce fichier ne connaît ni le réseau ni l'interface : il se compile seul.

import Foundation

// MARK: - Énumérations

/// `RoleType` du .proto. Nous sommes toujours l'entrée : c'est la TV qui
/// affiche le code, nous qui le saisissons.
nonisolated enum PairingRoleType: Int32, Sendable {
    case unknown = 0
    case input = 1
    case output = 2
}

/// `PairingEncoding.EncodingType` du .proto.
nonisolated enum PairingEncodingType: Int32, Sendable {
    case unknown = 0
    case alphanumeric = 1
    case numeric = 2
    case hexadecimal = 3
    case qrCode = 4
}

/// `PairingMessage.Status` du .proto.
///
/// Modélisé avec un cas ouvert plutôt qu'en `Int32` brut : un statut inconnu
/// reste affichable et journalisable au lieu d'être écrasé en « inconnu ».
nonisolated enum PairingStatus: Sendable, Equatable {
    case unknown
    case ok
    case error
    case badConfiguration
    case badSecret
    case other(Int32)

    init(rawValue: Int32) {
        switch rawValue {
        case 0: self = .unknown
        case 200: self = .ok
        case 400: self = .error
        case 401: self = .badConfiguration
        case 402: self = .badSecret
        default: self = .other(rawValue)
        }
    }

    var rawValue: Int32 {
        switch self {
        case .unknown: 0
        case .ok: 200
        case .error: 400
        case .badConfiguration: 401
        case .badSecret: 402
        case .other(let value): value
        }
    }

    var isOK: Bool { self == .ok }

    /// Message destiné à l'utilisateur final, pas au journal de débogage :
    /// il doit dire quoi faire. `nil` quand tout va bien.
    var frenchMessage: String? {
        switch self {
        case .ok:
            nil
        case .unknown:
            "La TV n'a pas dit si l'appairage avait abouti. Relance l'appairage."
        case .error:
            "La TV a refusé l'appairage. Vérifie qu'aucune autre télécommande n'est en cours d'appairage, puis réessaie."
        case .badConfiguration:
            "La TV a refusé le mode d'appairage. Redémarre-la, puis relance l'appairage."
        case .badSecret:
            "Le code saisi ne correspond pas à celui affiché sur la TV. Relance l'appairage et retape les 6 caractères."
        case .other(let value):
            "La TV a répondu un statut d'appairage inattendu (\(value))."
        }
    }
}

// MARK: - Messages

/// `PairingEncoding` — type = 1, symbol_length = 2.
nonisolated struct PairingEncoding: Sendable, Equatable {
    var type: PairingEncodingType
    var symbolLength: UInt32

    /// Le seul encodage utilisé par le flux de référence : 6 symboles
    /// hexadécimaux, dont les deux premiers servent de contrôle du secret.
    static let hexadecimal6 = PairingEncoding(type: .hexadecimal, symbolLength: 6)

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, type.rawValue)
        writer.uint32(2, symbolLength)
    }

    init(type: PairingEncodingType, symbolLength: UInt32) {
        self.type = type
        self.symbolLength = symbolLength
    }

    init(from reader: ProtobufReader) {
        type = PairingEncodingType(rawValue: reader.int32(1) ?? 0) ?? .unknown
        symbolLength = reader.uint32(2) ?? 0
    }
}

/// `PairingRequest` — attention à l'ordre déclaré dans le .proto :
/// `client_name` porte le numéro **2** et `service_name` le numéro **1**.
nonisolated struct PairingRequest: Sendable, Equatable {
    var serviceName: String
    var clientName: String

    func encode(into writer: inout ProtobufWriter) {
        writer.string(1, serviceName)
        writer.string(2, clientName)
    }

    init(serviceName: String, clientName: String) {
        self.serviceName = serviceName
        self.clientName = clientName
    }

    init(from reader: ProtobufReader) {
        serviceName = reader.string(1) ?? ""
        clientName = reader.string(2) ?? ""
    }
}

/// `PairingRequestAck` — server_name = 1.
nonisolated struct PairingRequestAck: Sendable, Equatable {
    var serverName: String

    func encode(into writer: inout ProtobufWriter) {
        writer.string(1, serverName)
    }

    init(serverName: String = "") { self.serverName = serverName }

    init(from reader: ProtobufReader) {
        serverName = reader.string(1) ?? ""
    }
}

/// `PairingOption` — input_encodings = 1 (répété), output_encodings = 2
/// (répété), preferred_role = 3.
nonisolated struct PairingOption: Sendable, Equatable {
    var inputEncodings: [PairingEncoding]
    var outputEncodings: [PairingEncoding]
    var preferredRole: PairingRoleType

    func encode(into writer: inout ProtobufWriter) {
        for encoding in inputEncodings {
            writer.message(1) { encoding.encode(into: &$0) }
        }
        for encoding in outputEncodings {
            writer.message(2) { encoding.encode(into: &$0) }
        }
        writer.int32(3, preferredRole.rawValue)
    }

    init(
        inputEncodings: [PairingEncoding] = [.hexadecimal6],
        outputEncodings: [PairingEncoding] = [],
        preferredRole: PairingRoleType = .input
    ) {
        self.inputEncodings = inputEncodings
        self.outputEncodings = outputEncodings
        self.preferredRole = preferredRole
    }

    init(from reader: ProtobufReader) throws {
        inputEncodings = try reader.messages(1).map(PairingEncoding.init(from:))
        outputEncodings = try reader.messages(2).map(PairingEncoding.init(from:))
        preferredRole = PairingRoleType(rawValue: reader.int32(3) ?? 0) ?? .unknown
    }
}

/// `PairingConfiguration` — encoding = 1, client_role = 2.
nonisolated struct PairingConfiguration: Sendable, Equatable {
    var encoding: PairingEncoding
    var clientRole: PairingRoleType

    func encode(into writer: inout ProtobufWriter) {
        writer.message(1) { encoding.encode(into: &$0) }
        writer.int32(2, clientRole.rawValue)
    }

    init(encoding: PairingEncoding = .hexadecimal6, clientRole: PairingRoleType = .input) {
        self.encoding = encoding
        self.clientRole = clientRole
    }

    init(from reader: ProtobufReader) throws {
        encoding = try reader.message(1).map(PairingEncoding.init(from:))
            ?? PairingEncoding(type: .unknown, symbolLength: 0)
        clientRole = PairingRoleType(rawValue: reader.int32(2) ?? 0) ?? .unknown
    }
}

/// `PairingConfigurationAck` — message vide. C'est son arrivée, et rien
/// d'autre, qui signale que la TV affiche le code : le décodeur doit donc
/// distinguer « champ absent » de « champ présent et vide ».
nonisolated struct PairingConfigurationAck: Sendable, Equatable {
    init() {}
    func encode(into writer: inout ProtobufWriter) {}
}

/// `PairingSecret` — secret = 1 (octets).
nonisolated struct PairingSecret: Sendable, Equatable {
    var secret: [UInt8]

    func encode(into writer: inout ProtobufWriter) {
        writer.data(1, secret)
    }

    init(secret: [UInt8]) { self.secret = secret }

    init(from reader: ProtobufReader) {
        secret = reader.data(1) ?? []
    }
}

/// `PairingSecretAck` — secret = 1 (octets).
nonisolated struct PairingSecretAck: Sendable, Equatable {
    var secret: [UInt8]

    func encode(into writer: inout ProtobufWriter) {
        writer.data(1, secret)
    }

    init(secret: [UInt8] = []) { self.secret = secret }

    init(from reader: ProtobufReader) {
        secret = reader.data(1) ?? []
    }
}

// MARK: - Enveloppe

/// Le contenu utile de l'enveloppe. Le .proto ne déclare pas de `oneof`, mais
/// un seul de ces champs est renseigné à la fois : le modéliser en énumération
/// évite d'avoir à se demander lequel regarder.
nonisolated enum PairingPayload: Sendable, Equatable {
    case none
    case request(PairingRequest)
    case requestAck(PairingRequestAck)
    case option(PairingOption)
    case configuration(PairingConfiguration)
    case configurationAck(PairingConfigurationAck)
    case secret(PairingSecret)
    case secretAck(PairingSecretAck)

    /// Numéro de champ dans `PairingMessage`.
    var fieldNumber: Int? {
        switch self {
        case .none: nil
        case .request: 10
        case .requestAck: 11
        case .option: 20
        case .configuration: 30
        case .configurationAck: 31
        case .secret: 40
        case .secretAck: 41
        }
    }
}

/// `PairingMessage` — protocol_version = 1, status = 2, request_case = 3,
/// puis les charges utiles aux numéros 10, 11, 20, 30, 31, 40 et 41.
nonisolated struct PairingMessage: Sendable, Equatable {

    /// Version 2 : c'est celle qu'annonce l'implémentation de référence, et la
    /// seule que les TV Android acceptent aujourd'hui.
    static let protocolVersion2: Int32 = 2

    var protocolVersion: Int32
    var status: PairingStatus
    /// Jamais renseigné par le flux de référence ; conservé parce que la TV
    /// peut le renvoyer et qu'un aller-retour doit rester fidèle.
    var requestCase: Int32
    var payload: PairingPayload

    init(
        protocolVersion: Int32 = PairingMessage.protocolVersion2,
        status: PairingStatus = .ok,
        requestCase: Int32 = 0,
        payload: PairingPayload = .none
    ) {
        self.protocolVersion = protocolVersion
        self.status = status
        self.requestCase = requestCase
        self.payload = payload
    }

    // MARK: Fabriques (miroir de PairingMessageManager.js)

    static func pairingRequest(serviceName: String, clientName: String) -> PairingMessage {
        PairingMessage(payload: .request(
            PairingRequest(serviceName: serviceName, clientName: clientName)
        ))
    }

    static func pairingOption() -> PairingMessage {
        PairingMessage(payload: .option(
            PairingOption(inputEncodings: [.hexadecimal6], preferredRole: .input)
        ))
    }

    static func pairingConfiguration() -> PairingMessage {
        PairingMessage(payload: .configuration(
            PairingConfiguration(encoding: .hexadecimal6, clientRole: .input)
        ))
    }

    static func pairingSecret(_ secret: [UInt8]) -> PairingMessage {
        PairingMessage(payload: .secret(PairingSecret(secret: secret)))
    }

    // MARK: Encodage

    func encode(into writer: inout ProtobufWriter) {
        writer.int32(1, protocolVersion)
        writer.int32(2, status.rawValue)
        writer.int32(3, requestCase)

        switch payload {
        case .none:
            break
        case .request(let value):
            writer.message(10) { value.encode(into: &$0) }
        case .requestAck(let value):
            writer.message(11) { value.encode(into: &$0) }
        case .option(let value):
            writer.message(20) { value.encode(into: &$0) }
        case .configuration(let value):
            writer.message(30) { value.encode(into: &$0) }
        case .configurationAck(let value):
            writer.message(31) { value.encode(into: &$0) }
        case .secret(let value):
            writer.message(40) { value.encode(into: &$0) }
        case .secretAck(let value):
            writer.message(41) { value.encode(into: &$0) }
        }
    }

    func encoded() -> [UInt8] {
        var writer = ProtobufWriter()
        encode(into: &writer)
        return writer.bytes
    }

    /// Prêt à écrire sur la socket : longueur en varint puis message.
    func encodedDelimited() -> [UInt8] {
        ProtobufFrame.delimited(encoded())
    }

    // MARK: Décodage

    init(from reader: ProtobufReader) throws {
        protocolVersion = reader.int32(1) ?? 0
        status = PairingStatus(rawValue: reader.int32(2) ?? 0)
        requestCase = reader.int32(3) ?? 0

        if let inner = try reader.message(10) {
            payload = .request(PairingRequest(from: inner))
        } else if let inner = try reader.message(11) {
            payload = .requestAck(PairingRequestAck(from: inner))
        } else if let inner = try reader.message(20) {
            payload = .option(try PairingOption(from: inner))
        } else if let inner = try reader.message(30) {
            payload = .configuration(try PairingConfiguration(from: inner))
        } else if reader.has(31) {
            // Message vide : `message(31)` renverrait un lecteur sans aucun
            // champ, indiscernable d'un décodage raté. Seule la présence compte.
            payload = .configurationAck(PairingConfigurationAck())
        } else if let inner = try reader.message(40) {
            payload = .secret(PairingSecret(from: inner))
        } else if let inner = try reader.message(41) {
            payload = .secretAck(PairingSecretAck(from: inner))
        } else {
            payload = .none
        }
    }

    static func decode(_ bytes: [UInt8]) throws -> PairingMessage {
        try PairingMessage(from: try ProtobufReader(bytes))
    }
}
