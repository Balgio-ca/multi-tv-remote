# App iOS — contrat d'architecture

> **Ce fichier est la source de vérité des interfaces.** Tout module est écrit
> contre les signatures ci-dessous. Ne pas les changer sans mettre à jour ce
> document : c'est ce qui permet d'écrire les écrans en parallèle sans que le
> projet cesse de compiler.

## Principes

- **L'app est un client de l'API HTTP du serveur** (`server/`). Aucune logique
  de pilotage n'est réimplémentée : le mute en boucle fermée, la sérialisation
  adb et les scènes vivent côté serveur. L'app affiche et déclenche.
- **Les messages d'erreur du serveur sont déjà en français** et pensés pour
  l'utilisateur final : on les affiche **tels quels**, jamais reformulés.
- **Best-effort** : une scène renvoie `200 + errors[]`. L'app montre les erreurs
  par appareil sans traiter l'ensemble comme un échec.
- **Rendu piloté par les capacités** : un appareil n'affiche que les contrôles
  que son pilote déclare (`capabilities`). Jamais de bouton qui ne peut marcher.
- Interface **en français**, iOS 26+, SwiftUI, **aucune dépendance tierce**.
- Isolation `MainActor` par défaut (réglage du projet) : ne pas parsemer le code
  de `@MainActor`, ce n'est utile que pour sortir de l'isolation.

## Arborescence (groupe synchronisé : tout `.swift` déposé ici est compilé)

```
MultiTVRemote/
  MultiTVRemoteApp.swift      point d'entrée
  Core/     Models, APIClient, AppStore, ServerDiscovery, Haptics
  Design/   Theme, GlassComponents
  Views/    un fichier par écran
```

## Core/Models.swift

Miroir exact du JSON du serveur. Tout est `Codable, Hashable, Sendable`.

```swift
struct Brand: Codable, Hashable, Sendable { let name: String; let tagline: String }

struct DeviceState: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let name: String
    let type: String            // "androidtv" | "firetv"
    let host: String
    let port: Int?
    let room: String
    let online: Bool
    let awake: Bool
    let paired: Bool
    let pairing: Bool
    let app: String?            // package Android au premier plan
    let volume: Int?            // 0-100, nil si inconnu
    let muted: Bool
    let adb: String             // device|unauthorized|offline|absent|inconnu
    let muteSource: String      // volume|device|events|intent|assumed
    let kind: String
    let capabilities: [String]
    func can(_ c: Capability) -> Bool
}

enum Capability: String, Sendable {
    case mute, volume, transport, dpad, power, appInfo, pairing, adb
}

struct RoomState: Codable, Hashable, Sendable, Identifiable {
    let name: String
    let devices: [DeviceState]
    var id: String { name }
}

struct SceneItem: Codable, Hashable, Sendable, Identifiable {
    let id: String              // "solo:dev_x", "silence:Salon", "scn_ab12cd"
    let label: String
    let sub: String?
    let kind: String            // solo|switch|silence|pause|off|custom
    let room: String?           // nil = toutes les pièces
    let deviceId: String?
    let custom: Bool?
}

struct ServerState: Codable, Hashable, Sendable {
    let brand: Brand
    let rooms: [RoomState]
    let devices: [DeviceState]
    let scenes: [SceneItem]
}

/// Fiche du registre (POST/PATCH /api/devices) — sans état runtime.
struct DeviceRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var type: String
    var host: String
    var port: Int?
    var room: String
}

struct SceneAction: Codable, Hashable, Sendable {
    var deviceId: String
    var action: String          // mute|unmute|play_pause|standby|key
    var key: String?            // requis si action == "key"
}

struct CustomScene: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var label: String
    var room: String?
    var actions: [SceneAction]
}

struct SceneError: Codable, Hashable, Sendable, Identifiable {
    let device: String
    let deviceId: String
    let error: String
    var id: String { deviceId }
}

struct SceneRunResult: Codable, Hashable, Sendable {
    let ok: Bool
    let errors: [SceneError]
}

struct SetupSection: Codable, Hashable, Sendable, Identifiable {
    let heading: String
    let steps: [String]
    var id: String { heading }
}

struct SetupGuide: Codable, Hashable, Sendable {
    let title: String?
    let intro: String?
    let sections: [SetupSection]?
}

struct CatalogType: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let label: String
    let brands: [String]?
    let defaultPort: Int?
    let capabilities: [String]?
    let setup: SetupGuide?
}

struct DiscoveryCandidate: Codable, Hashable, Sendable, Identifiable {
    let host: String
    let port: Int?
    let type: String
    let model: String?
    let ports: [Int]?
    let known: Bool?
    var id: String { host }
}

struct DiscoveryResult: Codable, Hashable, Sendable {
    let subnets: [String]
    let candidates: [DiscoveryCandidate]
}

struct ConnectResult: Codable, Hashable, Sendable {
    let ok: Bool?
    let adb: String
    let online: Bool?
}

struct Settings: Codable, Hashable, Sendable { let brandName: String; let tagline: String }

/// Touches acceptées par le serveur (src/keys.js) — toute autre valeur = 400.
enum RemoteKey: String, CaseIterable, Sendable {
    case mute, volDown = "vol_down", volUp = "vol_up"
    case playPause = "play_pause", power
    case up, down, left, right, ok, back, home, menu
    var frenchLabel: String { get }
}
```

