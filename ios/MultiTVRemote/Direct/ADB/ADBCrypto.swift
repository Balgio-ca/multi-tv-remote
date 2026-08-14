import Foundation
import Security

// MARK: - Erreurs

/// Toutes ces erreurs finissent sous les yeux de l'utilisateur : elles disent
/// quoi faire, pas ce qui a planté.
nonisolated enum ADBCryptoError: LocalizedError, Sendable, Equatable {
    /// Le trousseau a refusé une lecture ou une écriture.
    case trousseau(OSStatus)
    /// `SecKeyCreateRandomKey` a échoué.
    case generationCle(String)
    /// La clé privée existe mais on n'en tire pas de clé publique exploitable.
    case clePubliqueIntrouvable
    /// Le DER rendu par le trousseau ne ressemble pas à un `RSAPublicKey`.
    case derIllisible(String)
    /// Le modulo ne fait pas exactement 2048 bits.
    case moduloInattendu(bits: Int)
    /// ADB n'accepte que 3 et 65537 comme exposant public.
    case exposantNonSupporte(UInt32)
    /// La TV n'a pas envoyé les 20 octets attendus dans `AUTH TOKEN`.
    case jetonInvalide(taille: Int)
    /// `SecKeyCreateSignature` a échoué, ou la signature n'a pas la bonne taille.
    case signatureRefusee(String)
    /// `n0inv` ou `rr` n'ont pas pu être dérivés du modulo.
    case preparationCleImpossible

    var errorDescription: String? {
        switch self {
        case .trousseau(let status):
            return "Le trousseau de l'iPhone a refusé l'accès à la clé ADB (code \(status)). "
                 + "Déverrouille l'iPhone une fois, puis réessaie."
        case .generationCle(let detail):
            return "Impossible de créer la clé d'autorisation ADB (\(detail))."
        case .clePubliqueIntrouvable:
            return "La clé d'autorisation ADB est inutilisable. "
                 + "Supprime-la dans les réglages pour en générer une neuve."
        case .derIllisible(let detail):
            return "La clé d'autorisation ADB est illisible (\(detail)). "
                 + "Supprime-la dans les réglages pour en générer une neuve."
        case .moduloInattendu(let bits):
            return "La clé d'autorisation ADB fait \(bits) bits au lieu de 2048 : la TV la refuserait. "
                 + "Supprime-la dans les réglages pour en générer une neuve."
        case .exposantNonSupporte(let exposant):
            return "L'exposant \(exposant) de la clé ADB n'est pas reconnu par les TV Android "
                 + "(3 ou 65537 attendus). Supprime la clé dans les réglages pour en générer une neuve."
        case .jetonInvalide(let taille):
            return "La TV a envoyé une demande d'authentification inattendue (\(taille) octets au lieu de 20). "
                 + "Éteins puis rallume le débogage réseau sur la TV."
        case .signatureRefusee(let detail):
            return "Impossible de signer la demande d'accès ADB (\(detail)). "
                 + "Supprime la clé dans les réglages pour en générer une neuve."
        case .preparationCleImpossible:
            return "La préparation de la clé publique ADB a échoué. "
                 + "Supprime la clé dans les réglages pour en générer une neuve."
        }
    }
}

// MARK: - Mini-parseur ASN.1 / DER

