//  Protobuf.swift — encodeur / décodeur protobuf écrit à la main.
//
//  Pourquoi pas de bibliothèque : les deux .proto d'Android TV Remote v2
//  n'emploient que deux types de fil (varint et longueur préfixée), des
//  messages imbriqués et deux champs répétés. Générer du code ou embarquer
//  SwiftProtobuf coûterait plus cher, en dépendances comme en poids de binaire,
//  que les quelques centaines de lignes qui suivent.
//
//  Quatre pièges de format justifient les choix faits ici :
//
//  1. Un `int32` négatif s'écrit sign-étendu sur 64 bits, donc sur DIX octets
//     et non cinq. Les `UNRECOGNIZED = -1` des deux .proto en dépendent, et un
//     encodage « court » serait relu comme un entier positif énorme.
//
//  2. En proto3 une valeur par défaut (0, false, chaîne ou octets vides) ne
//     s'écrit pas : le décodeur d'en face la reconstitue. En revanche un
//     sous-message explicitement présent s'écrit TOUJOURS, même vide — c'est sa
//     seule présence qui porte l'information (`PairingConfigurationAck` n'a
//     aucun champ, et c'est bien lui qui déclenche la saisie du code).
//
//  3. Sur le fil, chaque message est précédé de sa longueur en varint
//     (« delimited »). L'implémentation JS de référence lit ce préfixe sur UN
//     octet signé : elle casse en silence dès qu'un message dépasse 127 octets,
//     ce qu'une configuration au modèle un peu long atteint. On lit un vrai
//     varint, et on sait attendre un message arrivé en plusieurs morceaux TCP.
//
//  4. Un champ inconnu ne doit jamais faire échouer la lecture. Les TV
//     ajoutent des champs au fil des versions d'Android : on les enjambe.
//
//  Ce fichier ne connaît ni le réseau ni l'interface : il se compile seul.

import Foundation

// MARK: - Erreurs

nonisolated enum ProtobufError: Error, LocalizedError, Equatable, Sendable {
    case truncated
    case unknownWireType(UInt8)
    case groupsUnsupported
    case invalidFieldNumber
    case varintTooLong

    var errorDescription: String? {
        switch self {
        case .truncated:
            "La TV a envoyé un message incomplet. Réessaie ; si ça persiste, redémarre-la."
        case .unknownWireType(let type):
            "La TV a envoyé un champ d'un type inattendu (\(type))."
        case .groupsUnsupported:
            "La TV a envoyé un message dans un format obsolète, non pris en charge."
        case .invalidFieldNumber:
            "La TV a envoyé un message mal formé (numéro de champ nul)."
        case .varintTooLong:
            "La TV a envoyé un nombre mal formé."
        }
    }
}

// MARK: - Types de fil

/// Les seuls types réellement produits par les deux .proto sont `varint` et
/// `lengthDelimited`. Les autres ne sont là que pour pouvoir enjamber un champ
/// ajouté par une future version d'Android sans perdre tout le message.
nonisolated enum ProtobufWireType: UInt8, Sendable {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case startGroup = 3
    case endGroup = 4
    case fixed32 = 5
}

// MARK: - Écriture

