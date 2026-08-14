//  verify-adb-wire.swift — vérification hors Xcode de la trame ADB.
//
//  Le protocole ADB est du binaire pur : une inversion d'octets, un boutisme
//  inversé ou un « vrai » CRC32 à la place de la somme des octets produisent
//  un handshake refusé SANS message d'erreur exploitable. On fige donc des
//  vecteurs calculés à la main, indépendamment du code testé.
//
//  Compiler et exécuter (rien d'autre que le compilateur n'est requis) :
//
//      cd ios
//      swiftc -swift-version 6 -O \
//          MultiTVRemote/Direct/ADB/ADBMessage.swift \
//          Tools/verify-adb-wire.swift -o /tmp/verify-adb-wire
//      /tmp/verify-adb-wire
//
//  Sortie : une ligne par contrôle, code de retour 1 au premier échec.

import Foundation

@main
struct VerifyADBWire {

    // MARK: - Petit harnais

    nonisolated(unsafe) static var echecs = 0

    static func verifie(_ titre: String, _ condition: @autoclosure () -> Bool,
                        _ detail: @autoclosure () -> String = "") {
        if condition() {
            print("  ok    \(titre)")
        } else {
            echecs += 1
            let d = detail()
            print("  ÉCHEC \(titre)\(d.isEmpty ? "" : " — \(d)")")
        }
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func octets(_ hex: String) -> Data {
        var out = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let fin = hex.index(index, offsetBy: 2)
            out.append(UInt8(hex[index ..< fin], radix: 16)!)
            index = fin
        }
        return out
    }

    /// Somme des octets recalculée avec un autre style d'écriture que celui
    /// du code testé : deux implémentations identiques par copier-coller ne
    /// prouveraient rien.
    static func sommeIndependante(_ data: Data) -> UInt32 {
        data.reduce(into: UInt32(0)) { total, octet in
            total = (total &+ UInt32(octet)) & 0xFFFF_FFFF
        }
    }

    // MARK: - Programme

    static func main() {
        print("Vérification de la trame ADB")

        constantes()
        sommeDeControle()
        vecteurCNXN()
        vecteurOKAY()
        allerRetour()
        fragmentation()
        rejets()
        banniere()

        print("")
        if echecs == 0 {
            print("TOUT PASSE")
            exit(0)
        } else {
            print("\(echecs) contrôle(s) en échec")
            exit(1)
        }
    }

    // MARK: 1. Constantes de commande

    /// Redérive chaque constante depuis son sigle ASCII, lu en little-endian.
    /// C'est LE piège du protocole : « CNXN » vaut 0x4E584E43, pas 0x434E584E.
    static func constantes() {
        print("\n[1] Constantes de commande (sigle ASCII relu en little-endian)")

        func attendu(_ sigle: String) -> UInt32 {
            let o = Array(sigle.utf8)
            return UInt32(o[0]) | UInt32(o[1]) << 8 | UInt32(o[2]) << 16 | UInt32(o[3]) << 24
        }

        let table: [(String, ADBCommand, UInt32)] = [
            ("CNXN", .connect, 0x4E58_4E43),
            ("AUTH", .auth,    0x4854_5541),
            ("OPEN", .open,    0x4E45_504F),
            ("OKAY", .okay,    0x5941_4B4F),
            ("WRTE", .write,   0x4554_5257),
            ("CLSE", .close,   0x4553_4C43),
        ]

        for (sigle, commande, fige) in table {
            let derive = attendu(sigle)
            verifie("\(sigle) = 0x\(String(fige, radix: 16, uppercase: true))",
                    commande.rawValue == fige && derive == fige,
                    "code=0x\(String(commande.rawValue, radix: 16)) dérivé=0x\(String(derive, radix: 16))")
            verifie("\(sigle) → sigle relisible", commande.sigle == sigle, commande.sigle)
        }

        // magic = command ^ 0xFFFFFFFF, sur les six commandes.
        for (sigle, commande, _) in table {
            let h = ADBMessage(command: commande).header
            verifie("\(sigle) magie = commande ^ 0xFFFFFFFF",
                    h.magic == commande.rawValue ^ 0xFFFF_FFFF && h.magieValide)
        }

        verifie("types AUTH : TOKEN=1, SIGNATURE=2, RSAPUBLICKEY=3",
                ADBAuthType.token.rawValue == 1
                && ADBAuthType.signature.rawValue == 2
                && ADBAuthType.publicKey.rawValue == 3)
    }

