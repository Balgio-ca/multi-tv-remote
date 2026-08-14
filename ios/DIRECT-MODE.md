# Mode direct — l'app pilote les TV sans serveur

> Complément d'[ARCHITECTURE.md](ARCHITECTURE.md). Ce document fixe le contrat
> de la couche de contrôle native. **Il fait autorité** pour tout ce qui touche
> aux protocoles.

## Pourquoi

Le mode serveur fonctionne, mais son premier écran demande à l'utilisateur de
faire tourner Docker sur un NAS. **C'est là qu'on perd tout le monde.** Le mode
direct supprime cette étape : installer l'app suffit.

Les deux protocoles sont réimplémentables nativement — c'est ce que font les
autres télécommandes de l'App Store. `adb` n'est pas qu'un binaire (interdit sur
iOS) : c'est un **protocole TCP**, et Android TV Remote v2 est du **TLS +
protobuf**. Rien n'exige un binaire externe.

## Ce que le mode direct ne remplace pas

À dire honnêtement dans l'app, pas à cacher :

| | Direct | Serveur |
|---|---|---|
| Installation | l'app suffit | NAS + Docker |
| Fonctionne téléphone éteint / absent | non | oui |
| Interface web, autre appareil, ordinateur | non | oui |
| Plusieurs téléphones | chacun sa clé, à autoriser sur chaque TV | une seule autorisation, état partagé |
| Automatisations planifiées | non | possible |

Les deux modes coexistent. Le choix se fait à l'installation et se change dans
les réglages.

---

## 1. L'abstraction

Toute l'interface existante passe par un protocole unique. **Les vues ne savent
jamais qui exécute.**

```swift
protocol TVBackend: Sendable {
    var kind: BackendKind { get }                    // .direct | .server(URL)

    func snapshot() async throws -> ServerState      // même type qu'en mode serveur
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

enum BackendKind: Hashable, Sendable { case direct, server(URL) }
```

`ServerBackend` enveloppe l'`APIClient` existant : il ne fait que traduire.
`DirectBackend` implémente tout localement. `AppStore` ne connaît que le
protocole — **son interface publique vers les vues ne change pas d'une ligne.**

---

## 2. Couche ADB (`Direct/ADB/`)

Cible : port **5555** en TCP. Sert au volume absolu, au mute vérifié, à l'état
d'éveil et au modèle de l'appareil — donc à tout ce qui rend le mute fiable.

### Trame

En-tête de 24 octets, little-endian :
`command`, `arg0`, `arg1`, `data_length`, `data_crc32`, `magic` (= `command ^ 0xFFFFFFFF`).

| Commande | Valeur |
|---|---|
| `CNXN` | `0x4E584E43` |
| `AUTH` | `0x48545541` |
| `OPEN` | `0x4E45504F` |
| `OKAY` | `0x59414B4F` |
| `WRTE` | `0x45545257` |
| `CLSE` | `0x45534C43` |

`CNXN` : `arg0` = version `0x01000000`, `arg1` = taille max de charge utile
(256 Ko), charge utile = `"host::features=shell_v2,cmd"` terminé par un octet nul.

### Authentification (le point délicat)

1. On envoie `CNXN`. La TV répond `AUTH` type **1 (TOKEN)** avec 20 octets.
2. On signe ces 20 octets avec notre clé RSA privée — **PKCS#1 v1.5, le jeton
   étant traité comme une empreinte SHA-1** (`SecKeyCreateSignature` avec
   `.rsaSignatureDigestPKCS1v15SHA1`). Réponse : `AUTH` type **2 (SIGNATURE)**.
3. Si la clé est inconnue, la TV renvoie un `AUTH TOKEN`. On envoie alors
   `AUTH` type **3 (RSAPUBLICKEY)** : la TV affiche « Autoriser le débogage
   ADB ? » avec l'empreinte. **C'est l'équivalent du PIN pour ce canal :
   l'interface doit le dire clairement, sinon l'utilisateur croit à un plantage.**
4. Acceptation → la TV envoie `CNXN`. On est connecté.

### Format de clé publique Android

Structure binaire, puis base64, puis `" multitv@ios"` :

```
uint32  modulus_size_words   // 64 pour RSA-2048
uint32  n0inv                // -(n[0]^-1) mod 2^32
uint32  n[64]                // modulo, mots little-endian, mot de POIDS FAIBLE en premier
uint32  rr[64]               // (2^32)^(2*64) mod n, même ordre
int32   exponent             // 65537
```

Deux calculs à faire soi-même (pas de grands entiers dans la bibliothèque
standard, et c'est inutile d'en importer une) :
- **`n0inv`** : inverse modulaire de `n[0]` modulo 2^32 par itération de Newton
  sur 32 bits, puis négation. Aucune arithmétique multi-mots nécessaire.
- **`rr = 2^4096 mod n`** : 4096 doublements successifs modulo `n`, chacun étant
  un décalage d'un bit suivi d'une soustraction conditionnelle. Une centaine de
  lignes d'arithmétique sur tableau de mots, pas davantage.

La clé est générée au premier lancement et stockée dans le **trousseau**
(`kSecAttrAccessibleAfterFirstUnlock` : les scènes doivent pouvoir partir depuis
un widget, écran verrouillé).

### Flux et shell

`OPEN` avec la charge utile `"shell:<commande>\0"` ouvre un flux ; la TV répond
`OKAY`, puis des `WRTE` qu'il faut acquitter par `OKAY`, et termine par `CLSE`.
Attention : `local-id` non nul et unique par flux, et **toujours acquitter**,
sinon la TV cesse d'émettre.

Commandes utilisées (identiques au serveur, elles sont éprouvées) :
`cmd media_session volume --stream 3 --get|--set N`, repli `media volume …`,
`dumpsys audio`, `dumpsys power`, `input keyevent N`, `getprop ro.product.model`.