## Core/APIClient.swift

```swift
enum APIError: LocalizedError, Sendable {
    case badURL
    case transport(String)      // réseau injoignable
    case server(Int, String)    // message FR du serveur, affiché tel quel
    case decoding(String)
    var errorDescription: String? { get }   // en français
}

struct APIClient: Sendable {
    let baseURL: URL
    init(baseURL: URL)

    func health() async -> Bool
    func state() async throws -> ServerState
    func catalog() async throws -> [CatalogType]

    func press(device: String, key: RemoteKey) async throws
    func connectADB(device: String) async throws -> ConnectResult
    func sendPIN(device: String, pin: String) async throws
    func setMuteIntent(device: String, muted: Bool) async throws

    func runScene(id: String) async throws -> SceneRunResult

    func devices() async throws -> [DeviceRecord]
    func addDevice(name: String, type: String, host: String, room: String, port: Int?) async throws -> DeviceRecord
    func updateDevice(id: String, patch: [String: String]) async throws -> DeviceRecord
    func deleteDevice(id: String) async throws
    func renameRoom(from: String, to: String) async throws -> Int

    func customScenes() async throws -> [CustomScene]
    func createScene(label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene
    func updateScene(id: String, label: String, room: String?, actions: [SceneAction]) async throws -> CustomScene
    func deleteScene(id: String) async throws

    func settings() async throws -> Settings
    func saveSettings(brandName: String?, tagline: String?) async throws -> Settings

    func discover() async throws -> DiscoveryResult
}
```

Détails imposés :
- `/api/scene/:id` : l'id contient `:` et des accents → **percent-encoder**.
- Timeout de requête court (5 s) : c'est un LAN, une attente longue ment à
  l'utilisateur. Le scan (`discover`) a son propre timeout de 30 s.
- Décoder l'erreur serveur `{"error": "..."}` et la remonter dans
  `.server(status, message)`.

## Core/AppStore.swift

