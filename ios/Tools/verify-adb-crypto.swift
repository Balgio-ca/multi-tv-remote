import Foundation
import Security

// Harnais de vérification de la couche cryptographique ADB.
//
// Le format de clé publique d'Android est du binaire pur : une inversion
// d'octets, une retenue perdue dans un décalage ou un mot rangé à l'envers
// donnent une clé **bien formée** que la TV rejette sans un mot d'explication.
// Ça ne se voit pas à la lecture — ça se voit ici.
//
// Les vecteurs sont FIGÉS : le modulo de test vient d'une clé RSA-2048 jetable
// générée par OpenSSL, et `n0inv`, `rr` puis la ligne base64 attendue ont été
// calculés indépendamment (entiers arbitraires de Python) avant d'être gelés
// ci-dessous. Le harnais recalcule aussi `rr` avec une implémentation de
// référence délibérément différente (limbes de 8 bits, big-endian) : deux
// chemins de code opposés qui tombent d'accord, ce n'est pas une symétrie
// d'erreur.
//
// Compilation et exécution :
//   swiftc -O MultiTVRemote/Direct/ADB/ADBBigInt.swift \
//             MultiTVRemote/Direct/ADB/ADBCrypto.swift \
//             Tools/verify-adb-crypto.swift -o /tmp/vadb && /tmp/vadb

// MARK: - Journal

final class Journal {
    private(set) var total = 0
    private(set) var echecs: [String] = []

    func section(_ titre: String) {
        print("\n── \(titre)")
    }

    func verifie(_ label: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        total += 1
        if condition {
            print("  ok    \(label)")
        } else {
            let suffixe = detail()
            let ligne = suffixe.isEmpty ? label : "\(label) — \(suffixe)"
            print("  ÉCHEC \(ligne)")
            echecs.append(ligne)
        }
    }

    func egal<T: Equatable>(_ label: String, _ obtenu: T, _ attendu: T) {
        verifie(label, obtenu == attendu, "obtenu \(obtenu), attendu \(attendu)")
    }

    func egalHex(_ label: String, _ obtenu: [UInt8], _ attendu: [UInt8]) {
        verifie(
            label,
            obtenu == attendu,
            "obtenu \(Hex.court(obtenu)) (\(obtenu.count) o), attendu \(Hex.court(attendu)) (\(attendu.count) o)"
        )
    }

    func leve(_ label: String, _ corps: () throws -> Void) {
        total += 1
        do {
            try corps()
            print("  ÉCHEC \(label) — aucune erreur levée")
            echecs.append("\(label) — aucune erreur levée")
        } catch {
            print("  ok    \(label)")
        }
    }

    func neLevePas(_ label: String, _ corps: () throws -> Void) {
        total += 1
        do {
            try corps()
            print("  ok    \(label)")
        } catch {
            print("  ÉCHEC \(label) — \(error)")
            echecs.append("\(label) — \(error)")
        }
    }
}

// MARK: - Utilitaires hexadécimaux

enum Hex {
    static func octets(_ texte: String) -> [UInt8] {
        let propre = texte.filter { $0.isHexDigit }
        var out = [UInt8]()
        out.reserveCapacity(propre.count / 2)
        var index = propre.startIndex
        while index < propre.endIndex {
            let suivant = propre.index(index, offsetBy: 2)
            out.append(UInt8(propre[index..<suivant], radix: 16)!)
            index = suivant
        }
        return out
    }

    static func court(_ octets: [UInt8]) -> String {
        let tete = octets.prefix(12).map { String(format: "%02x", $0) }.joined()
        return octets.count > 12 ? tete + "…" : tete
    }
}

// MARK: - Vecteurs figés

