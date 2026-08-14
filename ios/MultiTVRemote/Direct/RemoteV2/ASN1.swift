// Encodage DER (Distinguished Encoding Rules) réduit au strict nécessaire pour
// fabriquer un certificat X.509 sur l'appareil.
//
// Pourquoi une implémentation maison : la seule alternative serait une
// bibliothèque tierce, et le produit s'interdit toute dépendance. Le
// sous-ensemble réellement utile tient dans un fichier — un certificat
// auto-signé n'emploie qu'une dizaine de types ASN.1.
//
// Ce fichier ne dépend QUE de Foundation, volontairement : il se compile seul
// avec swiftc, ce qui permet de le confronter à des vecteurs figés
// (Tools/verify-asn1.swift). Du binaire ne se relit pas à l'œil nu : une
// inversion d'octets ou un octet de signe oublié produit un certificat que la
// TV refuse sans jamais dire pourquoi.

import Foundation

/// `nonisolated` : encodage pur, appelé depuis les acteurs réseau et crypto.
/// Rien ici ne doit passer par le MainActor, sous peine de figer l'interface
/// pendant la fabrication du certificat.
nonisolated enum ASN1Error: LocalizedError, Equatable {
    case identifiantObjetInvalide(String)
    case chaineNonEncodable(String)
    case donneesTronquees
    case etiquetteInattendue(attendue: UInt8, trouvee: UInt8)
    case longueurNonSupportee

    var errorDescription: String? {
        switch self {
        case .identifiantObjetInvalide(let texte):
            return "Identifiant d'objet invalide dans le certificat (« \(texte) »)."
        case .chaineNonEncodable(let texte):
            return "Le texte « \(texte) » ne peut pas être inscrit dans le certificat."
        case .donneesTronquees:
            return "Le certificat stocké est incomplet. Supprime puis rajoute la TV pour la ré-appairer."
        case .etiquetteInattendue(let attendue, let trouvee):
            return "Le certificat stocké a une structure inattendue (attendu \(attendue), trouvé \(trouvee)). Supprime puis rajoute la TV pour la ré-appairer."
        case .longueurNonSupportee:
            return "Le certificat stocké annonce une taille aberrante. Supprime puis rajoute la TV pour la ré-appairer."
        }
    }
}

