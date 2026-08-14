//  DirectBackend.swift — le mode direct assemblé.
//
//  Remplace le serveur : registre local, contrôleurs par appareil, moteur de
//  scènes et découverte réseau, le tout dans l'app. Il produit un `ServerState`
//  strictement identique à celui du mode serveur — les 14 écrans ne voient
//  aucune différence, c'était tout l'intérêt de l'abstraction `TVBackend`.
//
//  En mode direct, c'est le TÉLÉPHONE qui découvre les TV — et c'est cohérent :
//  c'est lui qui devra leur parler. Un scan fait ailleurs pourrait trouver des
//  appareils que le téléphone ne peut pas joindre.

import Foundation
import Network

actor DirectBackend: TVBackend {

    nonisolated var kind: BackendKind { .direct }

    private let store = DirectStore()
    private var controleurs: [String: DirectDeviceController] = [:]

    // MARK: - Contrôleurs

    private func controleur(_ id: String) async throws -> DirectDeviceController {
        if let c = controleurs[id] { return c }
        guard let record = await store.devices().first(where: { $0.id == id }) else {
            throw DirectError.message("Appareil inconnu : \(id)")
        }
        let c = DirectDeviceController(record: record)
        controleurs[id] = c
        return c
    }

    private func synchroniserControleurs() async -> [DirectDeviceController] {
        let records = await store.devices()
        let ids = Set(records.map(\.id))
        for (id, c) in controleurs where !ids.contains(id) {
            await c.stop()
            controleurs[id] = nil
        }
        var actifs: [DirectDeviceController] = []
        for r in records {
            if let c = controleurs[r.id], c.record == r {
                actifs.append(c)
            } else {
                if let ancien = controleurs[r.id] { await ancien.stop() }
                let c = DirectDeviceController(record: r)
                controleurs[r.id] = c
                actifs.append(c)
            }
        }
        return actifs
    }

    // MARK: - État

    func snapshot() async throws -> ServerState {
        let actifs = await synchroniserControleurs()

        // Rafraîchissement EN PARALLÈLE : chaque appareil a son propre verrou,
        // une TV injoignable ne doit pas retarder les autres.
        await withTaskGroup(of: Void.self) { groupe in
            for c in actifs { groupe.addTask { await c.refresh() } }
        }

        var etats: [DeviceState] = []
        for c in actifs { etats.append(await c.state()) }

        var pieces: [RoomState] = []
        for nom in etats.map(\.room).reduced() {
            pieces.append(RoomState(name: nom, devices: etats.filter { $0.room == nom }))
        }

        let custom = await store.scenes()
        return ServerState(
            brand: Brand(name: "MULTI TV", tagline: "pilotage direct"),
            rooms: pieces,
            devices: etats,
            scenes: DirectSceneEngine.catalogue(pieces: pieces, personnalisees: custom))
    }

    func catalog() async throws -> [CatalogType] {
        // Le catalogue sert aux guides d'installation. En direct, seul compte ce
        // que l'app sait piloter : le canal ADB.
        [
            CatalogType(
                id: "androidtv", label: "Android TV / Google TV",
                brands: ["Nvidia Shield", "Chromecast", "Sony", "Philips", "TCL", "Hisense", "Xiaomi"],
                defaultPort: 5555,
                capabilities: ["mute", "transport", "dpad", "power", "adb"],
                setup: SetupGuide(
                    title: "Activer le débogage réseau",
                    intro: "Sans lui, l'app ne peut pas piloter cet appareil.",
                    sections: [SetupSection(heading: "Sur la TV", steps: [
                        "Ouvre **Paramètres → Préférences de l'appareil → À propos**.",
                        "Appuie **7 fois** sur **Numéro de build** : les options de développement s'activent.",
                        "Reviens, ouvre **Options pour les développeurs**.",
                        "Active **Débogage USB** puis **Débogage réseau** (ou *Débogage ADB sans fil*).",
                        "Reviens dans l'app et lance un scan ; **autorise** la demande qui s'affiche sur la TV.",
                    ])])),
            CatalogType(
                id: "firetv", label: "Fire TV / Fire OS",
                brands: ["Amazon Fire TV", "Insignia", "Toshiba", "TCL Fire TV"],
                defaultPort: 5555,
                capabilities: ["mute", "transport", "dpad", "power", "adb"],
                setup: SetupGuide(
                    title: "Activer le débogage ADB",
                    intro: "Sans lui, l'app ne peut pas piloter cet appareil.",
                    sections: [SetupSection(heading: "Sur la TV", steps: [
                        "Ouvre **Paramètres → My Fire TV → À propos**.",
                        "Appuie **7 fois** sur le nom de l'appareil pour activer le mode développeur.",
                        "Reviens, ouvre **Options de développeur**.",
                        "Active **Débogage ADB** et **Applications inconnues**.",
                        "Reviens dans l'app et lance un scan ; **autorise** la demande sur la TV.",
                    ])])),
        ]
    }

    // MARK: - Contrôle

    func press(device: String, key: RemoteKey) async throws {
        try await controleur(device).press(key)
    }

    func setMuted(device: String, muted: Bool) async throws {
        try await controleur(device).setMuted(muted)
    }

    func standby(device: String) async throws {
        try await controleur(device).standby()
    }

    func reconnect(device: String) async throws -> ConnectResult {
        let etat = try await controleur(device).reconnect()
        return ConnectResult(ok: etat == "device", adb: etat, online: etat == "device")
    }

    /// Le PIN appartient au protocole Remote v2 ; le canal ADB s'autorise par
    /// une boîte de dialogue sur la TV, pas par un code.
    func sendPIN(device: String, pin: String) async throws {
        throw DirectError.message(
            "Cet appareil s'autorise directement sur la TV : accepte la demande de débogage affichée à l'écran.")
    }

    func setMuteIntent(device: String, muted: Bool) async throws {
        try await controleur(device).setMuteIntent(muted)
    }

    // MARK: - Scènes

    func runScene(id: String) async throws -> SceneRunResult {
        let actifs = await synchroniserControleurs()
        var etats: [String: DeviceState] = [:]
        for c in actifs { etats[c.record.id] = await c.state() }

        let plan = DirectSceneEngine.plan(
            id: id, controleurs: actifs, etats: etats, personnalisees: await store.scenes())

        // BEST-EFFORT, comme le serveur : une TV en échec n'empêche jamais les
        // autres d'agir, et on renvoie la liste des erreurs par appareil.
        var erreurs: [SceneError] = []
        await withTaskGroup(of: SceneError?.self) { groupe in
            for action in plan {
                groupe.addTask {
                    do { try await action.executer(); return nil } catch {
                        return SceneError(
                            device: action.nom, deviceId: action.id,
                            error: error.localizedDescription)
                    }
                }
            }
            for await e in groupe { if let e { erreurs.append(e) } }
        }
        return SceneRunResult(ok: erreurs.isEmpty, errors: erreurs)
    }

    // MARK: - Registre

    func devices() async throws -> [DeviceRecord] { await store.devices() }

    func addDevice(_ record: DeviceRecord) async throws -> DeviceRecord {
        try await store.add(record)
    }

    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord {
        let d = try await store.update(id: id, patch: patch)
        if let ancien = controleurs[id] { await ancien.stop(); controleurs[id] = nil }
        return d
    }

    func deleteDevice(id: String) async throws {
        try await store.remove(id: id)
        if let c = controleurs[id] { await c.stop(); controleurs[id] = nil }
    }

    func renameRoom(from: String, to: String) async throws -> Int {
        try await store.renameRoom(from: from, to: to)
    }

    func customScenes() async throws -> [CustomScene] { await store.scenes() }
    func saveScene(_ scene: CustomScene) async throws -> CustomScene { try await store.saveScene(scene) }
    func deleteScene(id: String) async throws { try await store.deleteScene(id: id) }

    // MARK: - Découverte

    func discover() async throws -> DiscoveryResult {
        let connus = Set(await store.devices().map(\.host))
        let result = await DirectDiscovery.scan()
        let candidats = result.candidates.map {
            DiscoveryCandidate(host: $0.host, port: $0.port, type: $0.type,
                               model: $0.model, ports: $0.ports, known: connus.contains($0.host))
        }
        return DiscoveryResult(subnets: result.subnets, candidates: candidats)
    }
}

nonisolated private extension Array where Element == String {
    /// Ordre d'apparition conservé, sans doublon : les pièces suivent l'ordre
    /// dans lequel l'utilisateur a ajouté ses appareils.
    func reduced() -> [String] {
        var vus = Set<String>()
        return filter { vus.insert($0).inserted }
    }
}