/// Juste assez d'ASN.1 pour lire un `RSAPublicKey` PKCS#1 — c'est exactement ce
/// que rend `SecKeyCopyExternalRepresentation` sur une clé publique RSA :
///
/// ```
/// SEQUENCE {
///     INTEGER  modulus,
///     INTEGER  publicExponent
/// }
/// ```
///
/// Importer un analyseur ASN.1 générique pour douze octets de structure serait
/// disproportionné, et la règle du projet est « aucune dépendance tierce ».
/// L'encodeur existe en regard du décodeur pour que l'aller-retour soit
/// vérifiable : sur du binaire, seul un test voit une inversion d'octets.
nonisolated enum ADBDER {

    static let baliseSequence: UInt8 = 0x30
    static let baliseEntier: UInt8 = 0x02

    struct RSAPublicKey: Equatable, Sendable {
        /// Modulo en big-endian, sans zéro de tête.
        let modulus: [UInt8]
        let exponent: UInt32
    }

    // MARK: Lecture

    /// Curseur sur le DER. Toute lecture hors limites lève plutôt que de
    /// renvoyer des octets arbitraires — un modulo tronqué produirait une clé
    /// que la TV rejette sans message exploitable.
    struct Reader {
        let bytes: [UInt8]
        var index: Int = 0

        var atEnd: Bool { index >= bytes.count }

        mutating func nextByte() throws -> UInt8 {
            guard index < bytes.count else {
                throw ADBCryptoError.derIllisible("structure tronquée")
            }
            defer { index += 1 }
            return bytes[index]
        }

        /// Longueur DER : forme courte (< 0x80) ou forme longue (0x80 | n
        /// suivi de n octets big-endian). La forme indéfinie (0x80 seul) et les
        /// longueurs sur plus de 4 octets sont refusées : elles n'existent pas
        /// dans une clé RSA et ouvriraient la porte à des tailles absurdes.
        mutating func nextLength() throws -> Int {
            let first = try nextByte()
            if first < 0x80 { return Int(first) }
            let byteCount = Int(first & 0x7F)
            guard byteCount >= 1, byteCount <= 4 else {
                throw ADBCryptoError.derIllisible("longueur ASN.1 hors limites")
            }
            var value = 0
            for _ in 0..<byteCount {
                value = (value << 8) | Int(try nextByte())
            }
            return value
        }

        /// Lit un élément dont la balise doit valoir `expected` et rend son
        /// contenu brut.
        mutating func nextContent(tag expected: UInt8) throws -> [UInt8] {
            let tag = try nextByte()
            guard tag == expected else {
                let vue = String(format: "0x%02X", tag)
                let attendu = String(format: "0x%02X", expected)
                throw ADBCryptoError.derIllisible("balise \(vue) au lieu de \(attendu)")
            }
            let length = try nextLength()
            guard length >= 0, bytes.count - index >= length else {
                throw ADBCryptoError.derIllisible("structure tronquée")
            }
            let content = Array(bytes[index..<(index + length)])
            index += length
            return content
        }

        /// Lit un INTEGER positif et rend sa magnitude big-endian sans zéro de
        /// tête. Un premier octet ≥ 0x80 signalerait un entier négatif en DER :
        /// une clé valide porte toujours un octet nul de tête dans ce cas.
        mutating func nextPositiveInteger() throws -> [UInt8] {
            let content = try nextContent(tag: ADBDER.baliseEntier)
            guard let first = content.first else {
                throw ADBCryptoError.derIllisible("entier vide")
            }
            guard first & 0x80 == 0 else {
                throw ADBCryptoError.derIllisible("entier négatif")
            }
            let magnitude = Array(content.drop(while: { $0 == 0 }))
            return magnitude.isEmpty ? [0] : magnitude
        }
    }

    /// Analyse un `RSAPublicKey` PKCS#1.
    static func parseRSAPublicKey(_ der: [UInt8]) throws -> RSAPublicKey {
        var outer = Reader(bytes: der)
        let body = try outer.nextContent(tag: baliseSequence)
        guard outer.atEnd else {
            throw ADBCryptoError.derIllisible("octets excédentaires après la séquence")
        }

        var inner = Reader(bytes: body)
        let modulus = try inner.nextPositiveInteger()
        let exponentBytes = try inner.nextPositiveInteger()
        guard inner.atEnd else {
            throw ADBCryptoError.derIllisible("champ inattendu dans la clé publique")
        }
        guard exponentBytes.count <= 4 else {
            throw ADBCryptoError.derIllisible("exposant sur \(exponentBytes.count) octets")
        }

        var exponent: UInt32 = 0
        for byte in exponentBytes {
            exponent = (exponent << 8) | UInt32(byte)
        }
        return RSAPublicKey(modulus: modulus, exponent: exponent)
    }

    // MARK: Écriture

    /// Enveloppe `content` dans un élément DER de balise `tag`.
    static func encode(tag: UInt8, content: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [tag]
        let length = content.count
        if length < 0x80 {
            out.append(UInt8(length))
        } else {
            var lengthBytes: [UInt8] = []
            var rest = length
            while rest > 0 {
                lengthBytes.insert(UInt8(truncatingIfNeeded: rest), at: 0)
                rest >>= 8
            }
            out.append(0x80 | UInt8(lengthBytes.count))
            out.append(contentsOf: lengthBytes)
        }
        out.append(contentsOf: content)
        return out
    }

    /// Encode une magnitude big-endian en INTEGER DER positif.
    static func encodeInteger(magnitude: [UInt8]) -> [UInt8] {
        var content = Array(magnitude.drop(while: { $0 == 0 }))
        if content.isEmpty { content = [0] }
        // Sans cet octet nul, un modulo dont le bit de poids fort est à 1 serait
        // relu comme un entier négatif.
        if content[0] & 0x80 != 0 { content.insert(0, at: 0) }
        return encode(tag: baliseEntier, content: content)
    }

    static func encodeRSAPublicKey(modulus: [UInt8], exponent: UInt32) -> [UInt8] {
        var exponentBytes: [UInt8] = [
            UInt8(truncatingIfNeeded: exponent >> 24),
            UInt8(truncatingIfNeeded: exponent >> 16),
            UInt8(truncatingIfNeeded: exponent >> 8),
            UInt8(truncatingIfNeeded: exponent),
        ]
        exponentBytes = Array(exponentBytes.drop(while: { $0 == 0 }))
        if exponentBytes.isEmpty { exponentBytes = [0] }

        var body = encodeInteger(magnitude: modulus)
        body.append(contentsOf: encodeInteger(magnitude: exponentBytes))
        return encode(tag: baliseSequence, content: body)
    }
}