nonisolated enum ASN1 {

    // MARK: - Étiquettes

    /// Les étiquettes universelles employées ici. Le bit 0x20 signale une valeur
    /// « constructed » (qui contient d'autres valeurs) : d'où 0x30 pour SEQUENCE
    /// et 0x31 pour SET.
    nonisolated enum Tag {
        static let integer: UInt8 = 0x02
        static let bitString: UInt8 = 0x03
        static let octetString: UInt8 = 0x04
        static let null: UInt8 = 0x05
        static let objectIdentifier: UInt8 = 0x06
        static let utf8String: UInt8 = 0x0C
        static let printableString: UInt8 = 0x13
        static let utcTime: UInt8 = 0x17
        static let generalizedTime: UInt8 = 0x18
        static let sequence: UInt8 = 0x30
        static let set: UInt8 = 0x31
    }

    // MARK: - Structure

    /// Étiquette + longueur + contenu. Tout le reste du fichier passe par ici.
    static func encode(tag: UInt8, content: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [tag]
        out.append(contentsOf: lengthBytes(content.count))
        out.append(contentsOf: content)
        return out
    }

    /// Forme courte jusqu'à 127, forme longue au-delà : 0x80 | nombre d'octets,
    /// puis la longueur en gros-boutien. DER impose la forme la PLUS COURTE :
    /// écrire 0x81 0x05 au lieu de 0x05 produit un certificat rejeté par les
    /// analyseurs stricts, et Android en fait partie.
    static func lengthBytes(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var magnitude: [UInt8] = []
        var reste = count
        while reste > 0 {
            magnitude.insert(UInt8(reste & 0xFF), at: 0)
            reste >>= 8
        }
        return [0x80 | UInt8(magnitude.count)] + magnitude
    }

    static func sequence(_ elements: [[UInt8]]) -> [UInt8] {
        encode(tag: Tag.sequence, content: elements.flatMap { $0 })
    }

    /// X.690 §11.6 impose un ordre canonique pour les SET OF. Ici chaque SET
    /// contient un unique élément (un RDN = un attribut de nom), la question ne
    /// se pose donc pas ; on ne code pas un tri qu'on ne pourrait pas éprouver.
    static func set(_ elements: [[UInt8]]) -> [UInt8] {
        encode(tag: Tag.set, content: elements.flatMap { $0 })
    }

    /// Étiquette contextuelle explicite, notée `[n]` dans les grammaires ASN.1 :
    /// elle enveloppe la valeur réelle. C'est ainsi qu'est portée la version
    /// d'un certificat X.509.
    static func contextExplicit(_ number: UInt8, _ content: [UInt8]) -> [UInt8] {
        encode(tag: 0xA0 | (number & 0x1F), content: content)
    }

    // MARK: - Types simples

    /// INTEGER à partir d'une magnitude non signée en gros-boutien.
    ///
    /// Deux pièges DER : les zéros de tête sont interdits, et un octet de tête
    /// dont le bit de poids fort est armé serait lu comme un nombre NÉGATIF —
    /// il faut alors préfixer un 0x00. Un modulo RSA commence toujours par un
    /// bit à 1 : sans cet octet, le certificat porterait un modulo négatif et
    /// l'appairage échouerait de façon parfaitement silencieuse.
    static func integer(magnitude: [UInt8]) -> [UInt8] {
        var valeur = magnitude
        while valeur.count > 1 && valeur[0] == 0x00 { valeur.removeFirst() }
        if valeur.isEmpty { valeur = [0x00] }
        if valeur[0] & 0x80 != 0 { valeur.insert(0x00, at: 0) }
        return encode(tag: Tag.integer, content: valeur)
    }

    /// INTEGER en complément à deux, sur le nombre minimal d'octets.
    static func integer(_ value: Int) -> [UInt8] {
        var reste = value
        var octets: [UInt8] = []
        repeat {
            octets.insert(UInt8(truncatingIfNeeded: reste), at: 0)
            reste >>= 8
        } while !(reste == 0 && octets[0] & 0x80 == 0)
            && !(reste == -1 && octets[0] & 0x80 == 0x80)
        return encode(tag: Tag.integer, content: octets)
    }

    /// Le premier octet d'un BIT STRING compte les bits inutilisés du dernier
    /// octet. Toujours 0 ici : on n'y met que des suites d'octets entiers.
    static func bitString(_ bytes: [UInt8], unusedBits: UInt8 = 0) -> [UInt8] {
        encode(tag: Tag.bitString, content: [unusedBits] + bytes)
    }

    static func octetString(_ bytes: [UInt8]) -> [UInt8] {
        encode(tag: Tag.octetString, content: bytes)
    }

    static func null() -> [UInt8] {
        encode(tag: Tag.null, content: [])
    }

    /// Les deux premiers arcs d'un OID sont fusionnés dans un seul octet
    /// (40 × premier + second), puis chaque arc suivant est écrit en base 128,
    /// bit de poids fort armé sur tous les octets sauf le dernier.
    static func objectIdentifier(_ dotted: String) throws -> [UInt8] {
        let arcs = dotted.split(separator: ".").map(String.init)
        guard arcs.count >= 2 else { throw ASN1Error.identifiantObjetInvalide(dotted) }
        var valeurs: [UInt64] = []
        for arc in arcs {
            guard let valeur = UInt64(arc) else { throw ASN1Error.identifiantObjetInvalide(dotted) }
            valeurs.append(valeur)
        }
        guard valeurs[0] <= 2 else { throw ASN1Error.identifiantObjetInvalide(dotted) }
        // Sous les racines 0 et 1, le second arc est borné à 39 : c'est ce qui
        // rend la fusion réversible.
        if valeurs[0] < 2 && valeurs[1] > 39 { throw ASN1Error.identifiantObjetInvalide(dotted) }

        var contenu = base128(40 * valeurs[0] + valeurs[1])
        for valeur in valeurs.dropFirst(2) { contenu.append(contentsOf: base128(valeur)) }
        return encode(tag: Tag.objectIdentifier, content: contenu)
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        var reste = value
        var octets: [UInt8] = [UInt8(reste & 0x7F)]
        reste >>= 7
        while reste > 0 {
            octets.insert(UInt8(reste & 0x7F) | 0x80, at: 0)
            reste >>= 7
        }
        return octets
    }

    // MARK: - Chaînes

    /// Jeu de caractères de PrintableString (X.680) — volontairement pauvre :
    /// ni accents, ni soulignés, ni arobase.
    private static let caracteresImprimables: Set<Character> = {
        var jeu = Set<Character>()
        jeu.formUnion("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        jeu.formUnion("abcdefghijklmnopqrstuvwxyz")
        jeu.formUnion("0123456789")
        jeu.formUnion(" '()+,-./:=?")
        return jeu
    }()

    static func estImprimable(_ text: String) -> Bool {
        text.allSatisfy { caracteresImprimables.contains($0) }
    }

    static func printableString(_ text: String) throws -> [UInt8] {
        guard estImprimable(text) else { throw ASN1Error.chaineNonEncodable(text) }
        return encode(tag: Tag.printableString, content: Array(text.utf8))
    }

    static func utf8String(_ text: String) -> [UInt8] {
        encode(tag: Tag.utf8String, content: Array(text.utf8))
    }

    /// Valeur d'attribut de nom distinctif. PrintableString quand c'est
    /// possible — c'est ce que produit l'implémentation de référence — et
    /// UTF8String sinon : le nom de l'app est configurable par l'utilisateur,
    /// une apostrophe typographique ou un accent ne doit jamais faire échouer la
    /// création du certificat.
    static func directoryString(_ text: String) -> [UInt8] {
        (try? printableString(text)) ?? utf8String(text)
    }

    // MARK: - Dates

    /// UTCTime : `AAMMJJhhmmssZ`, l'année sur DEUX chiffres seulement.
    static func utcTime(_ date: Date) -> [UInt8] {
        encode(tag: Tag.utcTime, content: Array(formatter("yyMMddHHmmss'Z'").string(from: date).utf8))
    }

    /// GeneralizedTime : `AAAAMMJJhhmmssZ`, année sur quatre chiffres.
    static func generalizedTime(_ date: Date) -> [UInt8] {
        encode(tag: Tag.generalizedTime, content: Array(formatter("yyyyMMddHHmmss'Z'").string(from: date).utf8))
    }

    /// RFC 5280 §4.1.2.5 : UTCTime jusqu'en 2049 inclus, GeneralizedTime
    /// ensuite. Le piège est concret : une expiration en 2099 écrite en UTCTime
    /// donne « 99 », relu comme 1999 — le certificat naîtrait périmé.
    static func time(_ date: Date) -> [UInt8] {
        let annee = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: date).year ?? 0
        return (annee >= 1950 && annee < 2050) ? utcTime(date) : generalizedTime(date)
    }

    /// Locale POSIX et calendrier grégorien imposés : sans cela, un iPhone réglé
    /// en thaïlandais écrirait l'année bouddhiste dans le certificat.
    private static func formatter(_ format: String) -> DateFormatter {
        let formateur = DateFormatter()
        formateur.locale = Locale(identifier: "en_US_POSIX")
        formateur.calendar = Calendar(identifier: .gregorian)
        formateur.timeZone = .gmt
        formateur.dateFormat = format
        return formateur
    }

    // MARK: - Relecture

    /// Relit la structure PKCS#1 `RSAPublicKey` — `SEQUENCE { modulo, exposant }`
    /// — celle que renvoie `SecKeyCopyExternalRepresentation` pour une clé RSA.
    ///
    /// Pourquoi un décodeur dans un fichier d'encodage : le secret d'appairage
    /// hache le modulo et l'exposant du certificat CLIENT. Après un
    /// redémarrage, l'app n'a plus que le certificat rangé dans le trousseau ;
    /// il faut donc savoir en ressortir ces deux nombres.
    ///
    /// Les valeurs sont rendues en magnitude nue (sans octet de signe), comme
    /// les expose Node dans `client_certificate.modulus` : c'est cette forme-là
    /// qui entre dans le SHA-256 de l'appairage.
    static func parseRSAPublicKey(_ der: [UInt8]) throws -> (modulus: [UInt8], exponent: [UInt8]) {
        var lecteur = Lecteur(octets: der)
        let corps = try lecteur.valeur(etiquette: Tag.sequence)
        var interne = Lecteur(octets: corps)
        let modulo = try interne.valeur(etiquette: Tag.integer)
        let exposant = try interne.valeur(etiquette: Tag.integer)
        return (magnitude(modulo), magnitude(exposant))
    }

    /// Retire l'octet de signe ajouté à l'encodage.
    private static func magnitude(_ entier: [UInt8]) -> [UInt8] {
        var valeur = entier
        while valeur.count > 1 && valeur[0] == 0x00 { valeur.removeFirst() }
        return valeur
    }

    /// Curseur minimal : lit une étiquette, une longueur, un contenu.
    private nonisolated struct Lecteur {
        let octets: [UInt8]
        var position = 0

        mutating func octet() throws -> UInt8 {
            guard position < octets.count else { throw ASN1Error.donneesTronquees }
            defer { position += 1 }
            return octets[position]
        }

        mutating func longueur() throws -> Int {
            let premier = try octet()
            if premier < 0x80 { return Int(premier) }
            let nombre = Int(premier & 0x7F)
            // 0x80 seul = forme indéfinie, interdite en DER ; au-delà de 8 octets
            // on sortirait de Int : dans les deux cas la donnée est corrompue.
            guard nombre > 0 && nombre <= 8 else { throw ASN1Error.longueurNonSupportee }
            var valeur = 0
            for _ in 0..<nombre {
                valeur = (valeur << 8) | Int(try octet())
            }
            return valeur
        }

        mutating func valeur(etiquette attendue: UInt8) throws -> [UInt8] {
            let trouvee = try octet()
            guard trouvee == attendue else {
                throw ASN1Error.etiquetteInattendue(attendue: attendue, trouvee: trouvee)
            }
            let taille = try longueur()
            guard taille >= 0, position + taille <= octets.count else {
                throw ASN1Error.donneesTronquees
            }
            defer { position += taille }
            return Array(octets[position..<(position + taille)])
        }
    }
}
