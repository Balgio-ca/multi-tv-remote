// Certificat client X.509 auto-signé, fabriqué sur l'appareil.
//
// Le protocole Android TV Remote v2 s'ouvre en TLS avec identité cliente : la
// TV ne vérifie aucune chaîne de confiance, elle MÉMORISE la clé publique
// présentée le jour de l'appairage et n'accepte ensuite qu'elle. Le certificat
// n'atteste donc de rien — il EST la preuve d'appairage.
//
// Conséquence à ne jamais perdre de vue : ce certificat est PERSISTANT. Le
// détruire, c'est perdre l'appairage de TOUTES les TV, chacune redemandant son
// code à six caractères. Il vit dans le trousseau (et non dans un fichier), en
// `kSecAttrAccessibleAfterFirstUnlock` pour qu'une scène déclenchée depuis un
// widget, écran verrouillé, puisse encore ouvrir la connexion TLS.
//
// La structure reproduit fidèlement celle de l'implémentation de référence
// (androidtv-remote/src/certificate/CertificateGenerator.js), qui a été mise au
// point contre du vrai matériel : X.509 v3, numéro de série de 20 octets
// commençant par 0x01, sha256WithRSAEncryption, émetteur = sujet, validité
// jusqu'en 2099, aucune extension.
//
// Aucun import d'interface ici : ce fichier reste compilable seul.

import Foundation
import Security

nonisolated enum X509Error: LocalizedError {
    case aleatoireIndisponible
    case generationCleImpossible(String)
    case clePubliqueIllisible(String)
    case signatureImpossible(String)
    case certificatIllisible
    case trousseau(String, OSStatus)
    case identiteIntrouvable

    var errorDescription: String? {
        switch self {
        case .aleatoireIndisponible:
            return "L'iPhone n'a pas pu fournir de nombres aléatoires pour créer le certificat d'appairage. Redémarre l'appareil puis réessaie."
        case .generationCleImpossible(let cause):
            return "Création de la clé d'appairage impossible (\(cause)). Redémarre l'iPhone puis réessaie."
        case .clePubliqueIllisible(let cause):
            return "La clé d'appairage créée est inexploitable (\(cause))."
        case .signatureImpossible(let cause):
            return "Signature du certificat d'appairage impossible (\(cause))."
        case .certificatIllisible:
            return "Le certificat d'appairage enregistré est illisible. Supprime puis rajoute la TV pour la ré-appairer."
        case .trousseau(let etape, let code):
            return "Le trousseau iOS a refusé \(etape) : \(X509.messageTrousseau(code))."
        case .identiteIntrouvable:
            return "Le certificat d'appairage a bien été créé mais reste introuvable dans le trousseau. Réinstalle l'app pour repartir d'une base saine."
        }
    }
}

/// Modulo et exposant de la clé publique du certificat, en magnitude nue.
///
/// C'est exactement la forme qu'attend le secret d'appairage : il hache la
/// concaténation modulo client, exposant client, modulo serveur, exposant
/// serveur, puis le code saisi. L'implémentation de référence lit ces valeurs
/// dans le certificat TLS ; on les expose donc ici plutôt que de laisser chaque
/// appelant redécoder du DER.
nonisolated struct RSAPublicKeyMaterial: Sendable, Hashable {
    /// 256 octets pour une clé RSA-2048, sans octet de signe.
    let modulus: [UInt8]
    /// `01 00 01` pour l'exposant usuel 65537.
    let exponent: [UInt8]
}

/// Identité cliente prête pour `NWProtocolTLS`.
///
/// `@unchecked Sendable` : `SecIdentity` est un objet CoreFoundation immuable
/// une fois créé, et les opérations du framework Security qu'on lui applique
/// (copie du certificat, signature) sont sûres vis-à-vis des fils d'exécution.
/// C'est ce qui permet à la valeur de franchir la frontière de l'acteur
/// `TLSIdentity` sans copie ni verrou.
nonisolated struct ClientCertificate: @unchecked Sendable {
    let identity: SecIdentity
    /// DER du certificat, tel qu'il est présenté à la TV.
    let certificateDER: [UInt8]
    let publicKey: RSAPublicKeyMaterial

    /// Fabrique l'objet attendu par `sec_protocol_options_set_local_identity`.
    ///
    /// Volontairement créé à l'appel, du côté du consommateur : `sec_identity_t`
    /// n'a ainsi jamais à traverser une frontière d'isolation.
    func makeSecurityIdentity() throws -> sec_identity_t {
        guard let identite = sec_identity_create(identity) else {
            throw X509Error.certificatIllisible
        }
        return identite
    }
}

