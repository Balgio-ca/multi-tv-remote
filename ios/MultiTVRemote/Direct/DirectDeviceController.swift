//  DirectDeviceController.swift — un appareil, sa connexion, son état.
//
//  Porte le canal ADB d'UNE TV et la logique de mute. Chaque contrôleur a son
//  PROPRE verrou (l'acteur) : contrairement au serveur, qui devait tout
//  sérialiser derrière un démon adb partagé, nous possédons ici nos sockets —
//  deux TV peuvent donc être pilotées en parallèle. En revanche une décision
//  composée (lire → décider → écrire → vérifier) reste entièrement à l'intérieur
//  de l'acteur, sinon on réintroduit le TOCTOU que le serveur avait corrigé.
//
//  MUTE — ce que le matériel réel impose (mesuré sur Shield et Fire TV) :
//  le volume absolu (`cmd media_session volume --set`) est SANS EFFET sur un
//  boîtier qui sort en HDMI à volume fixe : il délègue son son au téléviseur.
//  On tente donc, dans l'ordre : valeur absolue vérifiée → touche MUTE vérifiée
//  par relecture → à défaut, suivi d'intention. Le mode réellement obtenu est
//  exposé (`muteSource`) pour que l'interface puisse être honnête : quand l'état
//  n'est pas lu sur la TV, elle affiche le bouton de resynchronisation.

import Foundation

