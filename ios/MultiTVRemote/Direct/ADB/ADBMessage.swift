//  ADBMessage.swift — trames du protocole ADB (couche « transport »).
//
//  `adb` n'est pas qu'un binaire : c'est un protocole TCP trivial que le
//  démon écoute sur le port 5555. Ce fichier n'en implémente que la trame ;
//  la conversation vit dans ADBConnection.
//
//  Deux pièges de ce protocole, qui expliquent la forme du code :
//
//  1. **Tout est little-endian, y compris les identifiants de commande.**
//     `CNXN` n'est pas la valeur ASCII lue de gauche à droite (0x434E584E)
//     mais 0x4E584E43 : les quatre lettres relues comme un entier 32 bits
//     petit-boutiste. On ne sérialise donc JAMAIS par recopie mémoire d'une
//     structure — on écrit octet par octet, poids faible en premier, ce qui
//     reste juste quelle que soit la machine.
//
//  2. **`data_crc32` n'est pas un CRC32.** Le nom vient du champ d'origine
//     dans les sources d'Android, mais la valeur transportée est la simple
//     SOMME des octets de la charge utile modulo 2^32
//     (`calculate_apacket_checksum`). Implémenter un vrai CRC32 ici donne un
//     handshake refusé sans le moindre message d'erreur exploitable.
//
//  Ne dépend que de Foundation : c'est du binaire, une inversion d'octets ne
//  se voit pas à l'œil, donc ce fichier doit rester compilable et vérifiable
//  seul (voir ios/Tools/verify-adb-wire.swift).

import Foundation

// MARK: - Commandes

/// Les six commandes du protocole. La valeur brute est le sigle ASCII relu
/// en entier 32 bits little-endian (« CNXN » → 0x4E584E43).
nonisolated enum ADBCommand: UInt32, Sendable, CaseIterable {
    case connect = 0x4E58_4E43   // CNXN
    case auth    = 0x4854_5541   // AUTH
    case open    = 0x4E45_504F   // OPEN
    case okay    = 0x5941_4B4F   // OKAY
    case write   = 0x4554_5257   // WRTE
    case close   = 0x4553_4C43   // CLSE

    /// Sigle lisible, pour les journaux et les messages de diagnostic.
    var sigle: String {
        let raw = rawValue
        let octets = [
            UInt8(truncatingIfNeeded: raw),
            UInt8(truncatingIfNeeded: raw >> 8),
            UInt8(truncatingIfNeeded: raw >> 16),
            UInt8(truncatingIfNeeded: raw >> 24),
        ]
        return String(decoding: octets, as: UTF8.self)
    }
}

/// Sous-types portés par `arg0` d'une trame AUTH.
///
/// L'ordre compte : la TV envoie `token`, on répond `signature` ; si notre clé
/// lui est inconnue elle renvoie un `token`, et c'est seulement à ce
/// deuxième tour qu'on envoie `publicKey` — ce qui déclenche la boîte de
/// dialogue « Autoriser le débogage ADB ? » sur l'écran.
nonisolated enum ADBAuthType: UInt32, Sendable {
    case token = 1
    case signature = 2
    case publicKey = 3
}

// MARK: - Erreurs de trame

/// Erreurs purement protocolaires. Elles ne sont pas destinées à
/// l'utilisateur final : ADBConnection les traduit en message lisible.
nonisolated enum ADBWireError: Error, Sendable, Equatable {
    case enTeteTropCourt
    case commandeInconnue(UInt32)
    case magieInvalide(commande: UInt32, magie: UInt32)
    case chargeUtileTropGrande(annoncee: UInt32, maximum: Int)
    case sommeDeControleInvalide(annoncee: UInt32, calculee: UInt32)
}

// MARK: - En-tête de 24 octets