// MARK: - Blob de clé publique Android

/// Le format que `adbd` attend dans `AUTH` type 3 (RSAPUBLICKEY) :
///
/// ```c
/// struct RSAPublicKey {
///     uint32_t modulus_size_words;   // 64 pour RSA-2048
///     uint32_t n0inv;                // -(n[0]^-1) mod 2^32
///     uint32_t n[64];                // modulo, mot de POIDS FAIBLE en premier
///     uint32_t rr[64];               // 2^4096 mod n, même ordre
///     int32_t  exponent;             // 65537
/// };
/// ```
///
/// puis base64, puis un commentaire précédé d'une espace (`adb` y met
/// `user@host` ; l'utilisateur le voit sur l'écran d'autorisation de la TV,
/// donc il doit identifier l'app).
///
/// Le piège est l'ordre des octets : les mots sont rangés du moins significatif
/// au plus significatif, et chacun est écrit en little-endian. Autrement dit la
/// zone `n` du blob est l'**exact renversement** des 256 octets big-endian du
/// modulo. Une inversion oubliée ne se voit pas à l'œil — elle se voit en test.
nonisolated enum ADBPublicKeyBlob {

    /// RSA-2048 : 2048 / 32.
    static let modulusSizeWords = 64
    /// 4 + 4 + 256 + 256 + 4.
    static let binarySize = 4 + 4 + modulusSizeWords * 4 + modulusSizeWords * 4 + 4
    /// Commentaire affiché par la TV, espace de séparation comprise.
    static let commentaire = " multitv@ios"

    /// Sérialise un `UInt32` en little-endian, l'ordre de tous les champs du blob.
    static func littleEndian32(_ value: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: value),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 24),
        ]
    }

    /// Construit la structure binaire à partir du modulo big-endian.
    static func binary(modulusBigEndian: [UInt8], exponent: UInt32) throws -> [UInt8] {
        // adbd ne sait vérifier que ces deux exposants ; tout autre donnerait un
        // refus muet côté TV.
        guard exponent == 65537 || exponent == 3 else {
            throw ADBCryptoError.exposantNonSupporte(exponent)
        }
        guard let n = ADBBigInt.words(fromBigEndian: modulusBigEndian, wordCount: modulusSizeWords) else {
            throw ADBCryptoError.moduloInattendu(bits: modulusBigEndian.count * 8)
        }
        let bits = ADBBigInt.bitLength(n)
        guard bits == 2048 else {
            throw ADBCryptoError.moduloInattendu(bits: bits)
        }
        guard let n0inv = ADBBigInt.n0inv(modulusLowWord: n[0]),
              let rr = ADBBigInt.montgomeryRR(modulus: n) else {
            throw ADBCryptoError.preparationCleImpossible
        }

        var out = [UInt8]()
        out.reserveCapacity(binarySize)
        out.append(contentsOf: littleEndian32(UInt32(modulusSizeWords)))
        out.append(contentsOf: littleEndian32(n0inv))
        out.append(contentsOf: ADBBigInt.littleEndianBlobBytes(from: n))
        out.append(contentsOf: ADBBigInt.littleEndianBlobBytes(from: rr))
        out.append(contentsOf: littleEndian32(exponent))
        return out
    }

    /// Ligne complète : base64 du blob + `" multitv@ios"`.
    static func line(modulusBigEndian: [UInt8], exponent: UInt32) throws -> String {
        let blob = try binary(modulusBigEndian: modulusBigEndian, exponent: exponent)
        return Data(blob).base64EncodedString() + commentaire
    }

    /// Charge utile exacte du paquet `AUTH` type 3.
    ///
    /// L'octet nul final n'est pas décoratif : `adbd` lit la charge utile comme
    /// une chaîne C, et `adb` côté hôte compte ce terminateur dans
    /// `data_length`. Sans lui, la TV lit au-delà du tampon et rejette la clé.
    static func authPayload(modulusBigEndian: [UInt8], exponent: UInt32) throws -> Data {
        var payload = Data(try line(modulusBigEndian: modulusBigEndian, exponent: exponent).utf8)
        payload.append(0)
        return payload
    }
}