enum Vecteurs {
    /// Modulo d'une clé RSA-2048 jetable (OpenSSL 3.6.3), big-endian.
    static let moduloHex = """
    d5b75e9de803b67fc63f9130919d683b664328434c09feddf3e56e14e8e8b858
    f39e8e16909c97ae23741c370d627ca776e824208684de9cce408be3c8740aee
    1a085f4bac5b16dac29ef85b7d6344e784c99c0e4dc5b355a2ff10b8aaff3c89
    af14a8072474e802fba3e121b1adf758aac1e855f803fd143cb4761e5d6a1089
    97e29392639d7081468d0971c99f9ec5f9701ea5a67006f878f416ff26337b88
    89a5d605436d96a661746565c24a2ffa6de507473f68ff38bc1a77e7d810f114
    35691f1472782f29fd028a735687ceda02ebeb4b9f01fedbf3497c04f30a5d25
    d8c25e5e6200d3b0ff301e444dac197ea9cde7158f4d2a3d8b974ecfe5212dab
    """

    /// `2^4096 mod n`, big-endian — calculé par Python, hors de ce code.
    static let rrHex = """
    5549f1255b2fbeb8cc6f7db4ce1caa00f147106d1058009e7f27a5650f76dc8b
    396b11c67c244a80a8414989b31c421c7c08f4ea2e0f3cea63d0d1a06e831eff
    42e84ff35c1af10ec9d3ec726a8fae4c30f7745b3b75502793c53cd20358b1ad
    ba9123a54cddd1a8cd22ebbd214a0136778b58b915c060816b5a5a6573de9073
    98c4ac721df75114620a4e42b4c101333553d78d824c9ed055ab02debf0d66d4
    546ef12f906a30700e6117225e85bc0dbd37582a958c96b1c416f9c3544b28fc
    f281022c438aefd8b07fc14d0330e430a39a89d9c6217b7a6c14e769ce76855b
    f4bb76c5859db550015efae3ab6128483b2d31f8c230b00d8e2ac9770bca6643
    """

    /// `RSAPublicKey` PKCS#1 de cette même clé, tel que produit par OpenSSL —
    /// c'est-à-dire exactement ce que rend `SecKeyCopyExternalRepresentation`.
    /// Sa longueur (0x82 0x01 0x0a) exerce la forme longue de l'ASN.1.
    static let derHex = """
    3082010a0282010100d5b75e9de803b67fc63f9130919d683b664328434c09fe
    ddf3e56e14e8e8b858f39e8e16909c97ae23741c370d627ca776e824208684de
    9cce408be3c8740aee1a085f4bac5b16dac29ef85b7d6344e784c99c0e4dc5b3
    55a2ff10b8aaff3c89af14a8072474e802fba3e121b1adf758aac1e855f803fd
    143cb4761e5d6a108997e29392639d7081468d0971c99f9ec5f9701ea5a67006
    f878f416ff26337b8889a5d605436d96a661746565c24a2ffa6de507473f68ff
    38bc1a77e7d810f11435691f1472782f29fd028a735687ceda02ebeb4b9f01fe
    dbf3497c04f30a5d25d8c25e5e6200d3b0ff301e444dac197ea9cde7158f4d2a
    3d8b974ecfe5212dab0203010001
    """

    static let n0inv: UInt32 = 0x5B37_9AFD

    /// Ligne complète attendue : base64 du blob de 524 octets + " multitv@ios".
    static let ligne = "QAAAAP2aN1urLSHlz06Xiz0qTY8V582pfhmsTUQeMP+w0wBiXl7C2CVdCvMEfEnz2/4Bn0vr6wLazodWc4oC"
        + "/SkveHIUH2k1FPEQ2Od3Grw4/2g/RwflbfovSsJlZXRhppZtQwXWpYmIezMm/xb0ePgGcKalHnD5xZ6fyXEJjUaBcJ1j"
        + "kpPil4kQal0edrQ8FP0D+FXowapY962xIeGj+wLodCQHqBSviTz/qrgQ/6JVs8VNDpzJhOdEY31b+J7C2hZbrEtfCBru"
        + "CnTI44tAzpzehIYgJOh2p3xiDTccdCOul5yQFo6e81i46OgUbuXz3f4JTEMoQ2Y7aJ2RMJE/xn+2A+idXrfVQ2bKC3fJ"
        + "Ko4NsDDC+DEtO0goYavj+l4BULWdhcV2u/RbhXbOaecUbHp7IcbZiZqjMOQwA03Bf7DY74pDLAKB8vwoS1TD+RbEsZaM"
        + "lSpYN70NvIVeIhdhDnAwapAv8W5U1GYNv94Cq1XQnkyCjddTNTMBwbRCTgpiFFH3HXKsxJhzkN5zZVpaa4FgwBW5WIt3"
        + "NgFKIb3rIs2o0d1MpSORuq2xWAPSPMWTJ1B1O1t09zBMro9qcuzTyQ7xGlzzT+hC/x6DbqDR0GPqPA8u6vQIfBxCHLOJ"
        + "SUGogEokfMYRazmL3HYPZaUnf54AWBBtEEfxAKoczrR9b8y4vi9bJfFJVQEAAQA= multitv@ios"