/// En-tête brut, six entiers 32 bits little-endian dans cet ordre exact.
/// Exposé séparément parce qu'il faut connaître `dataLength` avant de savoir
/// combien d'octets attendre encore sur la socket.
nonisolated struct ADBHeader: Sendable, Equatable {
    static let size = 24

    var command: UInt32
    var arg0: UInt32
    var arg1: UInt32
    var dataLength: UInt32
    var dataChecksum: UInt32
    var magic: UInt32

    init(command: UInt32, arg0: UInt32, arg1: UInt32,
         dataLength: UInt32, dataChecksum: UInt32, magic: UInt32) {
        self.command = command
        self.arg0 = arg0
        self.arg1 = arg1
        self.dataLength = dataLength
        self.dataChecksum = dataChecksum
        self.magic = magic
    }

    /// La seule vérification que le démon adb fait réellement à la réception.
    /// Un en-tête dont la magie ne correspond pas signale un flux
    /// désynchronisé : continuer à lire produirait des longueurs aberrantes.
    var magieValide: Bool { magic == command ^ 0xFFFF_FFFF }

    var encoded: Data {
        var out = Data(capacity: Self.size)
        ADBWire.append(command, to: &out)
        ADBWire.append(arg0, to: &out)
        ADBWire.append(arg1, to: &out)
        ADBWire.append(dataLength, to: &out)
        ADBWire.append(dataChecksum, to: &out)
        ADBWire.append(magic, to: &out)
        return out
    }

    /// Lit un en-tête à `offset` octets du début de `data`.
    static func decode(_ data: Data, at offset: Int = 0) throws -> ADBHeader {
        guard offset >= 0, data.count - offset >= size else { throw ADBWireError.enTeteTropCourt }
        return ADBHeader(
            command: ADBWire.uint32(data, offset + 0),
            arg0: ADBWire.uint32(data, offset + 4),
            arg1: ADBWire.uint32(data, offset + 8),
            dataLength: ADBWire.uint32(data, offset + 12),
            dataChecksum: ADBWire.uint32(data, offset + 16),
            magic: ADBWire.uint32(data, offset + 20)
        )
    }
}

// MARK: - Message complet