// MARK: - Trousseau

/// Détenteur unique de la clé RSA qui identifie cette installation auprès des
/// TV.
///
/// Un verrou plutôt qu'un acteur, pour deux raisons. La conversation ADB signe
/// depuis un contexte synchrone (`ADBAuthProviding`), et surtout le verrou règle
/// un vrai problème : au premier lancement, deux TV qui se connectent en même
/// temps chercheraient toutes les deux une clé absente et en généreraient deux,
/// dont l'une écraserait l'autre dans le trousseau — l'app se retrouverait
/// autorisée sur une TV et inconnue sur l'autre, sans rien pour l'expliquer.
///
/// La clé est marquée `kSecAttrAccessibleAfterFirstUnlock` : une scène doit
/// pouvoir partir d'un widget ou d'un raccourci écran verrouillé, ce qui
/// interdit `WhenUnlocked`. Elle n'est pas synchronisée iCloud — chaque
/// téléphone a sa clé et s'autorise séparément sur chaque TV, exactement comme
/// l'annonce le tableau de comparaison des deux modes.
nonisolated private final class ADBKeyHolder: @unchecked Sendable {

    static let shared = ADBKeyHolder()

    private let verrou = NSLock()
    private let applicationTag = Data("ca.balgio.multitvremote.adb.identity".utf8)
    /// Évite de retraverser le trousseau à chaque paquet `AUTH`.
    private var cache: SecKey?

    /// Charge la clé existante, ou en génère une au premier lancement.
    func privateKey() throws -> SecKey {
        verrou.lock()
        defer { verrou.unlock() }
        if let cache { return cache }
        let key = try loadExisting() ?? generate()
        cache = key
        return key
    }

    /// Oublie la clé. Les TV déjà autorisées ne reconnaîtront plus l'app : il
    /// faudra réaccepter « Autoriser le débogage ADB ? » sur chacune.
    func forget() throws {
        verrou.lock()
        defer { verrou.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ADBCryptoError.trousseau(status)
        }
        cache = nil
    }

    private func loadExisting() throws -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let item, CFGetTypeID(item) == SecKeyGetTypeID() else {
                throw ADBCryptoError.clePubliqueIntrouvable
            }
            return (item as! SecKey)
        case errSecItemNotFound:
            return nil
        default:
            throw ADBCryptoError.trousseau(status)
        }
    }

    private func generate() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: applicationTag,
                // Indispensable pour les scènes déclenchées écran verrouillé.
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            ] as [String: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw ADBCryptoError.generationCle(ADBCrypto.describe(error))
        }
        return key
    }
}

// MARK: - Façade

