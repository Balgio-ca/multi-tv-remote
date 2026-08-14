//  DirectSceneEngine.swift — les scènes, portées du serveur (src/scenes.js).
//
//  Les scènes sont des DONNÉES, pas du code en dur. Elles sont générées par
//  pièce, et une scène n'agit que sur les appareils qui en sont CAPABLES : une
//  TV sans transport est ignorée par Pause au lieu de produire une erreur
//  inutile dans la liste.

import Foundation

nonisolated struct SceneAction2: Sendable {
    let id: String
    let nom: String
    let executer: @Sendable () async throws -> Void
}

nonisolated enum DirectSceneEngine {

    // MARK: - Catalogue affiché

    static func catalogue(pieces: [RoomState], personnalisees: [CustomScene]) -> [SceneItem] {
        var out: [SceneItem] = []
        for piece in pieces {
            let multi = piece.devices.count > 1
            for d in piece.devices {
                out.append(SceneItem(
                    id: "solo:\(d.id)", label: d.name,
                    sub: multi ? "solo audio" : "son actif",
                    kind: "solo", room: piece.name, deviceId: d.id, custom: false))
            }
            if multi {
                out.append(SceneItem(id: "switch:\(piece.name)", label: "Switch",
                                     sub: "bascule le solo", kind: "switch",
                                     room: piece.name, deviceId: nil, custom: false))
            }
            out.append(SceneItem(id: "silence:\(piece.name)", label: "Silence",
                                 sub: multi ? "tout muet" : "muet", kind: "silence",
                                 room: piece.name, deviceId: nil, custom: false))
            out.append(SceneItem(id: "pause:\(piece.name)", label: "Pause",
                                 sub: multi ? "les deux" : "lecture", kind: "pause",
                                 room: piece.name, deviceId: nil, custom: false))
            out.append(SceneItem(id: "off:\(piece.name)", label: "Extinction",
                                 sub: multi ? "veille de la pièce" : "veille", kind: "off",
                                 room: piece.name, deviceId: nil, custom: false))
        }
        if pieces.count > 1 {
            out.append(SceneItem(id: "silence:*", label: "Silence total",
                                 sub: "toutes les pièces", kind: "silence",
                                 room: nil, deviceId: nil, custom: false))
            out.append(SceneItem(id: "off:*", label: "Tout éteindre",
                                 sub: "toutes les pièces", kind: "off",
                                 room: nil, deviceId: nil, custom: false))
        }
        for s in personnalisees {
            out.append(SceneItem(id: s.id, label: s.label, sub: "personnalisée",
                                 kind: "custom", room: s.room, deviceId: nil, custom: true))
        }
        return out
    }

    // MARK: - Exécution

    static func plan(id: String,
                     controleurs: [DirectDeviceController],
                     etats: [String: DeviceState],
                     personnalisees: [CustomScene]) -> [SceneAction2] {

        guard let sep = id.firstIndex(of: ":") else { return [] }
        let genre = String(id[id.startIndex..<sep])
        let arg = String(id[id.index(after: sep)...])

        func etat(_ c: DirectDeviceController) -> DeviceState? { etats[c.record.id] }
        func capable(_ c: DirectDeviceController, _ cap: String) -> Bool {
            etat(c)?.capabilities.contains(cap) ?? true
        }
        func dansPiece(_ nom: String) -> [DirectDeviceController] {
            nom == "*" ? controleurs : controleurs.filter { $0.record.room == nom }
        }
        func action(_ c: DirectDeviceController,
                    _ bloc: @escaping @Sendable (DirectDeviceController) async throws -> Void) -> SceneAction2 {
            SceneAction2(id: c.record.id, nom: c.record.name) { try await bloc(c) }
        }

        switch genre {
        case "solo":
            guard let cible = controleurs.first(where: { $0.record.id == arg }) else { return [] }
            let piece = cible.record.room
            return dansPiece(piece).filter { capable($0, "mute") }.map { c in
                let doitEtreMuet = c.record.id != cible.record.id
                return action(c) { try await $0.setMuted(doitEtreMuet) }
            }

        case "switch":
            let liste = dansPiece(arg).filter { capable($0, "mute") }
            guard !liste.isEmpty else { return [] }
            // L'appareil « au son » actuel, sinon le premier ; on passe au suivant.
            let index = liste.firstIndex { etat($0)?.muted == false }
            let suivant = liste[((index ?? -1) + 1) % liste.count]
            return liste.map { c in
                let doitEtreMuet = c.record.id != suivant.record.id
                return action(c) { try await $0.setMuted(doitEtreMuet) }
            }

        case "silence":
            return dansPiece(arg).filter { capable($0, "mute") }
                .map { c in action(c) { try await $0.setMuted(true) } }

        case "pause":
            return dansPiece(arg).filter { capable($0, "transport") }
                .map { c in action(c) { try await $0.press(.playPause) } }

        case "off":
            return dansPiece(arg).filter { capable($0, "power") }
                .map { c in action(c) { try await $0.standby() } }

        default:
            // Scène personnalisée : les actions s'exécutent dans l'ordre déclaré.
            guard let scene = personnalisees.first(where: { $0.id == id }) else { return [] }
            return scene.actions.compactMap { a in
                guard let c = controleurs.first(where: { $0.record.id == a.deviceId }) else { return nil }
                return action(c) { ctrl in
                    switch a.action {
                    case "mute": try await ctrl.setMuted(true)
                    case "unmute": try await ctrl.setMuted(false)
                    case "play_pause": try await ctrl.press(.playPause)
                    case "standby": try await ctrl.standby()
                    case "key":
                        if let k = a.key, let touche = RemoteKey(rawValue: k) {
                            try await ctrl.press(touche)
                        }
                    default: break
                    }
                }
            }
        }
    }
}