/// Un message ADB : en-tête + charge utile. `arg0` et `arg1` changent de sens
/// selon la commande (identifiants de flux, version, type d'authentification).
nonisolated struct ADBMessage: Sendable, Equatable {

    /// Version annoncée dans `CNXN`. On reste volontairement en 0x01000000 :
    /// à partir de 0x01000001 le démon cesse de calculer la somme de contrôle,
    /// et négocier la version basse garde le champ renseigné des deux côtés —
    /// donc vérifiable, donc testable.
    static let version: UInt32 = 0x0100_0000

    /// Taille maximale de charge utile annoncée dans `CNXN` (256 Ko).
    static let maxPayload = 256 * 1024

    static let headerSize = ADBHeader.size

    let command: ADBCommand
    let arg0: UInt32
    let arg1: UInt32
    let payload: Data

    init(command: ADBCommand, arg0: UInt32 = 0, arg1: UInt32 = 0, payload: Data = Data()) {
        self.command = command
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }

    var header: ADBHeader {
        ADBHeader(
            command: command.rawValue,
            arg0: arg0,
            arg1: arg1,
            dataLength: UInt32(payload.count),
            dataChecksum: Self.checksum(payload),
            magic: command.rawValue ^ 0xFFFF_FFFF
        )
    }

    /// Trame prête à partir sur la socket.
    var encoded: Data {
        var out = header.encoded
        out.append(payload)
        return out
    }

    // MARK: Somme de contrôle

    /// Somme des octets de la charge utile, modulo 2^32.
    ///
    /// Malgré le nom du champ (`data_crc32`), ce n'est PAS un CRC32 : les
    /// sources d'Android additionnent bêtement les octets. Le débordement est
    /// volontaire, d'où `&+`.
    static func checksum(_ payload: Data) -> UInt32 {
        var somme: UInt32 = 0
        for octet in payload { somme &+= UInt32(octet) }
        return somme
    }

    // MARK: Décodage

    /// Décode le message qui commence à `offset`.
    ///
    /// Renvoie `nil` tant que le tampon ne contient pas le message ENTIER :
    /// TCP fragmente, un `dumpsys audio` arrive en dizaines de morceaux et un
    /// en-tête peut lui-même être coupé en deux. C'est à l'appelant de
    /// rappeler la fonction quand il a reçu davantage d'octets.
    ///
    /// Variante à décalage plutôt qu'à consommation : vider le tampon par la
    /// tête à chaque message recopierait tout le reste à chaque fois.
    static func decode(
        _ buffer: Data,
        from offset: Int = 0,
        maxPayload: Int = ADBMessage.maxPayload
    ) throws -> (message: ADBMessage, consumed: Int)? {
        guard buffer.count - offset >= headerSize else { return nil }

        let header = try ADBHeader.decode(buffer, at: offset)
        guard header.magieValide else {
            throw ADBWireError.magieInvalide(commande: header.command, magie: header.magic)
        }
        guard let command = ADBCommand(rawValue: header.command) else {
            throw ADBWireError.commandeInconnue(header.command)
        }
        // Garde-fou : sur un flux désynchronisé la longueur annoncée peut
        // valoir des gigaoctets. On refuse avant d'allouer quoi que ce soit.
        guard header.dataLength <= UInt32(maxPayload) else {
            throw ADBWireError.chargeUtileTropGrande(annoncee: header.dataLength, maximum: maxPayload)
        }

        let longueur = Int(header.dataLength)
        let total = headerSize + longueur
        guard buffer.count - offset >= total else { return nil }

        let debut = buffer.startIndex + offset + headerSize
        let payload = Data(buffer[debut ..< debut + longueur])

        // Certains démons envoient 0 au lieu de la somme (comportement des
        // versions récentes). On ne conteste donc qu'une valeur non nulle et
        // fausse — un vrai signe de corruption, jamais un simple écart de
        // version.
        if header.dataChecksum != 0 {
            let calculee = checksum(payload)
            guard header.dataChecksum == calculee else {
                throw ADBWireError.sommeDeControleInvalide(
                    annoncee: header.dataChecksum, calculee: calculee)
            }
        }

        return (ADBMessage(command: command, arg0: header.arg0, arg1: header.arg1,
                           payload: payload), total)
    }

    /// Variante pratique qui consomme le tampon. Réservée aux tests et aux
    /// petits volumes : elle recopie le reste du tampon à chaque appel.
    static func decode(
        from buffer: inout Data,
        maxPayload: Int = ADBMessage.maxPayload
    ) throws -> ADBMessage? {
        guard let (message, consumed) = try decode(buffer, from: 0, maxPayload: maxPayload) else {
            return nil
        }
        buffer.removeFirst(consumed)
        return message
    }

    // MARK: Fabriques

    /// Trame d'ouverture de session. La charge utile est la bannière du
    /// client, TERMINÉE PAR UN OCTET NUL — le démon la traite comme une chaîne
    /// C et rejette silencieusement une bannière non terminée.
    static func connect(banner: String = ADBMessage.clientBanner,
                        maxPayload: Int = ADBMessage.maxPayload) -> ADBMessage {
        ADBMessage(command: .connect,
                   arg0: version,
                   arg1: UInt32(maxPayload),
                   payload: cString(banner))
    }

    /// Bannière annoncée à la TV. `shell_v2` sépare stdout de stderr et
    /// transporte le code de sortie ; `cmd` donne accès à
    /// `cmd media_session volume`, la commande de volume ABSOLU.
    static let clientBanner = "host::features=shell_v2,cmd"

    static func auth(_ type: ADBAuthType, payload: Data) -> ADBMessage {
        ADBMessage(command: .auth, arg0: type.rawValue, arg1: 0, payload: payload)
    }

    /// Ouvre un flux vers un service (« shell:… », « shell,v2,raw:… »).
    /// `localID` doit être NON NUL et unique : zéro est la valeur réservée à
    /// « pas de flux », et un identifiant réutilisé fait dérailler le
    /// multiplexage.
    static func open(localID: UInt32, service: String) -> ADBMessage {
        ADBMessage(command: .open, arg0: localID, arg1: 0, payload: cString(service))
    }

    static func okay(localID: UInt32, remoteID: UInt32) -> ADBMessage {
        ADBMessage(command: .okay, arg0: localID, arg1: remoteID)
    }

    static func write(localID: UInt32, remoteID: UInt32, payload: Data) -> ADBMessage {
        ADBMessage(command: .write, arg0: localID, arg1: remoteID, payload: payload)
    }

    static func close(localID: UInt32, remoteID: UInt32) -> ADBMessage {
        ADBMessage(command: .close, arg0: localID, arg1: remoteID)
    }

    /// Chaîne UTF-8 suivie de l'octet nul attendu par le démon.
    static func cString(_ texte: String) -> Data {
        var data = Data(texte.utf8)
        data.append(0)
        return data
    }
}

