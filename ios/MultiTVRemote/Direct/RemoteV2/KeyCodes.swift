//  KeyCodes.swift — les codes de touches Android réellement utilisés.
//
//  L'énumération `RemoteKeyCode` du .proto compte plus de 300 valeurs ; les
//  recopier toutes serait du bruit. On ne garde que celles que le produit
//  envoie, avec les mêmes numéros que `server/src/keys.js` — table déjà
//  éprouvée sur la Shield et la Fire TV de l'auteur.
//
//  Ces codes servent aux DEUX canaux du mode direct :
//    • Remote v2 : champ `key_code` de `RemoteKeyInject` (valeur numérique) ;
//    • ADB       : `input keyevent <code>` (même valeur numérique).
//  C'est la raison d'être de cette table commune.
//
//  Avertissement, repris de DIRECT-MODE.md § invariants : `volumeMute` est une
//  BASCULE côté TV. Elle n'a sa place que dans la télécommande manuelle, où
//  l'utilisateur voit le résultat. Le mute des scènes et du solo passe par la
//  boucle fermée (lire → écrire une valeur absolue → relire), jamais par cette
//  touche.
//
//  Ce fichier ne connaît ni le réseau ni l'interface : il se compile seul.

import Foundation

nonisolated enum AndroidKeyCode: Int32, Sendable, CaseIterable {
    case home = 3
    case back = 4
    case dpadUp = 19
    case dpadDown = 20
    case dpadLeft = 21
    case dpadRight = 22
    case dpadCenter = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case menu = 82
    case mediaPlayPause = 85
    case volumeMute = 164
    /// Endormissement idempotent : contrairement à `power`, `sleep` n'allume
    /// jamais une TV déjà éteinte. C'est ce qui rend une scène « tout éteindre »
    /// rejouable sans risque.
    case sleep = 223
    /// Réveil idempotent, symétrique de `sleep`.
    case wakeup = 224

    /// Nom Android canonique. Utile aux journaux, et accepté tel quel par
    /// `input keyevent` quand on débogue à la main sur la TV.
    var androidName: String {
        switch self {
        case .home: "KEYCODE_HOME"
        case .back: "KEYCODE_BACK"
        case .dpadUp: "KEYCODE_DPAD_UP"
        case .dpadDown: "KEYCODE_DPAD_DOWN"
        case .dpadLeft: "KEYCODE_DPAD_LEFT"
        case .dpadRight: "KEYCODE_DPAD_RIGHT"
        case .dpadCenter: "KEYCODE_DPAD_CENTER"
        case .volumeUp: "KEYCODE_VOLUME_UP"
        case .volumeDown: "KEYCODE_VOLUME_DOWN"
        case .power: "KEYCODE_POWER"
        case .menu: "KEYCODE_MENU"
        case .mediaPlayPause: "KEYCODE_MEDIA_PLAY_PAUSE"
        case .volumeMute: "KEYCODE_VOLUME_MUTE"
        case .sleep: "KEYCODE_SLEEP"
        case .wakeup: "KEYCODE_WAKEUP"
        }
    }
}

// MARK: - Pont avec le vocabulaire de l'app

extension RemoteKey {
    /// Correspondance exacte de `server/src/keys.js`.
    ///
    /// Volontairement non optionnelle : le `switch` exhaustif garantit qu'une
    /// touche ajoutée à `RemoteKey` ne pourra pas être oubliée ici — l'erreur
    /// serait détectée à la compilation, pas devant la TV.
    ///
    /// `nonisolated` est indispensable : le projet isole tout sur le main actor
    /// par défaut, et cette table est lue depuis les acteurs réseau.
    nonisolated var androidKeyCode: AndroidKeyCode {
        switch self {
        case .mute: .volumeMute
        case .volDown: .volumeDown
        case .volUp: .volumeUp
        case .playPause: .mediaPlayPause
        case .power: .power
        case .up: .dpadUp
        case .down: .dpadDown
        case .left: .dpadLeft
        case .right: .dpadRight
        case .ok: .dpadCenter
        case .back: .back
        case .home: .home
        case .menu: .menu
        }
    }
}