nonisolated struct ProtobufWriter: Sendable {
    private(set) var bytes: [UInt8] = []

    init() {}

    // MARK: Primitives

    /// Varint : 7 bits utiles par octet, bit de poids fort = « il en reste ».
    mutating func putVarint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            bytes.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        bytes.append(UInt8(rest))
    }

    mutating func putTag(_ field: Int, _ wire: ProtobufWireType) {
        putVarint(UInt64(field) << 3 | UInt64(wire.rawValue))
    }

    mutating func append(contentsOf payload: [UInt8]) {
        bytes.append(contentsOf: payload)
    }

    // MARK: Champs scalaires (la valeur par défaut n'est pas écrite)

    mutating func uint32(_ field: Int, _ value: UInt32) {
        guard value != 0 else { return }
        putTag(field, .varint)
        putVarint(UInt64(value))
    }

    mutating func uint64(_ field: Int, _ value: UInt64) {
        guard value != 0 else { return }
        putTag(field, .varint)
        putVarint(value)
    }

    /// Voir le piège n° 1 en tête de fichier : la sign-extension sur 64 bits
    /// n'est pas un gaspillage, c'est ce que le décodeur d'en face attend.
    mutating func int32(_ field: Int, _ value: Int32) {
        guard value != 0 else { return }
        putTag(field, .varint)
        putVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func int64(_ field: Int, _ value: Int64) {
        guard value != 0 else { return }
        putTag(field, .varint)
        putVarint(UInt64(bitPattern: value))
    }

    /// Un champ `sint32` encode son signe en zigzag plutôt qu'en
    /// sign-extension : les petites valeurs négatives tiennent alors sur un
    /// octet. Aucun champ des deux .proto n'est en `sint`, mais c'est le seul
    /// encodage correct si le protocole en gagne un — et il est vérifié.
    mutating func sint32(_ field: Int, _ value: Int32) {
        guard value != 0 else { return }
        putTag(field, .varint)
        putVarint(Self.zigZag(Int64(value)))
    }

    mutating func bool(_ field: Int, _ value: Bool) {
        guard value else { return }
        putTag(field, .varint)
        putVarint(1)
    }

    mutating func string(_ field: Int, _ value: String) {
        guard !value.isEmpty else { return }
        data(field, Array(value.utf8))
    }

    mutating func data(_ field: Int, _ value: [UInt8]) {
        guard !value.isEmpty else { return }
        putTag(field, .lengthDelimited)
        putVarint(UInt64(value.count))
        bytes.append(contentsOf: value)
    }

    // MARK: Sous-messages

    /// Voir le piège n° 2 : un sous-message présent s'écrit même vide.
    mutating func message(_ field: Int, _ body: (inout ProtobufWriter) -> Void) {
        var inner = ProtobufWriter()
        body(&inner)
        rawMessage(field, inner.bytes)
    }

    /// Variante quand le corps est déjà encodé (message imbriqué relayé tel
    /// quel, sans le redécoder).
    mutating func rawMessage(_ field: Int, _ payload: [UInt8]) {
        putTag(field, .lengthDelimited)
        putVarint(UInt64(payload.count))
        bytes.append(contentsOf: payload)
    }

    // MARK: ZigZag

    static func zigZag(_ value: Int64) -> UInt64 {
        // `&<<` : un décalage à gauche peut déborder, et déborder est ici le
        // comportement voulu, pas une erreur.
        UInt64(bitPattern: (value &<< 1) ^ (value >> 63))
    }

    static func unZigZag(_ value: UInt64) -> Int64 {
        Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)
    }
}

// MARK: - Lecture