    // MARK: 2. Somme de contrôle

    /// `data_crc32` porte mal son nom : c'est la somme des octets modulo 2^32.
    static func sommeDeControle() {
        print("\n[2] Somme de contrôle (somme des octets, PAS un CRC32)")

        verifie("charge utile vide → 0", ADBMessage.checksum(Data()) == 0)
        verifie("« A » → 65", ADBMessage.checksum(Data("A".utf8)) == 65)
        verifie("4 × 0xFF → 1020",
                ADBMessage.checksum(Data(repeating: 0xFF, count: 4)) == 1020)

        // 0+1+…+255 = 255 × 256 / 2 = 32640
        let tousLesOctets = Data((0...255).map { UInt8($0) })
        verifie("octets 0x00…0xFF → 32640", ADBMessage.checksum(tousLesOctets) == 32640,
                "\(ADBMessage.checksum(tousLesOctets))")

        // Valeur calculée à la main sur la bannière du client (27 caractères
        // + l'octet nul) : 2637 = 0x0A4D.
        let banniere = ADBMessage.cString(ADBMessage.clientBanner)
        verifie("bannière « host::features=shell_v2,cmd\\0 » → 2637",
                ADBMessage.checksum(banniere) == 2637, "\(ADBMessage.checksum(banniere))")

        // Débordement volontaire : 5 × 0xFFFFFFFF octets impossibles, on prend
        // 2^32 octets à 1 ? Non — on vérifie le repli modulaire sur un cas
        // atteignable : 16 777 216 octets à 0xFF débordent 2^32.
        // (trop coûteux ici : on se contente de croiser les deux algorithmes)
        for taille in [0, 1, 7, 24, 1024, 65_535] {
            var brut = Data(count: taille)
            for i in 0 ..< taille { brut[i] = UInt8((i &* 37 &+ 11) & 0xFF) }
            verifie("croisement des deux algorithmes sur \(taille) octets",
                    ADBMessage.checksum(brut) == sommeIndependante(brut))
        }
    }

    // MARK: 3. Vecteur figé : CNXN

    /// En-tête calculé à la main :
    ///   command      0x4E584E43 → 43 4e 58 4e
    ///   arg0 version 0x01000000 → 00 00 00 01
    ///   arg1 256 Ko  0x00040000 → 00 00 04 00
    ///   data_length  28 = 0x1C  → 1c 00 00 00
    ///   data_crc32   2637=0x0A4D→ 4d 0a 00 00
    ///   magic        0xB1A7B1BC → bc b1 a7 b1
    static func vecteurCNXN() {
        print("\n[3] Vecteur figé — poignée de main CNXN")

        let enTeteAttendu = "434e584e00000001000004001c0000004d0a0000bcb1a7b1"
        let chargeAttendue = "686f73743a3a666561747572" + "65733d7368656c6c5f76322c636d6400"

        let message = ADBMessage.connect()
        let trame = message.encoded

        verifie("longueur totale = 24 + 28", trame.count == 52, "\(trame.count)")
        verifie("en-tête octet pour octet",
                hex(trame.prefix(24)) == enTeteAttendu, hex(trame.prefix(24)))
        verifie("charge utile terminée par l'octet nul",
                hex(trame.suffix(28)) == chargeAttendue, hex(trame.suffix(28)))
        verifie("arg1 = 262144 (256 Ko)", message.arg1 == 262_144)
        verifie("arg0 = version 0x01000000", message.arg0 == 0x0100_0000)

        // Relecture du même vecteur, en repartant des octets figés.
        var tampon = octets(enTeteAttendu + chargeAttendue)
        let relu = try! ADBMessage.decode(from: &tampon)
        verifie("décodage du vecteur figé", relu == message)
        verifie("tampon entièrement consommé", tampon.isEmpty)
    }

    // MARK: 4. Vecteur figé : OKAY

    /// Acquittement sans charge utile : somme et longueur nulles.
    ///   4f 4b 41 59 | 01 00 00 00 | 02 00 00 00 | 00×4 | 00×4 | b0 b4 be a6
    static func vecteurOKAY() {
        print("\n[4] Vecteur figé — acquittement OKAY(1, 2)")

        let attendu = "4f4b415901000000020000000000000000000000b0b4bea6"
        let trame = ADBMessage.okay(localID: 1, remoteID: 2).encoded

        verifie("24 octets, aucune charge utile", trame.count == 24, "\(trame.count)")
        verifie("octet pour octet", hex(trame) == attendu, hex(trame))
    }

