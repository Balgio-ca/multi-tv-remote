//  DirectStore.swift — le registre local du mode direct.
//
//  En mode serveur, devices.json et scenes.json vivaient sur le NAS. Sans
//  serveur, c'est l'app qui les porte. On reprend telle quelle la leçon coûteuse
//  du serveur : ÉCRITURE ATOMIQUE (fichier temporaire puis remplacement). Une
//  écriture directe tronque avant de remplir — un plantage au mauvais moment
//  laissait un registre illisible, et le repli « repartir à vide » effaçait
//  silencieusement toutes les TV de l'utilisateur.
//
//  Corollaire appliqué ici : « fichier absent » (première installation) n'est
//  JAMAIS confondu avec « fichier illisible » (incident). Le second conserve une
//  copie de sauvegarde plutôt que de faire disparaître la configuration.

import Foundation

nonisolated struct DirectRegistry: Codable, Sendable {
    var devices: [DeviceRecord] = []
    var scenes: [CustomScene] = []
}

actor DirectStore {

    private var registry = DirectRegistry()
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("registre.json")
        // Chargement PARESSEUX : l'init d'un acteur est synchrone et ne peut pas
        // appeler ses propres méthodes isolées.
        charge = false
    }

    private var charge = false

    private func assurerCharge() {
        guard !charge else { return }
        charge = true
        load()
    }

    // MARK: - Persistance

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }  // première installation
        do {
            registry = try JSONDecoder().decode(DirectRegistry.self, from: Data(contentsOf: fileURL))
        } catch {
            // Fichier présent mais illisible : on garde la preuve au lieu de
            // l'écraser au prochain enregistrement.
            let secours = fileURL.deletingLastPathComponent()
                .appendingPathComponent("registre-illisible-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: secours)
            registry = DirectRegistry()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(registry) else { return }
        let tmp = fileURL.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    // MARK: - Appareils

    func devices() -> [DeviceRecord] { assurerCharge(); return registry.devices }

    func add(_ record: DeviceRecord) throws -> DeviceRecord {
        assurerCharge()
        var r = record
        if r.id.isEmpty { r.id = "dev_" + UUID().uuidString.prefix(8).lowercased() }
        guard !r.name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DirectError.message("Nom requis")
        }
        guard isValidIPv4(r.host) else {
            throw DirectError.message("Adresse IP invalide : \(r.host)")
        }
        if registry.devices.contains(where: { $0.host == r.host && ($0.port ?? 5555) == (r.port ?? 5555) }) {
            throw DirectError.message("Un appareil utilise déjà \(r.host)")
        }
        if r.room.trimmingCharacters(in: .whitespaces).isEmpty { r.room = "Salon" }
        registry.devices.append(r)
        save()
        return r
    }

    func update(id: String, patch: [String: String]) throws -> DeviceRecord {
        assurerCharge()
        guard let i = registry.devices.firstIndex(where: { $0.id == id }) else {
            throw DirectError.message("Appareil inconnu : \(id)")
        }
        var d = registry.devices[i]
        if let v = patch["name"], !v.isEmpty { d.name = v }
        if let v = patch["room"], !v.isEmpty { d.room = v }
        if let v = patch["type"], !v.isEmpty { d.type = v }
        if let v = patch["host"], !v.isEmpty {
            guard isValidIPv4(v) else { throw DirectError.message("Adresse IP invalide : \(v)") }
            d.host = v
        }
        if let v = patch["port"], let p = Int(v) { d.port = p }
        registry.devices[i] = d
        save()
        return d
    }

    func remove(id: String) throws {
        assurerCharge()
        guard let i = registry.devices.firstIndex(where: { $0.id == id }) else {
            throw DirectError.message("Appareil inconnu : \(id)")
        }
        registry.devices.remove(at: i)
        save()
    }

    func renameRoom(from: String, to: String) throws -> Int {
        assurerCharge()
        let nom = to.trimmingCharacters(in: .whitespaces)
        guard !nom.isEmpty else { throw DirectError.message("Nom de pièce requis") }
        var n = 0
        for i in registry.devices.indices where registry.devices[i].room == from {
            registry.devices[i].room = nom
            n += 1
        }
        if n > 0 { save() }
        return n
    }

    // MARK: - Scènes personnalisées

    func scenes() -> [CustomScene] { assurerCharge(); return registry.scenes }

    func saveScene(_ scene: CustomScene) throws -> CustomScene {
        assurerCharge()
        guard !scene.label.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DirectError.message("Nom de scène requis")
        }
        guard !scene.actions.isEmpty else {
            throw DirectError.message("Au moins une action est requise")
        }
        var s = scene
        if s.id.isEmpty { s.id = "scn_" + UUID().uuidString.prefix(8).lowercased() }
        if let i = registry.scenes.firstIndex(where: { $0.id == s.id }) {
            registry.scenes[i] = s
        } else {
            registry.scenes.append(s)
        }
        save()
        return s
    }

    func deleteScene(id: String) throws {
        assurerCharge()
        guard let i = registry.scenes.firstIndex(where: { $0.id == id }) else {
            throw DirectError.message("Scène inconnue : \(id)")
        }
        registry.scenes.remove(at: i)
        save()
    }

    private func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { p in Int(p).map { $0 >= 0 && $0 <= 255 } ?? false }
    }
}

/// Erreur porteuse d'un message DÉJÀ rédigé pour l'utilisateur final : c'est la
/// convention du projet, les messages remontent tels quels jusqu'à l'écran.
nonisolated struct DirectError: LocalizedError, Sendable {
    let texte: String
    var errorDescription: String? { texte }
    static func message(_ t: String) -> DirectError { DirectError(texte: t) }
}