/// Un message décodé, indexé par numéro de champ. Les messages du protocole
/// tiennent en quelques dizaines d'octets : tout charger d'un coup coûte moins
/// cher qu'un curseur paresseux, et rend les accesseurs triviaux.
nonisolated struct ProtobufReader: Sendable {

    nonisolated enum Value: Sendable, Equatable {
        case varint(UInt64)
        case data([UInt8])
        case fixed32(UInt32)
        case fixed64(UInt64)
    }

    private let values: [Int: [Value]]

    init(_ bytes: [UInt8]) throws {
        var values: [Int: [Value]] = [:]
        var index = 0

        while index < bytes.count {
            let key = try Self.readVarint(bytes, &index)
            let field = Int(key >> 3)
            guard field > 0 else { throw ProtobufError.invalidFieldNumber }
            guard let wire = ProtobufWireType(rawValue: UInt8(key & 0x07)) else {
                throw ProtobufError.unknownWireType(UInt8(key & 0x07))
            }

            switch wire {
            case .varint:
                let value = try Self.readVarint(bytes, &index)
                values[field, default: []].append(.varint(value))

            case .lengthDelimited:
                // La longueur annoncée vient du réseau : la convertir sans la
                // borner d'abord ferait planter l'app sur un octet corrompu.
                let announced = try Self.readVarint(bytes, &index)
                guard announced <= UInt64(bytes.count - index) else {
                    throw ProtobufError.truncated
                }
                let length = Int(announced)
                values[field, default: []].append(.data(Array(bytes[index ..< index + length])))
                index += length

            case .fixed32:
                guard index + 4 <= bytes.count else { throw ProtobufError.truncated }
                // Protobuf est little-endian, quel que soit le processeur.
                var value: UInt32 = 0
                for offset in (0 ..< 4).reversed() {
                    value = value << 8 | UInt32(bytes[index + offset])
                }
                values[field, default: []].append(.fixed32(value))
                index += 4

            case .fixed64:
                guard index + 8 <= bytes.count else { throw ProtobufError.truncated }
                var value: UInt64 = 0
                for offset in (0 ..< 8).reversed() {
                    value = value << 8 | UInt64(bytes[index + offset])
                }
                values[field, default: []].append(.fixed64(value))
                index += 8

            case .startGroup, .endGroup:
                throw ProtobufError.groupsUnsupported
            }
        }

        self.values = values
    }

    // MARK: Présence

    var fieldNumbers: [Int] { values.keys.sorted() }

    func has(_ field: Int) -> Bool { values[field] != nil }

    /// Répétition d'un champ scalaire : la DERNIÈRE occurrence gagne, c'est la
    /// règle protobuf (elle sert aux mises à jour partielles).
    private func last(_ field: Int) -> Value? { values[field]?.last }

    // MARK: Accès typé

    func varint(_ field: Int) -> UInt64? {
        if case .varint(let value) = last(field) { return value }
        return nil
    }

    func uint32(_ field: Int) -> UInt32? {
        varint(field).map { UInt32(truncatingIfNeeded: $0) }
    }

    /// `truncatingIfNeeded` reprend les 32 bits de poids faible : c'est
    /// exactement ce qu'il faut pour relire un négatif sign-étendu.
    func int32(_ field: Int) -> Int32? {
        varint(field).map { Int32(truncatingIfNeeded: $0) }
    }

    func int64(_ field: Int) -> Int64? {
        varint(field).map { Int64(bitPattern: $0) }
    }

    func sint32(_ field: Int) -> Int32? {
        varint(field).map { Int32(truncatingIfNeeded: ProtobufWriter.unZigZag($0)) }
    }

    func bool(_ field: Int) -> Bool? {
        varint(field).map { $0 != 0 }
    }

    func data(_ field: Int) -> [UInt8]? {
        if case .data(let value) = last(field) { return value }
        return nil
    }

    /// Décodage tolérant : une séquence UTF-8 invalide devient U+FFFD au lieu
    /// de faire tomber tout le message. Un libellé d'application abîmé ne doit
    /// pas coûter l'état du volume qui voyage dans le même message.
    func string(_ field: Int) -> String? {
        data(field).map { String(decoding: $0, as: UTF8.self) }
    }

    func message(_ field: Int) throws -> ProtobufReader? {
        guard let payload = data(field) else { return nil }
        return try ProtobufReader(payload)
    }

    /// Champ répété (`repeated PairingEncoding input_encodings = 1`).
    func messages(_ field: Int) throws -> [ProtobufReader] {
        guard let entries = values[field] else { return [] }
        return try entries.compactMap { entry in
            guard case .data(let payload) = entry else { return nil }
            return try ProtobufReader(payload)
        }
    }

    // MARK: Varint

    static func readVarint(_ bytes: [UInt8], _ index: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var read = 0

        while true {
            guard index < bytes.count else { throw ProtobufError.truncated }
            let byte = bytes[index]
            index += 1
            read += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            // Un varint 64 bits tient sur 10 octets au maximum ; au-delà, le
            // flux est désynchronisé et insister ne ferait qu'empirer.
            if read == 10 { throw ProtobufError.varintTooLong }
        }
    }
}

// MARK: - Trame « delimited »

nonisolated enum ProtobufFrame {

    /// Préfixe le message de sa longueur — l'équivalent d'`encodeDelimited`
    /// côté protobufjs.
    static func delimited(_ payload: [UInt8]) -> [UInt8] {
        var writer = ProtobufWriter()
        writer.putVarint(UInt64(payload.count))
        writer.append(contentsOf: payload)
        return writer.bytes
    }

    /// Extrait le premier message complet du tampon, sans le consommer.
    ///
    /// Renvoie `nil` tant que le tampon n'en contient pas un entier : en TCP un
    /// message arrive souvent en plusieurs morceaux, et deux messages arrivent
    /// souvent collés. Confondre « pas encore tout reçu » avec une erreur
    /// couperait la connexion au moindre paquet fragmenté.
    static func next(in buffer: [UInt8]) throws -> (payload: [UInt8], consumed: Int)? {
        var index = 0
        var length: UInt64 = 0
        var shift: UInt64 = 0

        while true {
            // Préfixe incomplet : on attend la suite, ce n'est pas une erreur.
            guard index < buffer.count else { return nil }
            let byte = buffer[index]
            index += 1
            length |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if index == 10 { throw ProtobufError.varintTooLong }
        }

        // Même précaution que dans le décodeur : borner avant de convertir.
        guard length <= UInt64(buffer.count - index) else { return nil }
        let end = index + Int(length)
        return (Array(buffer[index ..< end]), end)
    }

    /// Variante qui consomme le tampon.
    static func take(from buffer: inout [UInt8]) throws -> [UInt8]? {
        guard let frame = try next(in: buffer) else { return nil }
        buffer.removeFirst(frame.consumed)
        return frame.payload
    }
}