    // MARK: 5. Aller-retour

    static func allerRetour() {
        print("\n[5] Aller-retour encodage → décodage")

        let cas: [ADBMessage] = [
            ADBMessage.connect(),
            ADBMessage.auth(.token, payload: Data(repeating: 0xA5, count: 20)),
            ADBMessage.auth(.signature, payload: Data(repeating: 0x5A, count: 256)),
            ADBMessage.auth(.publicKey, payload: Data("QUFBQQ== multitv@ios\0".utf8)),
            ADBMessage.open(localID: 1, service: "shell:getprop ro.product.model"),
            ADBMessage.open(localID: 0xFFFF_FFFF, service: "shell,v2,raw:dumpsys audio"),
            ADBMessage.okay(localID: 7, remoteID: 42),
            ADBMessage.write(localID: 7, remoteID: 42, payload: Data("volume is 5 in range [0..15]".utf8)),
            ADBMessage.close(localID: 7, remoteID: 42),
            ADBMessage(command: .write, arg0: 1, arg1: 2, payload: Data(repeating: 0xFF, count: 4096)),
        ]

        for message in cas {
            var tampon = message.encoded
            guard let relu = try? ADBMessage.decode(from: &tampon) else {
                verifie("aller-retour \(message.command.sigle)", false, "décodage impossible")
                continue
            }
            verifie("aller-retour \(message.command.sigle) (\(message.payload.count) o)",
                    relu == message && tampon.isEmpty)
        }

        // Régression : une Data tranchée garde les indices de son parent.
        // Indexer à partir de 0 au lieu de startIndex planterait ici.
        let rembourrage = Data(repeating: 0xCC, count: 13)
        let composite = rembourrage + ADBMessage.okay(localID: 3, remoteID: 4).encoded
        let tranche = composite.dropFirst(13)
        let surTranche = try! ADBMessage.decode(tranche)
        verifie("décodage d'une Data tranchée (startIndex ≠ 0)",
                surTranche?.message == ADBMessage.okay(localID: 3, remoteID: 4))
    }

    // MARK: 6. Fragmentation

    /// TCP ne respecte aucune frontière de message : l'en-tête lui-même
    /// arrive coupé. Le décodeur doit rendre nil sans consommer.
    static func fragmentation() {
        print("\n[6] Réassemblage d'un flux fragmenté")

        let messages = [
            ADBMessage.connect(),
            ADBMessage.okay(localID: 1, remoteID: 9),
            ADBMessage.write(localID: 1, remoteID: 9,
                             payload: Data(repeating: 0x41, count: 300)),
            ADBMessage.close(localID: 1, remoteID: 9),
        ]
        let flux = messages.reduce(into: Data()) { $0.append($1.encoded) }

        // Octet par octet : le pire cas.
        var tampon = Data()
        var recus: [ADBMessage] = []
        var nilsAvantPremier = 0
        var premierVu = false
        for octet in flux {
            tampon.append(octet)
            while let message = try! ADBMessage.decode(from: &tampon) {
                recus.append(message)
                premierVu = true
            }
            if !premierVu { nilsAvantPremier += 1 }
        }
        verifie("4 messages reconstitués octet par octet", recus == messages,
                "\(recus.count) reçus")
        verifie("aucune consommation avant complétude",
                nilsAvantPremier == 51, "\(nilsAvantPremier) au lieu de 51")
        verifie("tampon vidé en fin de flux", tampon.isEmpty)

        // Décodage par décalage (celui qu'utilise ADBConnection) sur le flux
        // complet, sans recopier le tampon à chaque message.
        var offset = 0
        var parDecalage: [ADBMessage] = []
        while let (message, consumed) = try! ADBMessage.decode(flux, from: offset) {
            parDecalage.append(message)
            offset += consumed
        }
        verifie("décodage par décalage identique", parDecalage == messages)
        verifie("décalage final = taille du flux", offset == flux.count)
    }

    // MARK: 7. Rejets