    static var modulo: [UInt8] { Hex.octets(moduloHex) }
    static var rr: [UInt8] { Hex.octets(rrHex) }
    static var der: [UInt8] { Hex.octets(derHex) }
}

// MARK: - Implémentations de référence (indépendantes d'ADBBigInt)

enum Reference {

    /// `2^64 mod n` sur un seul mot, via l'opérateur `%` natif sur 64 bits.
    /// Rien de commun avec le compare-et-soustrait d'ADBBigInt.
    static func rrUnMot(_ n: UInt32) -> UInt32 {
        let modulo = UInt64(n)
        var x: UInt64 = 1 % modulo
        for _ in 0..<64 { x = (x << 1) % modulo }
        return UInt32(x)
    }

    /// `2^(2 * 8 * taille) mod n` sur des limbes de 8 bits **big-endian** :
    /// ordre des indices inversé, largeur de limbe différente, retenues
    /// propagées dans l'autre sens. Un bug d'ordre de mots dans ADBBigInt ne
    /// peut pas se reproduire à l'identique ici.
    static func rrOctets(moduloBigEndian n: [UInt8]) -> [UInt8] {
        let taille = n.count
        var x = [UInt8](repeating: 0, count: taille)
        x[taille - 1] = 1
        for _ in 0..<(taille * 16) {
            var retenue: UInt8 = 0
            var i = taille - 1
            while i >= 0 {
                let suivante = x[i] >> 7
                x[i] = (x[i] << 1) | retenue
                retenue = suivante
                i -= 1
            }
            if retenue != 0 || !plusPetit(x, n) { soustrais(&x, n) }
        }
        return x
    }

    private static func plusPetit(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        for i in 0..<a.count where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    private static func soustrais(_ a: inout [UInt8], _ b: [UInt8]) {
        var emprunt = 0
        var i = a.count - 1
        while i >= 0 {
            let d = Int(a[i]) - Int(b[i]) - emprunt
            a[i] = UInt8(truncatingIfNeeded: d)
            emprunt = d < 0 ? 1 : 0
            i -= 1
        }
    }
}

/// Générateur pseudo-aléatoire déterministe : les « vecteurs aléatoires » de ce
/// harnais donnent exactement les mêmes valeurs à chaque exécution.
struct LCG {
    private var etat: UInt64
    init(_ graine: UInt64) { etat = graine }
    mutating func suivant() -> UInt32 {
        etat = etat &* 6364136223846793005 &+ 1442695040888963407
        return UInt32(truncatingIfNeeded: etat >> 32)
    }
}

// MARK: - Point d'entrée

@main
struct VerifieADBCrypto {

    static func main() {
        let j = Journal()

        ordreDesOctets(j)
        inverseModulaire(j)
        constanteRR(j)
        blobAndroid(j)
        asn1(j)
        messagesDErreur(j)
        cleReelle(j)

        print("\n" + String(repeating: "─", count: 60))
        if j.echecs.isEmpty {
            print("\(j.total) vérifications, aucun échec.")
            exit(0)
        }
        print("\(j.total) vérifications, \(j.echecs.count) ÉCHEC(S) :")
        for echec in j.echecs { print("  • \(echec)") }
        exit(1)
    }

