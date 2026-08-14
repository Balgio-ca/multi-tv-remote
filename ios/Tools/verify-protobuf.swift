//  verify-protobuf.swift — vérification de la couche protobuf du mode direct.
//
//  Pourquoi cet outil : le protocole est du binaire. Une inversion d'octets, un
//  numéro de champ décalé ou une sign-extension manquée ne se voient pas à
//  l'œil et ne produisent AUCUNE erreur — la TV ignore simplement le champ.
//  On fige donc des vecteurs calculés à la main, octet par octet, et on
//  compare. Les commentaires montrent le calcul : un vecteur qu'on ne sait pas
//  refaire à la main ne prouve rien.
//
//  Les vecteurs figés ci-dessous ont ensuite été confrontés, octet par octet, à
//  l'implémentation de référence (protobufjs chargeant les deux .proto du
//  paquet `androidtv-remote`) : PairingRequest, PairingOption,
//  PairingConfiguration, PairingSecret, PairingConfigurationAck, enveloppe à
//  request_case négatif, RemoteConfigure, RemoteSetActive, RemotePingResponse,
//  RemoteKeyInject et RemoteSetVolumeLevel sont identiques.
//
//  Compilation et exécution depuis `ios/` :
//
//      swiftc -swift-version 6 -default-isolation MainActor \
//          MultiTVRemote/Core/Models.swift \
//          MultiTVRemote/Direct/RemoteV2/Protobuf.swift \
//          MultiTVRemote/Direct/RemoteV2/PairingMessages.swift \
//          MultiTVRemote/Direct/RemoteV2/RemoteMessages.swift \
//          MultiTVRemote/Direct/RemoteV2/KeyCodes.swift \
//          Tools/verify-protobuf.swift -o /tmp/verify-protobuf && /tmp/verify-protobuf
//
//  `-default-isolation MainActor` reproduit le réglage du projet Xcode : c'est
//  ce qui vérifie que la couche protocole reste bien hors du main actor.
//
//  Sortie : une ligne par contrôle, code de retour 1 si l'un échoue.

import Foundation

// MARK: - Harnais

nonisolated final class Harness {
    private var passed = 0
    private var failed = 0

    func check(_ name: String, _ actual: [UInt8], _ expected: [UInt8]) {
        if actual == expected {
            passed += 1
            print("  ok   \(name)")
        } else {
            failed += 1
            print("  ÉCHEC \(name)")
            print("        attendu : \(hex(expected))")
            print("        obtenu  : \(hex(actual))")
        }
    }

    func check<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
        if actual == expected {
            passed += 1
            print("  ok   \(name)")
        } else {
            failed += 1
            print("  ÉCHEC \(name)")
            print("        attendu : \(expected)")
            print("        obtenu  : \(actual)")
        }
    }

    func expectThrows(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            failed += 1
            print("  ÉCHEC \(name) — aucune erreur levée")
        } catch {
            passed += 1
            print("  ok   \(name) — \(error.localizedDescription)")
        }
    }

    func section(_ title: String) {
        print("")
        print("\(title)")
    }

    func report() -> Int32 {
        print("")
        print("\(passed) contrôle(s) réussi(s), \(failed) en échec.")
        return failed == 0 ? 0 : 1
    }

    func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// MARK: - Programme