**Réutiliser les parseurs du serveur** (`server/src/adb.js`) : `parseVolumeGet`
et `parseMuteFromDumpsys` sont testés et corrigent des bugs réels (masque de
mute, non-débordement sur le bloc de flux suivant). Les porter à l'identique,
avec les mêmes tests.

---

## 3. Couche Remote v2 (`Direct/RemoteV2/`)

Cible : **6467** (appairage) puis **6466** (télécommande), en TLS avec
certificat client. Sert aux touches, à l'alimentation, à l'app au premier plan
et aux événements de volume.

**Référence à lire absolument** — implémentation de référence en JavaScript,
avec les définitions protobuf exactes :

```
/Users/mathieugiosi/mancave/salon-tv/node_modules/androidtv-remote/src/
  pairing/pairingmessage.proto      pairing/PairingManager.js
  remote/remotemessage.proto        remote/RemoteManager.js
  certificate/CertificateGenerator.js
```

Le port doit être **fidèle** : ces flux ont été mis au point contre du vrai
matériel, ce n'est pas le moment d'improviser.

### Certificat client

Générer un certificat auto-signé sur l'appareil : DER de `TBSCertificate` +
signature RSA, puis import dans le trousseau pour obtenir une `SecIdentity`
utilisable par `NWProtocolTLS` (`sec_protocol_options_set_local_identity`).
Le certificat est **persistant** : c'est lui qui prouve l'appairage. Le perdre
oblige à ré-appairer chaque TV.

### Appairage

Échange protobuf : `PairingRequest` → `PairingOption` (encodage hexadécimal,
6 symboles) → `PairingConfiguration` → la TV affiche le code → l'utilisateur
saisit 6 caractères hexadécimaux → `PairingSecret`.

Le secret est un **SHA-256** sur la concaténation : modulo et exposant du
certificat client, modulo et exposant du certificat serveur, puis les octets du
code **privé de ses deux premiers caractères** (ils servent de contrôle).
Vérifier l'ordre exact dans `PairingManager.js` — une inversion donne un échec
silencieux impossible à diagnostiquer.

### Télécommande

Messages `RemoteMessage` : configuration, `remote_key_inject` (code + direction),
volume, `remote_ime_key_inject` (app courante), ping/pong à honorer sous peine
de déconnexion. Les événements de volume portent niveau, maximum et état de
mute : c'est la source `events` du mute.

---

## 4. Les trois invariants, portés tels quels

Repris de [`server/CLAUDE.md`](../server/CLAUDE.md). **Ne pas les réinventer.**

**1. Le mute est en boucle fermée.** Jamais de bascule aveugle. Lire l'état réel
→ écrire une valeur **absolue** → **vérifier par relecture**. Ordre de
préférence inchangé : `volume` (adb) → `device` (dumpsys) → `events` (protocole)
→ `intent`. Mute = mémoriser le niveau puis écrire 0 ; unmute = restaurer.

**2. Un accès sérialisé par appareil.** Le serveur utilisait un verrou global
parce que le démon `adb` de la machine hôte était partagé. Ici **nous possédons
la socket**, donc le verrou devient **par appareil** — deux TV peuvent être
pilotées en parallèle, ce que le mode serveur ne savait pas faire. En revanche
une décision composée (lire → décider → écrire) reste **entièrement** dans le
verrou de son appareil, sinon on réintroduit un TOCTOU.

**3. Récupération.** Plus de danse `disconnect`/`connect` : on ferme la socket
et on rouvre. Plus simple et plus fiable que via le démon adb — c'est un gain
réel du mode direct. Conserver en revanche la logique de **générations** pour
invalider les continuations d'une connexion périmée.

---

## 5. Ce qui migre du serveur vers l'app

| Côté serveur | Équivalent direct |
|---|---|
| `devices.json` | `DirectDeviceStore` — fichier JSON dans le conteneur de l'app, **écriture atomique** (le bug corrigé côté serveur ne doit pas renaître) |
| `scenes.json` | idem |
| certificat de pairing | trousseau |
| niveaux de volume mémorisés | fichier local |
| moteur de scènes (`scenes.js`) | `DirectSceneEngine` — **best-effort identique** : un appareil en échec n'empêche jamais les autres, on renvoie la liste des erreurs par appareil |
| `discovery.js` | `DirectDiscovery` — scan du /24 sur 6466 et 5555 depuis le téléphone, puis `getprop ro.product.model` via ADB pour distinguer Fire TV (référence `AFT…`) d'Android TV |
| sondage 2,5 s | même cadence, **suspendu en arrière-plan** |

La découverte des TV se fait donc **depuis le téléphone** dans ce mode — et
c'est cohérent : en mode direct, c'est le téléphone qui devra leur parler.

---

## 6. Garde-fous d'implémentation

- **Aucune dépendance tierce**, y compris pour protobuf : les messages sont peu
  nombreux, un encodeur varint / longueur-préfixée fait l'affaire.
- Réseau via **Network.framework** (`NWConnection`), pas `URLSession` : il faut
  du TCP brut et du TLS avec identité cliente.
- Arrière-plan iOS : les sockets sont coupées. Toute action déclenchée depuis un
  widget, Siri ou un raccourci doit **reconnecter à la volée** — donc viser une
  reconnexion rapide et ne jamais supposer une session vivante.
- Les messages d'erreur restent **en français et destinés à l'utilisateur
  final** : « Autorise le débogage ADB sur la TV » et non « AUTH rejected ».
- Tout ce qui est protocolaire (trames, signature, format de clé, secret
  d'appairage) doit être **testé unitairement** contre des vecteurs figés :
  c'est du binaire, une inversion d'octets ne se voit pas à l'œil.