    // MARK: 1. Ordre des octets

    static func ordreDesOctets(_ j: Journal) {
        j.section("1. Ordre des octets")

        let octets: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
        let mots = ADBBigInt.words(fromBigEndian: octets, wordCount: 2)
        j.verifie("lecture big-endian → mots poids faible en tête",
                  mots == [0x0506_0708, 0x0102_0304],
                  "obtenu \(String(describing: mots))")

        let avecZeros: [UInt8] = [0x00, 0x00, 0x00] + octets
        j.verifie("zéros de tête du DER ignorés",
                  ADBBigInt.words(fromBigEndian: avecZeros, wordCount: 2) == mots)

        j.verifie("valeur plus courte alignée à droite",
                  ADBBigInt.words(fromBigEndian: [0xAB], wordCount: 2) == [0x0000_00AB, 0x0000_0000])

        j.verifie("débordement refusé",
                  ADBBigInt.words(fromBigEndian: [0x01] + octets, wordCount: 2) == nil)

        j.egalHex("aller-retour big-endian",
                  ADBBigInt.bigEndianBytes(from: mots!), octets)

        // Le point critique du blob : la zone n est le renversement exact du
        // modulo big-endian.
        j.egalHex("sérialisation blob = renversement du big-endian",
                  ADBBigInt.littleEndianBlobBytes(from: mots!),
                  octets.reversed())

        let grand = Vecteurs.modulo
        let motsGrand = ADBBigInt.words(fromBigEndian: grand, wordCount: 64)!
        j.egal("modulo de 2048 bits → 64 mots", motsGrand.count, 64)
        j.egal("longueur en bits du modulo", ADBBigInt.bitLength(motsGrand), 2048)
        j.egalHex("aller-retour sur 2048 bits",
                  ADBBigInt.bigEndianBytes(from: motsGrand), grand)
        j.egalHex("renversement sur 2048 bits",
                  ADBBigInt.littleEndianBlobBytes(from: motsGrand),
                  grand.reversed())
        j.egal("mot de poids faible = 4 derniers octets big-endian",
               motsGrand[0], 0xE521_2DAB)
        j.egal("mot de poids fort = 4 premiers octets big-endian",
               motsGrand[63], 0xD5B7_5E9D)
    }

    // MARK: 2. n0inv

    static func inverseModulaire(_ j: Journal) {
        j.section("2. Inverse modulaire sur 32 bits (n0inv)")

        // Vecteurs calculables de tête : 3 × 0x55555555 = 0xFFFFFFFF, etc.
        let attendus: [(UInt32, UInt32, UInt32)] = [
            (1, 0x0000_0001, 0xFFFF_FFFF),
            (3, 0xAAAA_AAAB, 0x5555_5555),
            (5, 0xCCCC_CCCD, 0x3333_3333),
            (7, 0xB6DB_6DB7, 0x4924_9249),
            (0xFFFF_FFFF, 0xFFFF_FFFF, 0x0000_0001),
        ]
        for (x, inverse, n0inv) in attendus {
            j.egal("inverse de \(x) mod 2^32", ADBBigInt.modularInverse32(x), Optional(inverse))
            j.egal("n0inv de \(x)", ADBBigInt.n0inv(modulusLowWord: x), Optional(n0inv))
        }

        j.verifie("entier pair non inversible", ADBBigInt.modularInverse32(4) == nil)
        j.verifie("n0inv d'un entier pair refusé", ADBBigInt.n0inv(modulusLowWord: 0) == nil)

        // Balayage : la propriété doit tenir pour tout mot impair.
        var mauvais = 0
        var x: UInt32 = 1
        while x < 200_001 {
            if let inv = ADBBigInt.modularInverse32(x), inv &* x != 1 { mauvais += 1 }
            if let n0 = ADBBigInt.n0inv(modulusLowWord: x), n0 &* x != 0xFFFF_FFFF { mauvais += 1 }
            x &+= 2
        }
        j.egal("balayage 100 000 mots impairs : inv·x = 1 et n0inv·x = −1", mauvais, 0)

        var rng = LCG(0x5EED_1234)
        var mauvaisAleatoires = 0
        for _ in 0..<50_000 {
            let v = rng.suivant() | 1
            guard let inv = ADBBigInt.modularInverse32(v),
                  let n0 = ADBBigInt.n0inv(modulusLowWord: v) else {
                mauvaisAleatoires += 1
                continue
            }
            if inv &* v != 1 || n0 &* v != 0xFFFF_FFFF { mauvaisAleatoires += 1 }
        }
        j.egal("50 000 mots pseudo-aléatoires", mauvaisAleatoires, 0)

        // Le vecteur figé de la vraie clé.
        let mots = ADBBigInt.words(fromBigEndian: Vecteurs.modulo, wordCount: 64)!
        j.egal("n0inv du modulo figé",
               ADBBigInt.n0inv(modulusLowWord: mots[0]), Optional(Vecteurs.n0inv))
    }

