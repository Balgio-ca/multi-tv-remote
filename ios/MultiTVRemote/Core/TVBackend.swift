//  TVBackend.swift — la frontière entre « ce que l'utilisateur demande » et
//  « qui l'exécute ».
//
//  Contrat figé par DIRECT-MODE.md §1. Deux implémentations : `ServerBackend`
//  (l'app parle au serveur Node, qui parle aux TV) et le pilotage direct
//  (l'app parle aux TV elle-même). Les vues ne connaissent ni l'un ni l'autre :
//  elles passent par l'AppStore, qui ne connaît que ce protocole.
//
//  `nonisolated` est indispensable : le projet est en isolation MainActor par
//  défaut, or un backend direct ouvre des sockets et signe des jetons. Hériter
//  du main actor mettrait la crypto et le réseau dans le fil de l'interface,
//  c'est-à-dire des saccades à chaque appui de touche.
//
//  Les erreurs levées ici sont lues par l'utilisateur final : chaque
//  implémentation lève des messages en français, prêts à afficher tels quels.

import Foundation

nonisolated protocol TVBackend: Sendable {
    var kind: BackendKind { get }

    func snapshot() async throws -> ServerState
    func catalog() async throws -> [CatalogType]

    func press(device: String, key: RemoteKey) async throws
    func setMuted(device: String, muted: Bool) async throws
    func standby(device: String) async throws
    func reconnect(device: String) async throws -> ConnectResult
    func sendPIN(device: String, pin: String) async throws
    func setMuteIntent(device: String, muted: Bool) async throws

    func runScene(id: String) async throws -> SceneRunResult

    func devices() async throws -> [DeviceRecord]
    func addDevice(_ record: DeviceRecord) async throws -> DeviceRecord
    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord
    func deleteDevice(id: String) async throws
    func renameRoom(from: String, to: String) async throws -> Int

    func customScenes() async throws -> [CustomScene]
    func saveScene(_ scene: CustomScene) async throws -> CustomScene
    func deleteScene(id: String) async throws

    func discover() async throws -> DiscoveryResult
}

nonisolated enum BackendKind: Hashable, Sendable { case direct, server(URL) }