// MARK: - Bannière de la TV

/// Bannière renvoyée par la TV dans son `CNXN` de réponse. Forme réelle :
/// `device::ro.product.name=foster;ro.product.model=SHIELD Android TV;features=cmd,shell_v2`
///
/// On en tire deux choses : le modèle (qui distingue une Fire TV — référence
/// `AFT…` — d'une Android TV) et la liste des fonctionnalités, qui décide si
/// le shell parle en trames v2 ou en octets bruts.
nonisolated struct ADBBanner: Sendable, Equatable {
    let systemType: String
    let serial: String
    let properties: [String: String]

    init(payload: Data) {
        // La bannière est une chaîne C : tout ce qui suit le premier octet nul
        // est du remplissage.
        let brut = payload.prefix { $0 != 0 }
        let texte = String(decoding: brut, as: UTF8.self)

        // Exactement deux séparateurs : le troisième champ peut lui-même
        // contenir des « : » (certaines propriétés en portent).
        let champs = texte.split(separator: ":", maxSplits: 2,
                                omittingEmptySubsequences: false).map(String.init)
        systemType = champs.count > 0 ? champs[0] : ""
        serial = champs.count > 1 ? champs[1] : ""

        var props: [String: String] = [:]
        if champs.count > 2 {
            for entree in champs[2].split(separator: ";") {
                guard let egal = entree.firstIndex(of: "=") else { continue }
                let cle = String(entree[entree.startIndex ..< egal])
                let valeur = String(entree[entree.index(after: egal)...])
                if !cle.isEmpty { props[cle] = valeur }
            }
        }
        properties = props
    }

    var features: Set<String> {
        guard let liste = properties["features"] else { return [] }
        return Set(liste.split(separator: ",").map(String.init))
    }

    /// `true` si la TV sait parler le shell v2 (stdout/stderr séparés + code
    /// de sortie). Sinon on retombe sur le shell brut.
    var supporteShellV2: Bool { features.contains("shell_v2") }

    var model: String? { properties["ro.product.model"] }
}

// MARK: - Utilitaires d'octets

/// Lecture/écriture little-endian explicite. Aucune recopie de structure :
/// c'est le seul moyen d'être juste indépendamment de la machine, et ça se
/// relit sans avoir à se souvenir du boutisme de l'hôte.
nonisolated enum ADBWire {

    static func append(_ valeur: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: valeur))
        data.append(UInt8(truncatingIfNeeded: valeur >> 8))
        data.append(UInt8(truncatingIfNeeded: valeur >> 16))
        data.append(UInt8(truncatingIfNeeded: valeur >> 24))
    }

    /// Lit 32 bits little-endian à `offset` octets du DÉBUT LOGIQUE de `data`.
    /// Passer par `startIndex` est obligatoire : une `Data` tranchée conserve
    /// les indices de son parent, et indexer à partir de 0 planterait.
    static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | UInt32(data[i + 1]) << 8
            | UInt32(data[i + 2]) << 16
            | UInt32(data[i + 3]) << 24
    }
}