    // MARK: 3. rr

    static func constanteRR(_ j: Journal) {
        j.section("3. Constante de Montgomery rr")

        // Petits modulos vérifiables à la main :
        //   2^4 ≡ 1 (mod 5) et 4 | 64  → 2^64 ≡ 1
        //   2^3 ≡ 1 (mod 7) et 64 ≡ 1 (mod 3) → 2^64 ≡ 2
        //   2^6 ≡ 1 (mod 9) et 64 ≡ 4 (mod 6) → 2^64 ≡ 16 ≡ 7
        let aLaMain: [([UInt32], [UInt32], String)] = [
            ([2],  [0], "2^64 mod 2 = 0"),
            ([3],  [1], "2^64 mod 3 = 1"),
            ([5],  [1], "2^64 mod 5 = 1"),
            ([7],  [2], "2^64 mod 7 = 2"),
            ([9],  [7], "2^64 mod 9 = 7"),
            ([0xFFFF_FFFF], [1], "2^64 mod (2^32−1) = 1"),
            // Sur deux mots : 2^32 ≡ −1 (mod 2^32+1) donc 2^128 = (2^32)^4 ≡ 1.
            ([1, 1], [1, 0], "2^128 mod (2^32+1) = 1"),
            // 2^128 mod 2^32 = 0 — exerce la soustraction sur retenue sortante.
            ([0, 1], [0, 0], "2^128 mod 2^32 = 0"),
            ([0xFFFF_FFFF, 0xFFFF_FFFF], [1, 0], "2^128 mod (2^64−1) = 1"),
        ]
        for (n, attendu, note) in aLaMain {
            j.verifie(note, ADBBigInt.montgomeryRR(modulus: n) == attendu,
                      "obtenu \(String(describing: ADBBigInt.montgomeryRR(modulus: n)))")
        }

        j.verifie("modulo vide refusé", ADBBigInt.montgomeryRR(modulus: []) == nil)
        j.verifie("modulo 0 refusé", ADBBigInt.montgomeryRR(modulus: [0, 0]) == nil)
        j.verifie("modulo 1 refusé", ADBBigInt.montgomeryRR(modulus: [1, 0]) == nil)

        // Croisement avec l'arithmétique 64 bits native sur tous les petits
        // modulos — c'est là que se voient les retenues perdues.
        var divergences = 0
        for n in 2...4000 where ADBBigInt.montgomeryRR(modulus: [UInt32(n)]) != [Reference.rrUnMot(UInt32(n))] {
            divergences += 1
        }
        j.egal("modulos 2…4000 croisés avec l'arithmétique 64 bits", divergences, 0)

        var rng = LCG(0xC0FF_EE01)
        var divergencesAleatoires = 0
        for _ in 0..<2_000 {
            let n = max(2, rng.suivant())
            if ADBBigInt.montgomeryRR(modulus: [n]) != [Reference.rrUnMot(n)] { divergencesAleatoires += 1 }
        }
        j.egal("2 000 modulos d'un mot pseudo-aléatoires", divergencesAleatoires, 0)

        // Multi-mots croisé avec l'implémentation à limbes de 8 bits.
        var divergencesMulti = 0
        for taille in [2, 3, 5, 8] {
            for _ in 0..<20 {
                var octets = (0..<(taille * 4)).map { _ in UInt8(truncatingIfNeeded: rng.suivant()) }
                octets[0] |= 0x80          // modulo pleine largeur
                octets[octets.count - 1] |= 1
                let mots = ADBBigInt.words(fromBigEndian: octets, wordCount: taille)!
                let obtenu = ADBBigInt.bigEndianBytes(from: ADBBigInt.montgomeryRR(modulus: mots)!)
                if obtenu != Reference.rrOctets(moduloBigEndian: octets) { divergencesMulti += 1 }
            }
        }
        j.egal("80 modulos multi-mots croisés avec les limbes de 8 bits", divergencesMulti, 0)

        // Le vecteur figé : 4096 doublements sur 64 mots.
        let mots = ADBBigInt.words(fromBigEndian: Vecteurs.modulo, wordCount: 64)!
        let rr = ADBBigInt.montgomeryRR(modulus: mots)!
        j.egalHex("rr = 2^4096 mod n (vecteur figé)",
                  ADBBigInt.bigEndianBytes(from: rr), Vecteurs.rr)
        j.egalHex("rr recalculé par les limbes de 8 bits",
                  Reference.rrOctets(moduloBigEndian: Vecteurs.modulo), Vecteurs.rr)
        j.verifie("rr < n", ADBBigInt.isLess(rr, mots))
    }