nonisolated enum X509 {

    // MARK: - Identifiants d'objets

    private enum OID {
        static let rsaEncryption = "1.2.840.113549.1.1.1"
        static let sha256WithRSAEncryption = "1.2.840.113549.1.1.11"
        static let commonName = "2.5.4.3"
        static let countryName = "2.5.4.6"
        static let localityName = "2.5.4.7"
        static let stateOrProvinceName = "2.5.4.8"
        static let organizationName = "2.5.4.10"
        static let organizationalUnitName = "2.5.4.11"
    }

    // MARK: - Cycle de vie de l'identité

    /// Rend l'identité déjà enregistrée, ou `nil` si l'app n'en possède pas
    /// encore. Ne crée jamais rien : l'appelant décide.
    static func existingIdentity(label: String) throws -> ClientCertificate? {
        // Chemin direct : le trousseau indexe la classe « identité » sur les
        // attributs du certificat, dont le libellé.
        let requete: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var trouve: CFTypeRef?
        let statut = SecItemCopyMatching(requete as CFDictionary, &trouve)
        if statut == errSecSuccess, let objet = trouve {
            return try describe(identity: objet as! SecIdentity)
        }
        if statut != errSecItemNotFound {
            throw X509Error.trousseau("de relire le certificat d'appairage", statut)
        }
        return try identityMatchingStoredCertificate(label: label)
    }

    /// Repli du chemin direct.
    ///
    /// Une identité n'existe que comme jointure entre une clé privée et un
    /// certificat ; selon l'état du trousseau, la recherche par libellé sur la
    /// classe « identité » peut ne rien rendre alors que les deux moitiés sont
    /// bien là. On repart donc du certificat, qu'on sait retrouver par son
    /// libellé, puis on cherche l'identité qui porte exactement ce DER.
    private static func identityMatchingStoredCertificate(label: String) throws -> ClientCertificate? {
        let requeteCertificat: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var certificatTrouve: CFTypeRef?
        let statutCertificat = SecItemCopyMatching(requeteCertificat as CFDictionary, &certificatTrouve)
        if statutCertificat == errSecItemNotFound { return nil }
        guard statutCertificat == errSecSuccess, let objet = certificatTrouve else {
            throw X509Error.trousseau("de relire le certificat d'appairage", statutCertificat)
        }
        let attendu = SecCertificateCopyData(objet as! SecCertificate) as Data

        let requeteIdentites: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var identitesTrouvees: CFTypeRef?
        let statutIdentites = SecItemCopyMatching(requeteIdentites as CFDictionary, &identitesTrouvees)
        if statutIdentites == errSecItemNotFound { return nil }
        guard statutIdentites == errSecSuccess, let liste = identitesTrouvees as? [SecIdentity] else {
            throw X509Error.trousseau("d'énumérer les identités d'appairage", statutIdentites)
        }
        for identite in liste {
            var certificat: SecCertificate?
            guard SecIdentityCopyCertificate(identite, &certificat) == errSecSuccess,
                  let certificat else { continue }
            if (SecCertificateCopyData(certificat) as Data) == attendu {
                return try describe(identity: identite)
            }
        }
        return nil
    }

    /// Crée la paire de clés, le certificat, les range dans le trousseau et
    /// rend l'identité correspondante.
    ///
    /// La méthode purge d'abord d'éventuels restes : si un premier lancement a
    /// été interrompu entre l'ajout de la clé et celui du certificat, il reste
    /// une moitié d'identité qui ferait échouer l'ajout en `errSecDuplicateItem`
    /// et bloquerait l'app définitivement.
    static func generateIdentity(commonName: String, label: String, keyTag: String) throws -> ClientCertificate {
        try forgetIdentity(label: label, keyTag: keyTag)

        var erreur: Unmanaged<CFError>?
        let attributsCle: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048
        ]
        // Clé volatile d'abord : on ne l'inscrit dans le trousseau qu'une fois
        // le certificat construit, pour ne jamais laisser de moitié orpheline.
        guard let clePrivee = SecKeyCreateRandomKey(attributsCle as CFDictionary, &erreur) else {
            throw X509Error.generationCleImpossible(description(of: erreur))
        }
        guard let clePublique = SecKeyCopyPublicKey(clePrivee) else {
            throw X509Error.clePubliqueIllisible("clé publique introuvable")
        }
        erreur = nil
        guard let pkcs1 = SecKeyCopyExternalRepresentation(clePublique, &erreur) as Data? else {
            throw X509Error.clePubliqueIllisible(description(of: erreur))
        }

        let der = try certificateDER(commonName: commonName,
                                     pkcs1PublicKey: [UInt8](pkcs1),
                                     privateKey: clePrivee)

        try store(privateKey: clePrivee, certificateDER: der, label: label, keyTag: keyTag)

        guard let identite = try existingIdentity(label: label) else {
            throw X509Error.identiteIntrouvable
        }
        return identite
    }

    /// Détruit l'identité. **Appel destructeur** : chaque TV redemandera son
    /// code d'appairage. Tolère l'absence, pour rester rejouable.
    static func forgetIdentity(label: String, keyTag: String) throws {
        let certificat: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label
        ]
        let statutCertificat = SecItemDelete(certificat as CFDictionary)
        if statutCertificat != errSecSuccess && statutCertificat != errSecItemNotFound {
            throw X509Error.trousseau("de supprimer le certificat d'appairage", statutCertificat)
        }
        let cle: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(keyTag.utf8)
        ]
        let statutCle = SecItemDelete(cle as CFDictionary)
        if statutCle != errSecSuccess && statutCle != errSecItemNotFound {
            throw X509Error.trousseau("de supprimer la clé d'appairage", statutCle)
        }
    }

    // MARK: - Construction du DER

    /// Assemble le certificat complet : `SEQUENCE { TBSCertificate,
    /// AlgorithmIdentifier, BIT STRING signature }`.
    ///
    /// L'algorithme apparaît DEUX fois — dans le TBS et à côté de la signature —
    /// et les deux occurrences doivent être identiques au bit près.
    static func certificateDER(commonName: String,
                               pkcs1PublicKey: [UInt8],
                               privateKey: SecKey) throws -> [UInt8] {
        let algorithme = ASN1.sequence([
            try ASN1.objectIdentifier(OID.sha256WithRSAEncryption),
            ASN1.null()
        ])
        let tbs = try tbsCertificate(commonName: commonName, pkcs1PublicKey: pkcs1PublicKey)

        var erreur: Unmanaged<CFError>?
        // `…MessagePKCS1v15SHA256` hache puis signe : c'est bien
        // sha256WithRSAEncryption, l'algorithme annoncé dans le certificat.
        guard let signature = SecKeyCreateSignature(privateKey,
                                                    .rsaSignatureMessagePKCS1v15SHA256,
                                                    Data(tbs) as CFData,
                                                    &erreur) as Data? else {
            throw X509Error.signatureImpossible(description(of: erreur))
        }
        return ASN1.sequence([tbs, algorithme, ASN1.bitString([UInt8](signature))])
    }

    /// La partie signée du certificat.
    static func tbsCertificate(commonName: String, pkcs1PublicKey: [UInt8]) throws -> [UInt8] {
        let nom = try distinguishedName(commonName: commonName)
        return ASN1.sequence([
            // Version : v3 se code par l'entier 2, enveloppé dans [0] explicite.
            ASN1.contextExplicit(0, ASN1.integer(2)),
            ASN1.integer(magnitude: try randomSerialNumber()),
            ASN1.sequence([try ASN1.objectIdentifier(OID.sha256WithRSAEncryption), ASN1.null()]),
            // Auto-signé : l'émetteur est le sujet, octet pour octet.
            //
            // Seul écart assumé avec l'implémentation de référence, qui n'appelle
            // jamais `setIssuer` et produit donc un émetteur VIDE — une entorse à
            // la RFC 5280, qui exige un nom non vide. La forme choisie ici est
            // celle de tous les certificats auto-signés, donc la mieux tolérée
            // par un analyseur strict ; et l'appairage n'en dépend pas, le secret
            // ne hachant que le modulo et l'exposant.
            nom,
            ASN1.sequence([ASN1.time(notBefore()), ASN1.time(notAfter())]),
            nom,
            try subjectPublicKeyInfo(pkcs1PublicKey: pkcs1PublicKey)
            // Aucune extension : l'implémentation de référence n'en pose pas, et
            // la TV ne les lit pas. On ne rajoute rien qu'on ne saurait éprouver.
        ])
    }

    static func subjectPublicKeyInfo(pkcs1PublicKey: [UInt8]) throws -> [UInt8] {
        ASN1.sequence([
            ASN1.sequence([try ASN1.objectIdentifier(OID.rsaEncryption), ASN1.null()]),
            ASN1.bitString(pkcs1PublicKey)
        ])
    }

    /// Nom distinctif, identique au sujet et à l'émetteur.
    ///
    /// Les valeurs autres que le nom commun reprennent telles quelles celles de
    /// l'implémentation de référence (`CNT`, `ST`, `LOC`, `O`, `OU`). Elles
    /// n'ont aucun sens — `CNT` n'est même pas un code pays valide — mais ce
    /// sont celles que de vraies TV ont acceptées. On ne « corrige » pas un
    /// détail de format dont dépend un appairage qui fonctionne.
    static func distinguishedName(commonName: String) throws -> [UInt8] {
        let attributs: [(oid: String, valeur: String)] = [
            (OID.commonName, commonName),
            (OID.countryName, "CNT"),
            (OID.stateOrProvinceName, "ST"),
            (OID.localityName, "LOC"),
            (OID.organizationName, "O"),
            (OID.organizationalUnitName, "OU")
        ]
        return ASN1.sequence(try attributs.map { attribut in
            ASN1.set([ASN1.sequence([
                try ASN1.objectIdentifier(attribut.oid),
                ASN1.directoryString(attribut.valeur)
            ])])
        })
    }

    /// 20 octets dont le premier vaut 0x01 : la valeur reste positive sans
    /// octet de signe, et tient dans la limite de 20 octets de la RFC 5280.
    /// C'est la recette de l'implémentation de référence.
    static func randomSerialNumber() throws -> [UInt8] {
        var octets = [UInt8](repeating: 0, count: 19)
        guard SecRandomCopyBytes(kSecRandomDefault, octets.count, &octets) == errSecSuccess else {
            throw X509Error.aleatoireIndisponible
        }
        return [0x01] + octets
    }

    /// Antidaté d'un jour : l'horloge de la TV peut être en retard au sortir
    /// d'une coupure de courant, avant toute synchronisation réseau.
    static func notBefore() -> Date { Date(timeIntervalSinceNow: -86_400) }

    /// 2099, comme la référence : le certificat doit survivre à l'app.
    static func notAfter() -> Date {
        var composants = DateComponents()
        composants.year = 2099
        composants.month = 1
        composants.day = 1
        var calendrier = Calendar(identifier: .gregorian)
        calendrier.timeZone = .gmt
        // Le repli n'arrive pas : la date est constante et valide. Il évite
        // seulement un `!` sur un chemin qui, s'il cédait, laisserait l'app sans
        // aucune télécommande.
        return calendrier.date(from: composants) ?? Date(timeIntervalSinceNow: 20 * 365 * 86_400)
    }

    // MARK: - Trousseau

    private static func store(privateKey: SecKey,
                              certificateDER der: [UInt8],
                              label: String,
                              keyTag: String) throws {
        guard let certificat = SecCertificateCreateWithData(nil, Data(der) as CFData) else {
            // Le seul motif de refus est un DER mal formé : c'est notre
            // encodeur qui serait en cause, pas l'utilisateur.
            throw X509Error.certificatIllisible
        }

        // `AfterFirstUnlock` et non `WhenUnlocked` : une scène lancée depuis un
        // widget ou Siri doit pouvoir rouvrir la connexion TLS écran verrouillé.
        // Le certificat ET la clé en ont besoin, l'identité étant la jointure
        // des deux — la moitié la moins accessible commande le tout.
        let ajoutCle: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(keyTag.utf8),
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueRef as String: privateKey
        ]
        let statutCle = SecItemAdd(ajoutCle as CFDictionary, nil)
        guard statutCle == errSecSuccess else {
            throw X509Error.trousseau("d'enregistrer la clé d'appairage", statutCle)
        }

        let ajoutCertificat: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueRef as String: certificat
        ]
        let statutCertificat = SecItemAdd(ajoutCertificat as CFDictionary, nil)
        guard statutCertificat == errSecSuccess else {
            // La clé seule ne sert à rien : on la retire pour que la prochaine
            // tentative reparte d'un trousseau propre.
            SecItemDelete([kSecClass as String: kSecClassKey,
                           kSecAttrApplicationTag as String: Data(keyTag.utf8)] as CFDictionary)
            throw X509Error.trousseau("d'enregistrer le certificat d'appairage", statutCertificat)
        }
    }

    /// Extrait d'une identité tout ce dont l'appairage a besoin.
    private static func describe(identity: SecIdentity) throws -> ClientCertificate {
        var certificat: SecCertificate?
        let statut = SecIdentityCopyCertificate(identity, &certificat)
        guard statut == errSecSuccess, let certificat else {
            throw X509Error.trousseau("de relire le certificat d'appairage", statut)
        }
        let der = SecCertificateCopyData(certificat) as Data
        guard let clePublique = SecCertificateCopyKey(certificat) else {
            throw X509Error.certificatIllisible
        }
        var erreur: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(clePublique, &erreur) as Data? else {
            throw X509Error.clePubliqueIllisible(description(of: erreur))
        }
        let (modulo, exposant) = try ASN1.parseRSAPublicKey([UInt8](pkcs1))
        return ClientCertificate(identity: identity,
                                 certificateDER: [UInt8](der),
                                 publicKey: RSAPublicKeyMaterial(modulus: modulo, exponent: exposant))
    }

    // MARK: - Messages

    static func messageTrousseau(_ code: OSStatus) -> String {
        if let message = SecCopyErrorMessageString(code, nil) as String? {
            return "\(message) (code \(code))"
        }
        return "code \(code)"
    }

    private static func description(of error: Unmanaged<CFError>?) -> String {
        guard let cause = error?.takeRetainedValue() else { return "cause inconnue" }
        return (CFErrorCopyDescription(cause) as String?) ?? "cause inconnue"
    }
}
