// Vérification de l'encodeur DER contre des vecteurs FIGÉS.
//
// Pourquoi un outil séparé plutôt qu'un test d'app : ASN1.swift ne dépend que
// de Foundation, il se compile donc seul, sans simulateur ni cible iOS. Un
// certificat mal encodé ne se manifeste que par un échec d'appairage muet côté
// TV — le seul filet possible est un jeu de vecteurs connus.
//
// Usage :
//   swiftc -swift-version 6 \
//       ../MultiTVRemote/Direct/RemoteV2/ASN1.swift verify-asn1.swift \
//       -o /tmp/verify-asn1 && /tmp/verify-asn1

import Foundation

@main
nonisolated enum VerifyASN1 {

    nonisolated(unsafe) static var echecs = 0
    nonisolated(unsafe) static var reussites = 0

    static func hex(_ octets: [UInt8]) -> String {
        octets.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func verifier(_ titre: String, _ obtenu: [UInt8], _ attendu: [UInt8]) {
        if obtenu == attendu {
            reussites += 1
            print("ok   \(titre)")
        } else {
            echecs += 1
            print("ÉCHEC \(titre)")
            print("     attendu : \(hex(attendu))")
            print("     obtenu  : \(hex(obtenu))")
        }
    }

    static func verifier(_ titre: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            reussites += 1
            print("ok   \(titre)")
        } else {
            echecs += 1
            print("ÉCHEC \(titre) \(detail())")
        }
    }

    static func main() {
        print("— Encodeur DER : vecteurs figés —")

        // 1. Le cas canonique de l'énoncé : une SEQUENCE contenant un INTEGER.
        verifier("SEQUENCE { INTEGER 1 }",
                 ASN1.sequence([ASN1.integer(1)]),
                 [0x30, 0x03, 0x02, 0x01, 0x01])

        // 2. OID connu : sha256WithRSAEncryption. Les deux premiers arcs sont
        //    fusionnés (1.2 → 0x2A) et 840 / 113549 passent en base 128.
        verifier("OID 1.2.840.113549.1.1.11",
                 try! ASN1.objectIdentifier("1.2.840.113549.1.1.11"),
                 [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])

        verifier("OID 1.2.840.113549.1.1.1 (rsaEncryption)",
                 try! ASN1.objectIdentifier("1.2.840.113549.1.1.1"),
                 [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])

        verifier("OID 2.5.4.3 (commonName)",
                 try! ASN1.objectIdentifier("2.5.4.3"),
                 [0x06, 0x03, 0x55, 0x04, 0x03])

        // AlgorithmIdentifier complet : on le retrouve tel quel dans tout
        // certificat RSA/SHA-256 du monde réel.
        verifier("AlgorithmIdentifier sha256WithRSA + NULL",
                 ASN1.sequence([try! ASN1.objectIdentifier("1.2.840.113549.1.1.11"), ASN1.null()]),
                 [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D,
                  0x01, 0x01, 0x0B, 0x05, 0x00])

        // 3. Longueurs : la frontière 127/128 puis les formes longues.
        let court = ASN1.octetString([UInt8](repeating: 0x41, count: 127))
        verifier("OCTET STRING de 127 octets → forme courte",
                 Array(court.prefix(2)), [0x04, 0x7F])
        verifier("… taille totale 129", court.count == 129, "(\(court.count))")

        let limite = ASN1.octetString([UInt8](repeating: 0x41, count: 128))
        verifier("OCTET STRING de 128 octets → forme longue 0x81",
                 Array(limite.prefix(3)), [0x04, 0x81, 0x80])

        let deuxCents = ASN1.octetString([UInt8](repeating: 0x00, count: 200))
        verifier("OCTET STRING de 200 octets → 04 81 C8",
                 Array(deuxCents.prefix(3)), [0x04, 0x81, 0xC8])
        verifier("… taille totale 203", deuxCents.count == 203, "(\(deuxCents.count))")

        let troisCents = ASN1.octetString([UInt8](repeating: 0x00, count: 300))
        verifier("OCTET STRING de 300 octets → 04 82 01 2C",
                 Array(troisCents.prefix(4)), [0x04, 0x82, 0x01, 0x2C])
        verifier("… taille totale 304", troisCents.count == 304, "(\(troisCents.count))")

        verifier("longueur 0", ASN1.lengthBytes(0), [0x00])
        verifier("longueur 65535", ASN1.lengthBytes(65535), [0x82, 0xFF, 0xFF])
        verifier("longueur 65536", ASN1.lengthBytes(65536), [0x83, 0x01, 0x00, 0x00])

        // 4. INTEGER : zéros de tête interdits, octet de signe obligatoire.
        verifier("INTEGER 0", ASN1.integer(0), [0x02, 0x01, 0x00])
        verifier("INTEGER 2", ASN1.integer(2), [0x02, 0x01, 0x02])
        verifier("INTEGER 127", ASN1.integer(127), [0x02, 0x01, 0x7F])
        verifier("INTEGER 128 (octet de signe)", ASN1.integer(128), [0x02, 0x02, 0x00, 0x80])
        verifier("INTEGER 65537", ASN1.integer(65537), [0x02, 0x03, 0x01, 0x00, 0x01])
        verifier("INTEGER -1", ASN1.integer(-1), [0x02, 0x01, 0xFF])
        verifier("INTEGER magnitude FF → octet de signe",
                 ASN1.integer(magnitude: [0xFF]), [0x02, 0x02, 0x00, 0xFF])
        verifier("INTEGER magnitude 00 00 7F → zéros retirés",
                 ASN1.integer(magnitude: [0x00, 0x00, 0x7F]), [0x02, 0x01, 0x7F])
        verifier("INTEGER magnitude vide → 0",
                 ASN1.integer(magnitude: []), [0x02, 0x01, 0x00])
        // Numéro de série d'un certificat : 20 octets commençant par 0x01,
        // donc positif sans ajout — c'est ce que fait l'implémentation de
        // référence (CertificateGenerator.js).
        let serie: [UInt8] = [0x01] + [UInt8](repeating: 0xAB, count: 19)
        verifier("INTEGER numéro de série (20 octets, intact)",
                 ASN1.integer(magnitude: serie), [0x02, 0x14] + serie)

        // 5. BIT STRING, OCTET STRING, NULL, étiquette contextuelle.
        verifier("BIT STRING AA BB", ASN1.bitString([0xAA, 0xBB]), [0x03, 0x03, 0x00, 0xAA, 0xBB])
        verifier("OCTET STRING 01 02", ASN1.octetString([0x01, 0x02]), [0x04, 0x02, 0x01, 0x02])
        verifier("NULL", ASN1.null(), [0x05, 0x00])
        verifier("[0] EXPLICIT INTEGER 2 (version v3)",
                 ASN1.contextExplicit(0, ASN1.integer(2)),
                 [0xA0, 0x03, 0x02, 0x01, 0x02])

        // 6. Chaînes.
        verifier("PrintableString « OU »", try! ASN1.printableString("OU"), [0x13, 0x02, 0x4F, 0x55])
        verifier("UTF8String « Salon »",
                 ASN1.utf8String("Salon"),
                 [0x0C, 0x05, 0x53, 0x61, 0x6C, 0x6F, 0x6E])
        verifier("directoryString ASCII → PrintableString",
                 ASN1.directoryString("Multi TV Remote"),
                 [0x13, 0x0F] + Array("Multi TV Remote".utf8))
        verifier("directoryString accentué → UTF8String",
                 ASN1.directoryString("Séjour"),
                 [0x0C, 0x07] + Array("Séjour".utf8))
        verifier("PrintableString refuse l'accent",
                 (try? ASN1.printableString("Séjour")) == nil)

        // 7. SET / RDN : SET { SEQUENCE { OID commonName, PrintableString } }.
        verifier("RDN CN=A",
                 ASN1.set([ASN1.sequence([try! ASN1.objectIdentifier("2.5.4.3"),
                                          try! ASN1.printableString("A")])]),
                 [0x31, 0x0A, 0x30, 0x08, 0x06, 0x03, 0x55, 0x04, 0x03, 0x13, 0x01, 0x41])

        // 8. Dates. Le pivot de 2050 est ce qui empêche une expiration en 2099
        //    d'être relue comme 1999.
        let janvier2024 = Date(timeIntervalSince1970: 1_704_164_645) // 2024-01-02T03:04:05Z
        verifier("UTCTime 2024-01-02T03:04:05Z",
                 ASN1.utcTime(janvier2024),
                 [0x17, 0x0D] + Array("240102030405Z".utf8))
        verifier("time() choisit UTCTime avant 2050",
                 ASN1.time(janvier2024),
                 [0x17, 0x0D] + Array("240102030405Z".utf8))

        var composants = DateComponents()
        composants.year = 2099
        composants.month = 1
        composants.day = 1
        var calendrier = Calendar(identifier: .gregorian)
        calendrier.timeZone = .gmt
        let an2099 = calendrier.date(from: composants)!
        verifier("GeneralizedTime 2099-01-01T00:00:00Z",
                 ASN1.generalizedTime(an2099),
                 [0x18, 0x0F] + Array("20990101000000Z".utf8))
        verifier("time() bascule en GeneralizedTime après 2050",
                 ASN1.time(an2099),
                 [0x18, 0x0F] + Array("20990101000000Z".utf8))

        // 9. Assemblage réel : SubjectPublicKeyInfo d'une clé RSA-2048.
        //    Son en-tête est universellement connu — 30 82 01 22 30 0D 06 09
        //    2A 86 48 86 F7 0D 01 01 01 05 00 03 82 01 0F 00 — et sa taille
        //    totale vaut 294 octets. Ce vecteur éprouve d'un coup les formes
        //    longues, l'OID, le NULL, le BIT STRING et l'imbrication.
        let modulo: [UInt8] = [0xC0] + [UInt8](repeating: 0x5A, count: 255)
        let pkcs1 = ASN1.sequence([ASN1.integer(magnitude: modulo),
                                   ASN1.integer(magnitude: [0x01, 0x00, 0x01])])
        verifier("RSAPublicKey PKCS#1 = 270 octets", pkcs1.count == 270, "(\(pkcs1.count))")
        let spki = ASN1.sequence([
            ASN1.sequence([try! ASN1.objectIdentifier("1.2.840.113549.1.1.1"), ASN1.null()]),
            ASN1.bitString(pkcs1)
        ])
        verifier("SubjectPublicKeyInfo RSA-2048 : en-tête connu",
                 Array(spki.prefix(24)),
                 [0x30, 0x82, 0x01, 0x22, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86,
                  0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03,
                  0x82, 0x01, 0x0F, 0x00])
        verifier("SubjectPublicKeyInfo RSA-2048 : 294 octets",
                 spki.count == 294, "(\(spki.count))")

        // 10. Relecture : le modulo et l'exposant doivent revenir en magnitude
        //     nue, forme exigée par le SHA-256 du secret d'appairage.
        do {
            let relu = try ASN1.parseRSAPublicKey(pkcs1)
            verifier("parseRSAPublicKey → modulo", relu.modulus, modulo)
            verifier("parseRSAPublicKey → exposant", relu.exponent, [0x01, 0x00, 0x01])
        } catch {
            echecs += 1
            print("ÉCHEC parseRSAPublicKey a levé : \(error)")
        }

        verifier("parseRSAPublicKey rejette des données tronquées",
                 (try? ASN1.parseRSAPublicKey(Array(pkcs1.prefix(40)))) == nil)
        verifier("parseRSAPublicKey rejette une étiquette étrangère",
                 (try? ASN1.parseRSAPublicKey([0x31, 0x03, 0x02, 0x01, 0x01])) == nil)

        print("—")
        print("\(reussites) vérifications réussies, \(echecs) échec(s)")
        exit(echecs == 0 ? 0 : 1)
    }
}