    // MARK: 4. Blob Android

    static func blobAndroid(_ j: Journal) {
        j.section("4. Blob de clé publique Android")

        let modulo = Vecteurs.modulo
        let blob = try! ADBPublicKeyBlob.binary(modulusBigEndian: modulo, exponent: 65537)

        j.egal("taille du blob", blob.count, 524)
        j.egal("taille annoncée par la constante", ADBPublicKeyBlob.binarySize, 524)
        j.egalHex("modulus_size_words = 64 en little-endian",
                  Array(blob[0..<4]), [0x40, 0x00, 0x00, 0x00])
        j.egalHex("n0inv en little-endian",
                  Array(blob[4..<8]), [0xFD, 0x9A, 0x37, 0x5B])
        j.egalHex("zone n = renversement du modulo big-endian",
                  Array(blob[8..<264]), modulo.reversed())
        j.egalHex("zone rr = renversement de rr big-endian",
                  Array(blob[264..<520]), Vecteurs.rr.reversed())
        j.egalHex("exposant 65537 en little-endian",
                  Array(blob[520..<524]), [0x01, 0x00, 0x01, 0x00])

        let ligne = try! ADBPublicKeyBlob.line(modulusBigEndian: modulo, exponent: 65537)
        j.egal("longueur du base64", ligne.count - ADBPublicKeyBlob.commentaire.count, 700)
        j.verifie("commentaire « multitv@ios » en fin de ligne",
                  ligne.hasSuffix(" multitv@ios"))
        j.verifie("ligne complète identique au vecteur figé",
                  ligne == Vecteurs.ligne,
                  "obtenu \(String(ligne.prefix(24)))…")

        let charge = try! ADBPublicKeyBlob.authPayload(modulusBigEndian: modulo, exponent: 65537)
        j.egal("charge AUTH = ligne + 1 octet", charge.count, ligne.utf8.count + 1)
        j.verifie("charge AUTH terminée par un octet nul", charge.last == 0)

        // Exposant 3 accepté (adbd le connaît), 5 refusé.
        j.neLevePas("exposant 3 accepté") {
            _ = try ADBPublicKeyBlob.binary(modulusBigEndian: modulo, exponent: 3)
        }
        j.leve("exposant 5 refusé") {
            _ = try ADBPublicKeyBlob.binary(modulusBigEndian: modulo, exponent: 5)
        }
        j.leve("modulo de 1024 bits refusé") {
            _ = try ADBPublicKeyBlob.binary(modulusBigEndian: Array(modulo[0..<128]), exponent: 65537)
        }
        j.leve("modulo trop large refusé") {
            _ = try ADBPublicKeyBlob.binary(modulusBigEndian: [0x01] + modulo, exponent: 65537)
        }
    }