```swift
enum ConnectionState: Equatable, Sendable {
    case needsSetup                 // aucun serveur enregistré
    case searching                  // découverte en cours
    case connected
    case unreachable(String)        // message affichable
}

@Observable final class AppStore {
    static let shared: AppStore

    private(set) var connection: ConnectionState
    private(set) var server: ServerState?
    private(set) var catalog: [CatalogType]
    private(set) var customScenes: [CustomScene]
    var activeRoom: String?
    private(set) var toast: ToastMessage?
    var serverURL: URL?             // persisté dans UserDefaults

    func start()                    // démarre le sondage (2,5 s)
    func stop()                     // suspend en arrière-plan
    func refreshNow() async

    func fire(_ scene: SceneItem) async
    func press(_ device: DeviceState, _ key: RemoteKey) async
    func toggleMute(_ device: DeviceState) async
    func connectADB(_ device: DeviceState) async
    func sendPIN(_ deviceId: String, _ code: String) async -> Bool
    func resyncMute(_ device: DeviceState) async

    // Pairing repoussé : mêmes règles que la PWA — la modale ne doit jamais
    // bloquer l'app, et l'oubli est effacé dès que l'appareil quitte le pairing.
    private(set) var dismissedPairings: Set<String>
    func dismissPairing(_ deviceId: String)
    func requestPairing(_ deviceId: String)
    var pairingDevice: DeviceState? { get }

    func show(_ message: String, ok: Bool)
}

struct ToastMessage: Identifiable, Equatable, Sendable {
    let id: UUID; let text: String; let ok: Bool
}
```

Règles :
- Sondage toutes les **2,5 s**, suspendu quand l'app passe en arrière-plan
  (économie de batterie et de réveils réseau).
- Après une action, rafraîchir immédiatement plutôt que d'inventer un état
  local : le serveur est la vérité (principe du mute en boucle fermée).
- Toute erreur remonte dans `toast` avec le message serveur **tel quel**.

## Core/ServerDiscovery.swift

```swift
struct FoundServer: Identifiable, Hashable, Sendable {
    let name: String; let url: URL; var id: URL { url }
}

@Observable final class ServerDiscovery {
    private(set) var found: [FoundServer]
    private(set) var isScanning: Bool
    func startBonjour()             // NWBrowser sur _multitv._tcp
    func stopBonjour()
    func scanSubnet() async         // repli : /healthz sur le /24 local, concurrence bornée
}
```

Le serveur s'annonce en mDNS (`server/src/mdns.js`) sous `_multitv._tcp`.
Le repli par sondage du sous-réseau existe parce que le mDNS traverse mal
certains routeurs et Wi-Fi invités.

## Core/Haptics.swift

```swift
enum Haptics {
    static func tap()       // action standard
    static func success()
    static func warning()
    static func selection()
}
```

## Design/Theme.swift

Palette reprise de l'interface web (identité « rack hi-fi phosphore »).

```swift
enum Palette {
    static let bg, panel, raise, line, text, dim, faint: Color
    static let green, amber, red, phosphor, custom: Color
    static func tint(forSceneKind kind: String) -> Color
    static func adbColor(_ state: String) -> Color
}

enum Typo {
    static func label(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font  // condensé
    static func mono(_ size: CGFloat) -> Font
}

extension String { var frenchAppName: String { get } }   // package → « YouTube »
```

Polices **système** (SF condensé / SF Mono) : pas de police embarquée, et
Dynamic Type reste respecté.

## Design/GlassComponents.swift

Traduction du langage Liquid Glass (iOS 26).

```swift
struct GlassCard<Content: View>: View { init(cornerRadius: CGFloat = 20, @ViewBuilder content: () -> Content) }
struct SceneTile: View { let scene: SceneItem; let isLive: Bool; let action: () -> Void }
struct ChipButton: View { let title: String; var tint: Color?; var isProminent: Bool; let action: () -> Void }
struct StatusLED: View { let device: DeviceState }
struct VUMeter: View { let volume: Int?; let muted: Bool }     // 20 segments, comme la PWA
struct SectionLabel: View { let text: String }
struct ToastView: View { let message: ToastMessage }
```

Règles de matière :
- `.glassEffect(...)` est **réservé** aux surfaces qui flottent au-dessus du
  contenu : barre de pièces, en-tête, feuilles modales, toast. Les tuiles et
  bandeaux utilisent une translucidité simple. Même budget que la PWA : chaque
  couche de flou se paie en GPU et en batterie.
- Regrouper les éléments de verre voisins dans un `GlassEffectContainer`.
- `.interactive()` uniquement sur ce qui répond au doigt.
- Cibles tactiles **≥ 44 pt**, actions principales dans la zone du pouce.
- Retour haptique sur les scènes et les actions d'appareil.