/// Les opérations cryptographiques du canal ADB, vues du reste de l'app.
///
/// **À n'appeler que hors du main actor.** Tout est synchrone et peut coûter
/// cher : la toute première invocation génère une RSA-2048, soit plusieurs
/// centaines de millisecondes. `ADBConnection` étant un acteur, le chemin normal
/// respecte déjà cette règle ; une vue qui voudrait afficher ou supprimer la clé
/// doit passer par une tâche détachée.
nonisolated enum ADBCrypto {

    // MARK: Clé de l'installation

    /// Signe les 20 octets envoyés par la TV dans `AUTH` type 1 (TOKEN).
    static func signToken(_ token: Data) throws -> Data {
        try signature(forToken: token, with: ADBKeyHolder.shared.privateKey())
    }

    /// Charge utile du paquet `AUTH` type 3 (RSAPUBLICKEY), octet nul compris.
    static func publicKeyPayload() throws -> Data {
        let components = try publicKeyComponents()
        return try ADBPublicKeyBlob.authPayload(
            modulusBigEndian: components.modulus,
            exponent: components.exponent
        )
    }

    /// Ligne lisible (base64 + `" multitv@ios"`), pour l'affichage.
    static func publicKeyLine() throws -> String {
        let components = try publicKeyComponents()
        return try ADBPublicKeyBlob.line(
            modulusBigEndian: components.modulus,
            exponent: components.exponent
        )
    }

    /// Modulo (big-endian, sans zéro de tête) et exposant de la clé courante.
    static func publicKeyComponents() throws -> ADBDER.RSAPublicKey {
        try publicKeyComponents(of: ADBKeyHolder.shared.privateKey())
    }

    /// Efface la clé. C'est l'action que proposent tous les messages d'erreur
    /// de ce fichier ; après quoi chaque TV redemandera « Autoriser le débogage
    /// ADB ? ».
    static func forgetKey() throws {
        try ADBKeyHolder.shared.forget()
    }

    // MARK: Opérations sur une clé fournie

    // Ces deux-là ne touchent pas au trousseau : elles rendent la chaîne
    // complète exerçable par le harnais de vérification sur une clé éphémère,
    // depuis un binaire de ligne de commande sans droits d'accès.

    /// Cœur de la signature du jeton d'authentification.
    ///
    /// Le jeton est un aléa, mais ADB le fait signer **comme s'il s'agissait
    /// déjà d'une empreinte SHA-1** : on ne le hache pas, on l'enveloppe
    /// directement dans le bourrage PKCS#1 v1.5 avec l'OID de SHA-1. D'où
    /// `.rsaSignatureDigestPKCS1v15SHA1` et non `...MessagePKCS1v15SHA1` —
    /// confondre les deux donne une signature bien formée mais toujours refusée.
    static func signature(forToken token: Data, with key: SecKey) throws -> Data {
        guard token.count == 20 else {
            throw ADBCryptoError.jetonInvalide(taille: token.count)
        }
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            key,
            .rsaSignatureDigestPKCS1v15SHA1,
            token as CFData,
            &error
        ) as Data? else {
            throw ADBCryptoError.signatureRefusee(describe(error))
        }
        // RSA-2048 : la signature fait exactement la taille du modulo. Une autre
        // taille signifie que la clé chargée n'est pas celle qu'on croit.
        guard signature.count == ADBPublicKeyBlob.modulusSizeWords * 4 else {
            throw ADBCryptoError.signatureRefusee("longueur \(signature.count) octets")
        }
        return signature
    }

    /// Extraction du modulo et de l'exposant depuis la représentation externe
    /// de la clé.
    static func publicKeyComponents(of privateKey: SecKey) throws -> ADBDER.RSAPublicKey {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ADBCryptoError.clePubliqueIntrouvable
        }
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw ADBCryptoError.derIllisible(describe(error))
        }
        // Pour une clé publique RSA, la représentation externe est un
        // `RSAPublicKey` PKCS#1 — d'où le mini-parseur plutôt qu'un décodage de
        // `SubjectPublicKeyInfo`.
        return try ADBDER.parseRSAPublicKey([UInt8](der))
    }

    // MARK: Divers

    static func describe(_ error: Unmanaged<CFError>?) -> String {
        guard let error else { return "cause inconnue" }
        return (error.takeRetainedValue() as Error).localizedDescription
    }
}