    // MARK: 5. ASN.1

    static func asn1(_ j: Journal) {
        j.section("5. Mini-parseur ASN.1")

        // Vecteur minuscule, lisible à l'œil :
        // SEQUENCE { INTEGER 0x00FF01, INTEGER 0x010001 }
        let petit = Hex.octets("300a020300ff010203010001")
        let lu = try! ADBDER.parseRSAPublicKey(petit)
        j.egalHex("modulo du vecteur minuscule", lu.modulus, [0xFF, 0x01])
        j.egal("exposant du vecteur minuscule", lu.exponent, 65537)
        j.egalHex("ré-encodage du vecteur minuscule",
                  ADBDER.encodeRSAPublicKey(modulus: [0xFF, 0x01], exponent: 65537), petit)

        // Le DER réel produit par OpenSSL : forme longue de la longueur, octet
        // nul de signe devant le modulo.
        let der = Vecteurs.der
        let cle = try! ADBDER.parseRSAPublicKey(der)
        j.egalHex("modulo extrait du DER OpenSSL", cle.modulus, Vecteurs.modulo)
        j.egal("exposant extrait du DER OpenSSL", cle.exponent, 65537)
        j.egal("forme longue de longueur exercée", der[1], 0x82)
        j.egalHex("ré-encodage identique au DER OpenSSL",
                  ADBDER.encodeRSAPublicKey(modulus: cle.modulus, exponent: cle.exponent), der)

        // Aller-retour sur des magnitudes qui déclenchent l'octet de signe.
        for magnitude in [[UInt8](repeating: 0xFF, count: 32),
                          [0x7F] + [UInt8](repeating: 0x00, count: 31),
                          [0x01],
                          [0x80]] {
            let encode = ADBDER.encodeRSAPublicKey(modulus: magnitude, exponent: 3)
            let relu = try! ADBDER.parseRSAPublicKey(encode)
            j.egalHex("aller-retour \(Hex.court(magnitude))", relu.modulus, magnitude)
            j.egal("aller-retour exposant \(Hex.court(magnitude))", relu.exponent, 3)
        }

        j.leve("DER vide refusé") { _ = try ADBDER.parseRSAPublicKey([]) }
        j.leve("DER tronqué refusé") { _ = try ADBDER.parseRSAPublicKey([0x30]) }
        j.leve("contenu tronqué refusé") { _ = try ADBDER.parseRSAPublicKey(Hex.octets("300a020301")) }
        j.leve("balise externe erronée refusée") {
            _ = try ADBDER.parseRSAPublicKey(Hex.octets("310a020300ff010203010001"))
        }
        j.leve("longueur indéfinie refusée") {
            _ = try ADBDER.parseRSAPublicKey(Hex.octets("3080020300ff0102030100010000"))
        }
        j.leve("octets excédentaires refusés") {
            _ = try ADBDER.parseRSAPublicKey(petit + [0x00])
        }
        j.leve("entier négatif refusé") {
            _ = try ADBDER.parseRSAPublicKey(Hex.octets("30060201ff020103"))
        }
        j.leve("exposant sur 5 octets refusé") {
            _ = try ADBDER.parseRSAPublicKey(Hex.octets("300a02010302050102030405"))
        }
        j.leve("champ supplémentaire refusé") {
            _ = try ADBDER.parseRSAPublicKey(Hex.octets("3009020103020103020103"))
        }
    }

    // MARK: 6. Messages d'erreur