    static func rejets() {
        print("\n[7] Trames refusées")

        func erreur(_ tampon: Data, maxPayload: Int = ADBMessage.maxPayload) -> ADBWireError? {
            do {
                _ = try ADBMessage.decode(tampon, from: 0, maxPayload: maxPayload)
                return nil
            } catch let e as ADBWireError {
                return e
            } catch {
                return nil
            }
        }

        // Magie fausse : le seul contrôle que le démon fait vraiment.
        var magieCassee = ADBMessage.okay(localID: 1, remoteID: 2).encoded
        magieCassee[20] ^= 0xFF
        if case .magieInvalide = erreur(magieCassee) {
            verifie("magie incohérente refusée", true)
        } else {
            verifie("magie incohérente refusée", false, "\(String(describing: erreur(magieCassee)))")
        }

        // Commande inconnue, magie cohérente : le flux est valide mais parle
        // une commande qu'on n'implémente pas (SYNC, STLS…).
        let sync: UInt32 = 0x434E_5953
        let inconnue = ADBHeader(command: sync, arg0: 0, arg1: 0, dataLength: 0,
                                 dataChecksum: 0, magic: sync ^ 0xFFFF_FFFF).encoded
        if case .commandeInconnue(let valeur) = erreur(inconnue) {
            verifie("commande inconnue refusée", valeur == sync)
        } else {
            verifie("commande inconnue refusée", false)
        }

        // Longueur aberrante : refus AVANT toute allocation.
        let enorme = ADBHeader(command: ADBCommand.write.rawValue, arg0: 1, arg1: 2,
                               dataLength: 0x7FFF_FFFF, dataChecksum: 0,
                               magic: ADBCommand.write.rawValue ^ 0xFFFF_FFFF).encoded
        if case .chargeUtileTropGrande = erreur(enorme) {
            verifie("longueur aberrante refusée sans allouer", true)
        } else {
            verifie("longueur aberrante refusée sans allouer", false)
        }

        // Somme fausse mais non nulle = corruption réelle.
        var sommeCassee = ADBMessage.write(localID: 1, remoteID: 2,
                                           payload: Data("bonjour".utf8)).encoded
        sommeCassee[16] = sommeCassee[16] &+ 1
        if case .sommeDeControleInvalide = erreur(sommeCassee) {
            verifie("somme de contrôle fausse refusée", true)
        } else {
            verifie("somme de contrôle fausse refusée", false)
        }

        // Somme à zéro : tolérée (les démons récents ne la calculent plus).
        var sommeNulle = ADBMessage.write(localID: 1, remoteID: 2,
                                          payload: Data("bonjour".utf8)).encoded
        sommeNulle[16] = 0; sommeNulle[17] = 0; sommeNulle[18] = 0; sommeNulle[19] = 0
        let toleree = try? ADBMessage.decode(sommeNulle, from: 0)
        verifie("somme à zéro tolérée",
                toleree?.message.payload == Data("bonjour".utf8))

        // En-tête incomplet : nil, pas une erreur.
        let court = ADBMessage.okay(localID: 1, remoteID: 2).encoded.prefix(23)
        verifie("en-tête incomplet → nil (et non une erreur)",
                (try? ADBMessage.decode(Data(court), from: 0)) ?? nil == nil)
    }

    // MARK: 8. Bannière de la TV

    static func banniere() {
        print("\n[8] Bannière renvoyée par la TV")

        let shield = ADBMessage.cString(
            "device::ro.product.name=foster;ro.product.model=SHIELD Android TV;"
            + "ro.product.device=foster;features=cmd,stat_v2,shell_v2,abb")
        let b = ADBBanner(payload: shield)
        verifie("type de système", b.systemType == "device", b.systemType)
        verifie("modèle extrait", b.model == "SHIELD Android TV", b.model ?? "nil")
        verifie("shell_v2 détecté", b.supporteShellV2)
        verifie("liste des fonctionnalités", b.features.contains("cmd") && b.features.count == 4)

        // Fire TV : pas de shell_v2 sur les vieux Fire OS, et c'est la
        // référence AFT… qui trahit la famille.
        let fire = ADBMessage.cString(
            "device::ro.product.name=tank;ro.product.model=AFTKA;features=cmd")
        let f = ADBBanner(payload: fire)
        verifie("modèle Fire TV", f.model == "AFTKA", f.model ?? "nil")
        verifie("shell_v2 absent → repli shell brut", !f.supporteShellV2)

        // Bannière tronquée ou vide : aucun plantage, juste des champs vides.
        let vide = ADBBanner(payload: Data())
        verifie("bannière vide tolérée", vide.model == nil && vide.features.isEmpty)
        let partielle = ADBBanner(payload: Data("device".utf8))
        verifie("bannière partielle tolérée",
                partielle.systemType == "device" && partielle.model == nil)
    }
}