@main
nonisolated struct VerifyProtobuf {

    static func main() {
        let h = Harness()
        print("Vérification de la couche protobuf Android TV Remote v2")

        primitives(h)
        pairing(h)
        remote(h)
        framing(h)
        robustness(h)
        keys(h)

        exit(h.report())
    }

    // MARK: Primitives

    static func primitives(_ h: Harness) {
        h.section("Varints et zigzag")

        var w = ProtobufWriter()
        w.putVarint(0)
        w.putVarint(1)
        w.putVarint(127)
        w.putVarint(128)      // 0x80 -> 80 01
        w.putVarint(300)      // 0x12C -> AC 02
        w.putVarint(UInt64.max)
        h.check(
            "varints canoniques",
            w.bytes,
            [0x00, 0x01, 0x7F, 0x80, 0x01, 0xAC, 0x02]
                + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]
        )

        // Un int32 négatif est sign-étendu sur 64 bits : 10 octets.
        // -1 -> 0xFFFFFFFFFFFFFFFF -> FF x9 puis 01.
        var neg = ProtobufWriter()
        neg.int32(1, -1)
        h.check(
            "int32 négatif sign-étendu sur 10 octets",
            neg.bytes,
            [0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]
        )

        // Relecture : les 32 bits de poids faible redonnent bien -1.
        do {
            let reader = try ProtobufReader(neg.bytes)
            h.check("relecture d'un int32 négatif", reader.int32(1) ?? 0, Int32(-1))
        } catch {
            h.check("relecture d'un int32 négatif", "erreur \(error)", "aucune")
        }

        // proto3 : une valeur par défaut ne s'écrit pas.
        var defaults = ProtobufWriter()
        defaults.int32(1, 0)
        defaults.uint32(2, 0)
        defaults.bool(3, false)
        defaults.string(4, "")
        defaults.data(5, [])
        h.check("valeurs par défaut omises", defaults.bytes, [])

        // …mais un sous-message présent s'écrit même vide (tag 1, longueur 0).
        var empty = ProtobufWriter()
        empty.message(1) { _ in }
        h.check("sous-message vide écrit quand même", empty.bytes, [0x0A, 0x00])

        // ZigZag : -1 -> 1, 1 -> 2, -2 -> 3, 2 -> 4.
        h.check("zigzag(-1)", ProtobufWriter.zigZag(-1), UInt64(1))
        h.check("zigzag(1)", ProtobufWriter.zigZag(1), UInt64(2))
        h.check("zigzag(-2)", ProtobufWriter.zigZag(-2), UInt64(3))
        h.check("zigzag(2)", ProtobufWriter.zigZag(2), UInt64(4))
        h.check("zigzag(Int32.min)", ProtobufWriter.zigZag(Int64(Int32.min)), UInt64(4_294_967_295))
        h.check("zigzag inverse (Int64.min)", ProtobufWriter.unZigZag(ProtobufWriter.zigZag(Int64.min)), Int64.min)
        h.check("zigzag inverse (Int64.max)", ProtobufWriter.unZigZag(ProtobufWriter.zigZag(Int64.max)), Int64.max)

        // Un sint32 tient sur un octet là où un int32 en prendrait dix.
        var zz = ProtobufWriter()
        zz.sint32(1, -1)
        h.check("sint32(-1) = tag + 0x01", zz.bytes, [0x08, 0x01])
        do {
            let reader = try ProtobufReader(zz.bytes)
            h.check("relecture sint32", reader.sint32(1) ?? 0, Int32(-1))
        } catch {
            h.check("relecture sint32", "erreur \(error)", "aucune")
        }
    }

    // MARK: Appairage

    static func pairing(_ h: Harness) {
        h.section("Messages d'appairage (pairingmessage.proto)")

        // PairingRequest — calcul à la main :
        //   champ 1 protocol_version = 2   -> 08 02
        //   champ 2 status = 200           -> 10 C8 01           (200 = C8 01)
        //   champ 10 pairing_request       -> 52 <len> <corps>   (10<<3|2 = 0x52)
        //     corps : champ 1 service_name "multitv" -> 0A 07 6D 75 6C 74 69 74 76
        //             champ 2 client_name  "iPhone"  -> 12 06 69 50 68 6F 6E 65
        //     corps = 9 + 8 = 17 octets = 0x11
        //   total = 2 + 3 + 2 + 17 = 24 = 0x18, précédé de sa longueur.
        let request = PairingMessage.pairingRequest(serviceName: "multitv", clientName: "iPhone")
        h.check("PairingRequest (délimité)", request.encodedDelimited(), [
            0x18,
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0x52, 0x11,
            0x0A, 0x07, 0x6D, 0x75, 0x6C, 0x74, 0x69, 0x74, 0x76,
            0x12, 0x06, 0x69, 0x50, 0x68, 0x6F, 0x6E, 0x65,
        ])

        // PairingOption — le champ 20 a un tag sur DEUX octets :
        //   20<<3|2 = 162 -> varint A2 01.
        //   corps : input_encodings (champ 1, répété, message) = {type=3, len=6}
        //             -> 0A 04 08 03 10 06
        //           preferred_role (champ 3) = 1 (INPUT) -> 18 01
        //   corps = 8, total = 2 + 3 + 2 + 1 + 8 = 16 = 0x10.
        //   output_encodings reste vide : rien n'est écrit, comme la référence.
        h.check("PairingOption (hexadécimal, 6, rôle INPUT)", PairingMessage.pairingOption().encodedDelimited(), [
            0x10,
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0xA2, 0x01, 0x08,
            0x0A, 0x04, 0x08, 0x03, 0x10, 0x06,
            0x18, 0x01,
        ])

        // PairingConfiguration — champ 30 : 30<<3|2 = 242 -> F2 01.
        //   corps : encoding (champ 1) -> 0A 04 08 03 10 06
        //           client_role (champ 2) = 1 -> 10 01
        h.check("PairingConfiguration", PairingMessage.pairingConfiguration().encodedDelimited(), [
            0x10,
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0xF2, 0x01, 0x08,
            0x0A, 0x04, 0x08, 0x03, 0x10, 0x06,
            0x10, 0x01,
        ])

        // PairingSecret — champ 40 : 40<<3|2 = 322 -> C2 02.
        //   corps : champ 1 (octets) de 3 octets -> 0A 03 01 02 03
        h.check("PairingSecret", PairingMessage.pairingSecret([0x01, 0x02, 0x03]).encodedDelimited(), [
            0x0D,
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0xC2, 0x02, 0x05,
            0x0A, 0x03, 0x01, 0x02, 0x03,
        ])

        // request_case = -1 : sign-extension dans l'enveloppe elle-même.
        let unrecognized = PairingMessage(status: .ok, requestCase: -1, payload: .none)
        h.check("enveloppe avec request_case = -1", unrecognized.encodedDelimited(), [
            0x10,
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0x18, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01,
        ])

        // Aller-retour sur chaque message de l'échange.
        roundTripPairing(h, "PairingRequest", .request(PairingRequest(serviceName: "s", clientName: "c")))
        roundTripPairing(h, "PairingRequestAck", .requestAck(PairingRequestAck(serverName: "Shield")))
        roundTripPairing(h, "PairingOption", .option(PairingOption(
            inputEncodings: [.hexadecimal6],
            outputEncodings: [PairingEncoding(type: .qrCode, symbolLength: 1)],
            preferredRole: .input
        )))
        roundTripPairing(h, "PairingConfiguration", .configuration(PairingConfiguration()))
        roundTripPairing(h, "PairingConfigurationAck", .configurationAck(PairingConfigurationAck()))
        roundTripPairing(h, "PairingSecret", .secret(PairingSecret(secret: Array(0 ... 31))))
        roundTripPairing(h, "PairingSecretAck", .secretAck(PairingSecretAck(secret: [0xAB, 0xCD])))

        // Le message vide ne doit pas se confondre avec « champ absent » : c'est
        // lui qui déclenche l'affichage du code sur la TV.
        //  champ 31 : 31<<3|2 = 250 -> FA 01, puis une longueur nulle.
        let ack = PairingMessage(payload: .configurationAck(PairingConfigurationAck()))
        h.check("PairingConfigurationAck émis même vide", ack.encoded(), [
            0x08, 0x02,
            0x10, 0xC8, 0x01,
            0xFA, 0x01, 0x00,
        ])

        // Statuts : chaque cas doit produire un message utilisable tel quel.
        h.check("statut OK sans message", PairingStatus.ok.frenchMessage == nil, true)
        h.check("statut mauvais code", PairingStatus(rawValue: 402), .badSecret)
        h.check("statut inconnu conservé", PairingStatus(rawValue: 999), .other(999))
        for status in [PairingStatus.unknown, .error, .badConfiguration, .badSecret, .other(999)] {
            h.check("message français pour \(status.rawValue)", (status.frenchMessage ?? "").isEmpty, false)
        }
    }

    static func roundTripPairing(_ h: Harness, _ name: String, _ payload: PairingPayload) {
        let original = PairingMessage(status: .ok, payload: payload)
        do {
            let decoded = try PairingMessage.decode(original.encoded())
            h.check("aller-retour \(name)", decoded, original)
        } catch {
            h.check("aller-retour \(name)", "erreur \(error)", "aucune")
        }
    }

    // MARK: Télécommande

    static func remote(_ h: Harness) {
        h.section("Messages de télécommande (remotemessage.proto)")

        // RemoteKeyInject — le vecteur qui compte le plus : c'est la touche.
        //   champ 10 : 10<<3|2 = 0x52, longueur 5
        //     champ 1 key_code = 164 (KEYCODE_VOLUME_MUTE) -> 08 A4 01
        //     champ 2 direction = 3 (SHORT)                -> 10 03
        h.check("RemoteKeyInject VOLUME_MUTE / SHORT", RemoteMessage.keyInject(.volumeMute).encodedDelimited(), [
            0x07,
            0x52, 0x05,
            0x08, 0xA4, 0x01,
            0x10, 0x03,
        ])

        // DPAD_CENTER = 23 : varint sur un seul octet.
        h.check("RemoteKeyInject DPAD_CENTER / SHORT", RemoteMessage.keyInject(.dpadCenter).encodedDelimited(), [
            0x06,
            0x52, 0x04,
            0x08, 0x17,
            0x10, 0x03,
        ])

        // RemoteSetActive(622) — champ 2 : 2<<3|2 = 0x12.
        //   corps : champ 1 = 622 -> 08 EE 04   (622 = 0x26E -> EE 04)
        h.check("RemoteSetActive(622)", RemoteMessage.setActive().encodedDelimited(), [
            0x05,
            0x12, 0x03,
            0x08, 0xEE, 0x04,
        ])

        // RemotePingResponse(5) — champ 9 : 9<<3|2 = 0x4A.
        h.check("RemotePingResponse(5)", RemoteMessage.pingResponse(5).encodedDelimited(), [
            0x04,
            0x4A, 0x02,
            0x08, 0x05,
        ])

        // RemoteConfigure — vecteur relevé sur l'implémentation de référence
        // (protobufjs chargeant remotemessage.proto) avec les mêmes valeurs :
        //   champ 1 : 0A <52> | code1 = 622 -> 08 EE 04
        //   device_info (champ 2) : 12 2F | model "iPhone 17", vendor "Apple",
        //   unknown1 = 1, unknown2 = "1", package "multi-tv-remote", "1.0.0".
        h.check("RemoteConfigure", RemoteMessage.configure(model: "iPhone 17", vendor: "Apple").encodedDelimited(), [
            0x36,
            0x0A, 0x34,
            0x08, 0xEE, 0x04,
            0x12, 0x2F,
            0x0A, 0x09, 0x69, 0x50, 0x68, 0x6F, 0x6E, 0x65, 0x20, 0x31, 0x37,
            0x12, 0x05, 0x41, 0x70, 0x70, 0x6C, 0x65,
            0x18, 0x01,
            0x22, 0x01, 0x31,
            0x2A, 0x0F, 0x6D, 0x75, 0x6C, 0x74, 0x69, 0x2D, 0x74, 0x76,
            0x2D, 0x72, 0x65, 0x6D, 0x6F, 0x74, 0x65,
            0x32, 0x05, 0x31, 0x2E, 0x30, 0x2E, 0x30,
        ])

        // RemoteSetVolumeLevel construit à la main, puis décodé :
        //   champ 50 : 50<<3|2 = 402 -> 92 03, longueur 0x0B
        //     champ 3 player_model "TCL" -> 1A 03 54 43 4C
        //     champ 6 volume_max   = 100 -> 30 64
        //     champ 7 volume_level = 42  -> 38 2A
        //     champ 8 volume_muted= true -> 40 01
        let volumeBytes: [UInt8] = [
            0x92, 0x03, 0x0B,
            0x1A, 0x03, 0x54, 0x43, 0x4C,
            0x30, 0x64,
            0x38, 0x2A,
            0x40, 0x01,
        ]
        do {
            let message = try RemoteMessage.decode(volumeBytes)
            guard case .setVolumeLevel(let volume) = message.payload else {
                h.check("décodage RemoteSetVolumeLevel", "\(message.payload)", "setVolumeLevel")
                return
            }
            h.check("volume_max lu au champ 6", volume.volumeMax, UInt32(100))
            h.check("volume_level lu au champ 7", volume.volumeLevel, UInt32(42))
            h.check("volume_muted lu au champ 8", volume.volumeMuted, true)
            h.check("player_model lu au champ 3", volume.playerModel, "TCL")
            h.check("niveau ramené sur 100", volume.percent ?? -1, 42)
            h.check("réencodage identique", message.encoded(), volumeBytes)
        } catch {
            h.check("décodage RemoteSetVolumeLevel", "erreur \(error)", "aucune")
        }

        // Un maximum nul ne doit pas produire un pourcentage inventé.
        h.check("pourcentage inconnu si maximum nul", RemoteSetVolumeLevel().percent == nil, true)
        // Arrondi : 8/15 = 53,3 % -> 53.
        h.check(
            "pourcentage arrondi",
            RemoteSetVolumeLevel(volumeMax: 15, volumeLevel: 8).percent ?? -1,
            53
        )

        // Application au premier plan : app_package porte le numéro 12.
        let ime = RemoteMessage(payload: .imeKeyInject(RemoteImeKeyInject(
            appInfo: RemoteAppInfo(appPackage: "com.google.android.youtube.tv")
        )))
        do {
            let decoded = try RemoteMessage.decode(ime.encoded())
            guard case .imeKeyInject(let inject) = decoded.payload else {
                h.check("décodage RemoteImeKeyInject", "\(decoded.payload)", "imeKeyInject")
                return
            }
            h.check("app_package relu au champ 12", inject.appInfo.appPackage, "com.google.android.youtube.tv")
        } catch {
            h.check("décodage RemoteImeKeyInject", "erreur \(error)", "aucune")
        }

        // Aller-retour sur tous les messages modélisés.
        roundTripRemote(h, "RemoteConfigure", .configure(RemoteConfigure(
            deviceInfo: RemoteDeviceInfo(model: "iPhone 17", vendor: "Apple")
        )))
        roundTripRemote(h, "RemoteSetActive", .setActive(RemoteSetActive()))
        roundTripRemote(h, "RemotePingRequest", .pingRequest(RemotePingRequest(val1: 7, val2: 9)))
        roundTripRemote(h, "RemotePingResponse", .pingResponse(RemotePingResponse(val1: 7)))
        roundTripRemote(h, "RemoteKeyInject", .keyInject(RemoteKeyInject(.power, direction: .startLong)))
        roundTripRemote(h, "RemoteImeKeyInject", .imeKeyInject(RemoteImeKeyInject(
            appInfo: RemoteAppInfo(counter: 3, label: "YouTube", appPackage: "com.youtube"),
            textFieldStatus: RemoteTextFieldStatus(counterField: 1, value: "abc", label: "Recherche")
        )))
        roundTripRemote(h, "RemoteStart (allumée)", .start(RemoteStart(started: true)))
        roundTripRemote(h, "RemoteStart (éteinte)", .start(RemoteStart(started: false)))
        roundTripRemote(h, "RemoteSetVolumeLevel", .setVolumeLevel(RemoteSetVolumeLevel(
            playerModel: "SHIELD", volumeMax: 100, volumeLevel: 0, volumeMuted: true
        )))
        // Message imbriqué : RemoteError contient un RemoteMessage entier.
        roundTripRemote(h, "RemoteError (message imbriqué)", .error(RemoteError(
            value: true,
            message: RemoteMessage.keyInject(.volumeMute)
        )))
        // Message non modélisé (saisie clavier par lot, champ 21) : conservé brut.
        roundTripRemote(h, "message non modélisé conservé", .other(field: 21, payload: [0x08, 0x01]))

        // RemoteStart(false) : corps vide, mais le champ 40 doit être présent.
        //   champ 40 : 40<<3|2 = 322 -> C2 02, longueur 0.
        //
        // Seule divergence assumée avec l'implémentation de référence, qui
        // écrit ici C2 02 02 08 00 : protobufjs sérialise `started = false`
        // parce que la propriété existe dans l'objet JavaScript, là où proto3
        // permet de l'omettre. Les deux formes se relisent en `started = false`
        // — et `RemoteStart` est de toute façon un message que la TV nous
        // envoie, jamais l'inverse. Aucun message que nous ÉMETTONS ne porte de
        // valeur par défaut (version 2, statut 200, code 622, actif 622, code
        // de touche ≥ 3, direction 3, secret non vide).
        h.check(
            "RemoteStart(false) reste identifiable",
            RemoteMessage(payload: .start(RemoteStart(started: false))).encoded(),
            [0xC2, 0x02, 0x00]
        )
    }

    static func roundTripRemote(_ h: Harness, _ name: String, _ payload: RemotePayload) {
        let original = RemoteMessage(payload: payload)
        do {
            let decoded = try RemoteMessage.decode(original.encoded())
            h.check("aller-retour \(name)", decoded, original)
        } catch {
            h.check("aller-retour \(name)", "erreur \(error)", "aucune")
        }
    }

    // MARK: Trame

    static func framing(_ h: Harness) {
        h.section("Trame délimitée (arrivée TCP fragmentée)")

        let first = RemoteMessage.pingResponse(5).encodedDelimited()
        let second = RemoteMessage.keyInject(.volumeMute).encodedDelimited()

        // Deux messages collés : le lecteur doit rendre le premier puis le second.
        var buffer = first + second
        do {
            let a = try ProtobufFrame.take(from: &buffer)
            let b = try ProtobufFrame.take(from: &buffer)
            let c = try ProtobufFrame.take(from: &buffer)
            h.check("premier message extrait", a ?? [], Array(first.dropFirst()))
            h.check("second message extrait", b ?? [], Array(second.dropFirst()))
            h.check("tampon vidé", c == nil && buffer.isEmpty, true)
        } catch {
            h.check("extraction de deux messages collés", "erreur \(error)", "aucune")
        }

        // Livraison octet par octet : rien ne doit sortir avant le dernier.
        var trickle: [UInt8] = []
        var delivered = 0
        do {
            for byte in first {
                trickle.append(byte)
                while let payload = try ProtobufFrame.take(from: &trickle) {
                    delivered += 1
                    h.check("message reconstitué octet par octet", payload, Array(first.dropFirst()))
                }
            }
            h.check("un seul message livré", delivered, 1)
        } catch {
            h.check("livraison octet par octet", "erreur \(error)", "aucune")
        }

        // Message de plus de 127 octets : le préfixe passe sur deux octets.
        // C'est précisément ce que l'implémentation JS de référence ne sait pas
        // lire (elle suppose un préfixe d'un octet signé).
        //  Calcul à la main : corps de PairingRequest = 1 + 2 + 200 (nom de
        //  service) + 1 + 1 + 6 (nom de client) = 211 octets.
        //  Enveloppe = 2 (version) + 3 (statut) + 1 (tag du champ 10)
        //              + 2 (longueur 211 = D3 01) + 211 = 219 octets.
        //  Préfixe de trame = varint(219) = DB 01, soit deux octets.
        let longName = String(repeating: "a", count: 200)
        let long = PairingMessage.pairingRequest(serviceName: longName, clientName: "iPhone").encodedDelimited()
        h.check("préfixe de longueur sur deux octets", Array(long.prefix(2)), [0xDB, 0x01])
        h.check("longueur totale de la trame", long.count, 221)
        var longBuffer = long
        do {
            let payload = try ProtobufFrame.take(from: &longBuffer)
            let decoded = try PairingMessage.decode(payload ?? [])
            guard case .request(let request) = decoded.payload else {
                h.check("long message décodé", "\(decoded.payload)", "request")
                return
            }
            h.check("long message décodé", request.serviceName, longName)
            h.check("long tampon consommé", longBuffer.isEmpty, true)
        } catch {
            h.check("long message décodé", "erreur \(error)", "aucune")
        }

        // Longueur annoncée plus grande que le tampon : on attend, on n'échoue pas.
        var partial: [UInt8] = [0x10, 0x08, 0x02]
        do {
            let payload = try ProtobufFrame.take(from: &partial)
            h.check("message incomplet : on attend la suite", payload == nil, true)
            h.check("tampon incomplet préservé", partial, [0x10, 0x08, 0x02])
        } catch {
            h.check("message incomplet", "erreur \(error)", "aucune")
        }
    }

    // MARK: Robustesse

    static func robustness(_ h: Harness) {
        h.section("Robustesse du décodeur")

        // Champ inconnu de type fixed32 (5) et fixed64 (1) au milieu d'un
        // message : une TV plus récente peut en ajouter. On doit les enjamber
        // et continuer à lire les champs qui nous intéressent.
        //   champ 4, fixed32  : 4<<3|5 = 0x25, puis 4 octets
        //   champ 5, fixed64  : 5<<3|1 = 0x29, puis 8 octets
        let withUnknown: [UInt8] = [
            0x92, 0x03, 0x1D,
            0x25, 0xDE, 0xAD, 0xBE, 0xEF,
            0x29, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
            0x1A, 0x03, 0x54, 0x43, 0x4C,
            0x30, 0x64,
            0x38, 0x2A,
            0x40, 0x01,
            0x7A, 0x02, 0x41, 0x42,     // champ 15, longueur préfixée, inconnu
        ]
        do {
            let message = try RemoteMessage.decode(withUnknown)
            guard case .setVolumeLevel(let volume) = message.payload else {
                h.check("champs inconnus enjambés", "\(message.payload)", "setVolumeLevel")
                return
            }
            h.check("champs inconnus enjambés (niveau)", volume.volumeLevel, UInt32(42))
            h.check("champs inconnus enjambés (maximum)", volume.volumeMax, UInt32(100))
            h.check("champs inconnus enjambés (muet)", volume.volumeMuted, true)
        } catch {
            h.check("champs inconnus enjambés", "erreur \(error)", "aucune")
        }

        // Message tronqué : erreur explicite, en français.
        h.expectThrows("message tronqué signalé") {
            _ = try ProtobufReader([0x0A, 0x05, 0x01, 0x02])
        }
        // Varint jamais terminé.
        h.expectThrows("varint interminable signalé") {
            _ = try ProtobufReader([UInt8](repeating: 0xFF, count: 12))
        }
        // Numéro de champ nul.
        h.expectThrows("numéro de champ nul signalé") {
            _ = try ProtobufReader([0x00, 0x01])
        }
        // Groupes protobuf (format obsolète).
        h.expectThrows("groupe protobuf refusé") {
            _ = try ProtobufReader([0x0B])
        }

        // Un texte UTF-8 invalide ne doit PAS faire tomber le message : le
        // volume qui voyage à côté vaut plus qu'un libellé propre.
        //   champ 3 "TC" + 0xFF, puis volume_level = 42
        let badText: [UInt8] = [0x1A, 0x03, 0x54, 0x43, 0xFF, 0x38, 0x2A]
        do {
            let reader = try ProtobufReader(badText)
            h.check("texte invalide toléré", reader.string(3) != nil, true)
            h.check("champ voisin intact", reader.uint32(7) ?? 0, UInt32(42))
        } catch {
            h.check("texte invalide toléré", "erreur \(error)", "aucune")
        }

        // Répétition d'un champ scalaire : la dernière occurrence gagne.
        do {
            let reader = try ProtobufReader([0x08, 0x01, 0x08, 0x02])
            h.check("dernière occurrence gagnante", reader.int32(1) ?? 0, Int32(2))
        } catch {
            h.check("dernière occurrence gagnante", "erreur \(error)", "aucune")
        }
    }

    // MARK: Touches

    static func keys(_ h: Harness) {
        h.section("Table des codes de touches")

        let expected: [(RemoteKey, Int32)] = [
            (.mute, 164), (.volDown, 25), (.volUp, 24),
            (.playPause, 85), (.power, 26),
            (.up, 19), (.down, 20), (.left, 21), (.right, 22), (.ok, 23),
            (.back, 4), (.home, 3), (.menu, 82),
        ]
        for (key, code) in expected {
            h.check("\(key.rawValue) -> \(code)", key.androidKeyCode.rawValue, code)
        }
        h.check("toutes les touches de l'app sont mappées", expected.count, RemoteKey.allCases.count)

        h.check("KEYCODE_SLEEP", AndroidKeyCode.sleep.rawValue, 223)
        h.check("KEYCODE_WAKEUP", AndroidKeyCode.wakeup.rawValue, 224)
        h.check("nom Android", AndroidKeyCode.volumeMute.androidName, "KEYCODE_VOLUME_MUTE")

        // Aucun doublon dans la table : deux touches sur le même code
        // enverraient silencieusement la mauvaise commande.
        let codes = AndroidKeyCode.allCases.map(\.rawValue)
        h.check("codes tous distincts", Set(codes).count, codes.count)
    }
}