    static func messagesDErreur(_ j: Journal) {
        j.section("6. Messages destinés à l'utilisateur")

        let toutes: [ADBCryptoError] = [
            .trousseau(-25300),
            .generationCle("détail"),
            .clePubliqueIntrouvable,
            .derIllisible("détail"),
            .moduloInattendu(bits: 1024),
            .exposantNonSupporte(5),
            .jetonInvalide(taille: 4),
            .signatureRefusee("détail"),
            .preparationCleImpossible,
        ]
        var muettes = 0
        for erreur in toutes where (erreur.errorDescription ?? "").count < 20 { muettes += 1 }
        j.egal("chaque erreur porte un message rédigé", muettes, 0)

        // Aucun jargon de protocole ne doit fuir jusqu'à l'utilisateur.
        let jargon = ["AUTH", "rejected", "failed", "error:", "OSStatus"]
        var fuites: [String] = []
        for erreur in toutes {
            let texte = erreur.errorDescription ?? ""
            for mot in jargon where texte.contains(mot) { fuites.append(mot) }
        }
        j.verifie("aucun jargon anglais dans les messages", fuites.isEmpty, "\(fuites)")
    }

    // MARK: 7. Clé réelle (éphémère, sans trousseau)

    static func cleReelle(_ j: Journal) {
        j.section("7. Clé RSA réelle (éphémère — le trousseau n'est pas testé ici)")

        // `kSecAttrIsPermanent: false` : rien n'est écrit dans le trousseau, ce
        // qui permet d'exercer le vrai chemin de code depuis un binaire de ligne
        // de commande sans droits d'accès.
        let attributs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: false] as [String: Any],
        ]
        var erreur: Unmanaged<CFError>?
        guard let cle = SecKeyCreateRandomKey(attributs as CFDictionary, &erreur) else {
            j.verifie("génération RSA-2048 éphémère", false,
                      "\(erreur?.takeRetainedValue().localizedDescription ?? "cause inconnue")")
            return
        }
        j.verifie("génération RSA-2048 éphémère", true)

        do {
            let composants = try ADBCrypto.publicKeyComponents(of: cle)
            j.egal("modulo de 256 octets", composants.modulus.count, 256)
            j.egal("exposant 65537", composants.exponent, 65537)

            let ligne = try ADBPublicKeyBlob.line(
                modulusBigEndian: composants.modulus,
                exponent: composants.exponent
            )
            j.egal("ligne de 712 caractères", ligne.count, 712)

            let blob = try ADBPublicKeyBlob.binary(
                modulusBigEndian: composants.modulus,
                exponent: composants.exponent
            )
            j.egalHex("zone n du blob = renversement du modulo réel",
                      Array(blob[8..<264]), composants.modulus.reversed())

            // Signature d'un « jeton » de 20 octets, exactement comme le fait la
            // TV : le jeton EST traité comme une empreinte SHA-1.
            let jeton = Data((0..<20).map { UInt8($0) })
            let signature = try ADBCrypto.signature(forToken: jeton, with: cle)
            j.egal("signature de 256 octets", signature.count, 256)

            guard let publique = SecKeyCopyPublicKey(cle) else {
                j.verifie("clé publique extraite", false)
                return
            }
            var verifErreur: Unmanaged<CFError>?
            let valide = SecKeyVerifySignature(
                publique,
                .rsaSignatureDigestPKCS1v15SHA1,
                jeton as CFData,
                signature as CFData,
                &verifErreur
            )
            j.verifie("signature PKCS#1 v1.5 / SHA-1 vérifiée par la clé publique", valide)

            let faux = Data((0..<20).map { UInt8(255 - $0) })
            let refusee = !SecKeyVerifySignature(
                publique,
                .rsaSignatureDigestPKCS1v15SHA1,
                faux as CFData,
                signature as CFData,
                &verifErreur
            )
            j.verifie("signature refusée sur un autre jeton", refusee)

            j.leve("jeton de 19 octets refusé") {
                _ = try ADBCrypto.signature(forToken: Data(count: 19), with: cle)
            }
        } catch {
            j.verifie("chaîne complète sur clé réelle", false, "\(error)")
        }
    }
}