actor DirectDeviceController {

    let record: DeviceRecord

    private let connexion: ADBConnection
    private let shell: ADBShell

    private var adbEtat = "inconnu"
    private var enLigne = false
    private var eveille = false
    private var modele: String?
    private var appCourante: String?

    private var volume: Int?          // 0-100
    private var volumeMax: Int?       // échelle native (souvent 15)
    private var muet = false
    private var source = "assumed"    // volume | device | intent | assumed
    private var niveauMemorise: Int?  // pour restaurer après un mute par valeur
    private var volumeAbsoluPossible: Bool?   // nil = pas encore tranché

    init(record: DeviceRecord) {
        self.record = record
        let c = ADBConnection(hote: record.host, port: UInt16(record.port ?? 5555))
        self.connexion = c
        self.shell = ADBShell(connexion: c)
    }

    // MARK: - Cycle de vie

    func connect() async -> String {
        do {
            try await connexion.connect()
            adbEtat = "device"
            enLigne = true
        } catch let e as ADBError {
            adbEtat = Self.etatDepuis(e)
            enLigne = false
        } catch {
            adbEtat = "offline"
            enLigne = false
        }
        return adbEtat
    }

    func reconnect() async -> String {
        // Pas de danse disconnect/connect comme avec le démon adb : on ferme la
        // socket et on rouvre. C'est un gain net du mode direct.
        await connexion.disconnect()
        volumeAbsoluPossible = nil   // « Connecter » doit tout réparer
        return await connect()
    }

    func stop() async {
        await connexion.disconnect()
    }

    private static func etatDepuis(_ e: ADBError) -> String {
        let d = (e.errorDescription ?? "").lowercased()
        if d.contains("autoris") { return "unauthorized" }
        return "offline"
    }

    // MARK: - Rafraîchissement de l'état

    func refresh() async {
        if adbEtat != "device" {
            _ = await connect()
            guard adbEtat == "device" else { return }
        }

        if modele == nil {
            modele = try? await shell.sortie("getprop ro.product.model", delai: .seconds(4))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Éveil : dumpsys power est filtré SUR L'APPAREIL, une sortie complète
        // fait plusieurs centaines de kilo-octets pour trois lignes utiles.
        if let p = try? await shell.sortie(
            "dumpsys power | grep -m2 -E 'mWakefulness=|Display Power'", delai: .seconds(5)) {
            eveille = p.contains("Awake") || p.contains("state=ON")
        }

        await lireAudio()
        enLigne = true
    }

    /// Lit l'état audio réel dans dumpsys. C'est notre source de vérité quand
    /// elle répond : elle donne le mute ET l'échelle de volume.
    private func lireAudio() async {
        guard let bloc = try? await shell.sortie(
            "dumpsys audio | grep -A8 '^- STREAM_MUSIC:'", delai: .seconds(6)),
              !bloc.isEmpty else { return }

        if let m = DirectAudioParsers.muet(bloc) {
            muet = m
            if source != "volume" { source = "device" }
        }
        if let v = DirectAudioParsers.volume(bloc) {
            volumeMax = v.max
            volume = v.max > 0 ? Int(round(Double(v.niveau) / Double(v.max) * 100)) : nil
            if v.niveau > 0 { niveauMemorise = v.niveau }
        }
    }

    // MARK: - Actions

    func press(_ key: RemoteKey) async throws {
        if key == .mute { return try await setMuted(!muet) }
        guard let code = AndroidKeyCodes.code(for: key) else {
            throw DirectError.message("Touche non prise en charge : \(key.rawValue)")
        }
        try await envoyerTouche(code)
    }

    func standby() async throws {
        // Endormissement IDEMPOTENT (223 = SLEEP), jamais une bascule power :
        // une bascule rallume la moitié des TV au lieu de les éteindre.
        try await envoyerTouche(223)
        eveille = false
    }

    private func envoyerTouche(_ code: Int) async throws {
        try await assurerConnexion()
        _ = try await shell.run("input keyevent \(code)", delai: .seconds(5))
        enLigne = true
    }

    private func assurerConnexion() async throws {
        if adbEtat != "device" {
            let e = await connect()
            guard e == "device" else {
                throw DirectError.message(
                    e == "unauthorized"
                        ? "\(record.name) : autorise le débogage ADB sur la TV"
                        : "\(record.name) hors ligne")
            }
        }
    }

    /// Le mute en boucle fermée, dans l'ordre de fiabilité décroissante.
    func setMuted(_ desire: Bool) async throws {
        try await assurerConnexion()

        // 1) Valeur absolue, écrite PUIS vérifiée par relecture.
        if volumeAbsoluPossible != false, let max = volumeMax {
            let cible = desire ? 0 : (niveauMemorise ?? Swift.max(1, Int(Double(max) * 0.4)))
            _ = try? await shell.run("cmd media_session volume --stream 3 --set \(cible)", delai: .seconds(5))
            await lireAudio()
            if let v = volume {
                let obtenu = (v == 0)
                if obtenu == desire {
                    volumeAbsoluPossible = true
                    source = "volume"
                    muet = desire
                    return
                }
            }
            // Sans effet observable : ce matériel ne gère pas son propre volume
            // (sortie HDMI à volume fixe). On ne réessaiera plus par ce chemin.
            volumeAbsoluPossible = false
        }

        // 2) Touche MUTE, vérifiée par relecture de dumpsys.
        let avant = muet
        try await envoyerTouche(164)
        try? await Task.sleep(for: .milliseconds(600))
        await lireAudio()
        if muet == desire {
            source = "device"
            return
        }
        if muet != avant {
            // L'état bouge mais pas dans le bon sens : un second appui recale.
            try await envoyerTouche(164)
            try? await Task.sleep(for: .milliseconds(600))
            await lireAudio()
            if muet == desire { source = "device"; return }
        }

        // 3) Aucun retour observable : la touche part probablement en HDMI-CEC
        // vers le téléviseur. On suit l'INTENTION, et l'interface le dira.
        muet = desire
        source = "intent"
    }

    func setMuteIntent(_ m: Bool) {
        muet = m
        if source != "volume" && source != "device" { source = "intent" }
    }

    // MARK: - Capacités et état publiés

    /// Déclarées d'après ce que ce transport sait RÉELLEMENT faire : l'interface
    /// n'affiche jamais un bouton incapable d'agir.
    private var capacites: [String] {
        var c = ["mute", "transport", "dpad", "power", "adb"]
        if volumeAbsoluPossible != false && volumeMax != nil { c.append("volume") }
        if appCourante != nil { c.append("appInfo") }
        return c
    }

    func state() -> DeviceState {
        DeviceState(
            id: record.id, name: record.name, type: record.type,
            host: record.host, port: record.port, room: record.room,
            online: enLigne, awake: eveille,
            paired: true, pairing: false,
            app: appCourante,
            volume: volume, muted: muet,
            adb: adbEtat, muteSource: source,
            kind: record.type, capabilities: capacites)
    }

    func modeleDetecte() -> String? { modele }
}

// MARK: - Parseurs

/// Portés à l'identique du serveur (src/adb.js), parseurs éprouvés : ils
/// renvoient nil quand le signal est ambigu — JAMAIS de faux positif, c'est ce
/// qui empêche un solo de s'inverser.
nonisolated enum DirectAudioParsers {

    static func muet(_ dump: String) -> Bool? {
        if let r = dump.range(of: #"Muted:\s*(true|false)"#, options: .regularExpression) {
            return dump[r].lowercased().contains("true")
        }
        if let r = dump.range(of: #"Mute count:\s*(\d+)"#, options: .regularExpression),
           let n = Int(dump[r].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) {
            return n > 0
        }
        return nil
    }

    static func volume(_ dump: String) -> (niveau: Int, max: Int)? {
        func entier(_ motif: String) -> Int? {
            guard let r = dump.range(of: motif, options: .regularExpression) else { return nil }
            return Int(dump[r].components(separatedBy: CharacterSet.decimalDigits.inverted).joined())
        }
        guard let max = entier(#"Max:\s*\d+"#), max > 0 else { return nil }
        guard let niveau = entier(#"streamVolume:\s*\d+"#) else { return nil }
        return (niveau, max)
    }
}

/// Codes de touches Android. Les valeurs viennent du serveur (src/keys.js), qui
/// les tenait du protocole ; SLEEP 223 est utilisé pour un endormissement
/// idempotent plutôt qu'une bascule d'alimentation.
nonisolated enum AndroidKeyCodes {
    static func code(for key: RemoteKey) -> Int? {
        switch key {
        case .mute: 164
        case .volDown: 25
        case .volUp: 24
        case .playPause: 85
        case .power: 26
        case .up: 19
        case .down: 20
        case .left: 21
        case .right: 22
        case .ok: 23
        case .back: 4
        case .home: 3
        case .menu: 82
        }
    }
}
