import SwiftUI

// Identité « rack hi-fi phosphore ». Les valeurs sont copiées telles quelles du
// bloc `:root` de `server/public/index.html` : les deux clients doivent être
// reconnus comme un même produit, donc toute retouche ici se répercute là-bas
// (et inversement). L'interface est sombre par construction — il n'y a pas de
// variante claire à maintenir, un rack de salon se regarde dans le noir.

enum Palette {

    // MARK: - Surfaces

    static let bg = Color(rack: 0x0A0B0D)
    static let panel = Color(rack: 0x16181C)
    static let panel2 = Color(rack: 0x1C1F24)
    static let raise = Color(rack: 0x23272E)
    static let line = Color(rack: 0x2A2E35)
    static let lineSoft = Color(rack: 0x202329)

    // MARK: - Texte

    static let text = Color(rack: 0xD9DEE5)
    /// Volontairement plus clair que le gris « secondaire » habituel : posé sur
    /// une surface translucide, le fond remonte et mange le contraste.
    static let dim = Color(rack: 0x8B939E)
    static let faint = Color(rack: 0x565C65)

    // MARK: - Accents

    static let green = Color(rack: 0x38D66B)
    static let amber = Color(rack: 0xF0A83A)
    static let red = Color(rack: 0xE5484D)
    static let phosphor = Color(rack: 0x86E6AD)
    static let custom = Color(rack: 0x608CFF)

    /// Rouge adouci : lisible en texte, là où `red` pur vibre et fatigue.
    static let redSoft = Color(rack: 0xF3B0B2)
    /// Blanc verdi de la tuile solo active — le « signal en cours ».
    static let liveText = Color(rack: 0xEAFFF1)

    // MARK: - Matière

    /// Arête haute spéculaire. C'est ce reflet d'un point qui fait lire « verre »
    /// aux panneaux, sans payer la couche de flou que coûterait un vrai
    /// `.glassEffect` (budget de flou : voir ARCHITECTURE.md).
    static let spec = Color.white.opacity(0.12)
    /// Liseré des surfaces translucides : du blanc à faible alpha, jamais une
    /// couleur opaque, sinon le panneau se détache du fond au lieu d'y flotter.
    static let glassLine = Color.white.opacity(0.09)

    // MARK: - Signature (LED d'état + VU-mètre)

    /// LED éteinte : elle doit rester visible comme une pastille de plastique
    /// mate, pas disparaître — un appareil hors ligne existe toujours.
    static let ledOff = Color(rack: 0x33373D)
    static let segmentOff = Color(rack: 0x24282E)
    /// Segment allumé mais coupé : braise éteinte. Le niveau reste lisible sans
    /// qu'un vert vif fasse croire que le son sort.
    static let segmentMuted = Color(rack: 0x4A2A2C)

    // MARK: - Teintes par famille de scène

    /// La teinte porte le sens, le verre porte la matière. `pause` et les types
    /// inconnus n'ont pas de teinte propre : ils restent neutres plutôt que
    /// d'emprunter la couleur d'une autre famille.
    static func tint(forSceneKind kind: String) -> Color {
        switch kind {
        case "solo": Palette.green
        case "switch": Palette.phosphor
        case "silence": Palette.amber
        case "off": Palette.red
        case "custom": Palette.custom
        default: Palette.text
        }
    }

    /// États adb du serveur (`device|unauthorized|offline|absent|inconnu`).
    /// `unauthorized` est ambre et non rouge : ce n'est pas une panne, c'est une
    /// autorisation à donner sur la TV — l'utilisateur peut agir.
    static func adbColor(_ state: String) -> Color {
        switch state {
        case "device": Palette.green
        case "unauthorized": Palette.amber
        case "offline", "absent": Palette.red
        default: Palette.dim
        }
    }
}

// MARK: - Typographie

/// Polices **système** uniquement : SF condensé pour les libellés (l'esprit des
/// sérigraphies de façade d'ampli), SF Mono pour les relevés chiffrés. Aucune
/// police embarquée — et `Font.system(size:)` continue de suivre Dynamic Type,
/// ce qu'une police custom en taille fixe casserait.
enum Typo {

    static func label(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        Font.system(size: size, weight: weight).width(.condensed)
    }

    static func mono(_ size: CGFloat) -> Font {
        Font.system(size: size, weight: .regular, design: .monospaced)
    }

    /// Interlettrage exprimé comme en CSS (em) : les libellés de façade sont
    /// espacés, c'est ce qui les distingue du texte courant.
    static func tracking(_ size: CGFloat, em: CGFloat) -> CGFloat {
        size * em
    }
}

// MARK: - Noms d'applications

extension String {

    /// Package Android au premier plan → nom lisible. Le relevé peut arriver
    /// sous la forme `com.netflix.ninja/.MainActivity` selon le pilote : on
    /// coupe l'activité avant de chercher. Repli : le dernier segment capitalisé,
    /// ce qui donne un résultat honnête pour les applications non listées.
    var frenchAppName: String {
        let package = split(separator: "/").first.map(String.init) ?? self
        if let known = Self.knownAppNames[package] { return known }
        guard let tail = package.split(separator: ".").last, !tail.isEmpty else { return package }
        return tail.prefix(1).uppercased() + tail.dropFirst()
    }

    /// Les doublons ne sont pas des oublis : le même service porte un package
    /// différent selon qu'on est sur Android TV, sur Fire OS ou sur un portage
    /// mobile installé sur un boîtier.
    private static let knownAppNames: [String: String] = [
        // Accueils / lanceurs
        "com.google.android.tvlauncher": "Accueil",
        "com.google.android.apps.tv.launcherx": "Accueil",
        "com.amazon.tv.launcher": "Accueil",
        "com.google.android.backdrop": "Ambiance",
        "com.android.vending": "Play Store",
        // Vidéo
        "com.google.android.youtube.tv": "YouTube",
        "com.google.android.youtube.tvunplugged": "YouTube TV",
        "com.google.android.apps.youtube.music": "YouTube Music",
        "com.netflix.ninja": "Netflix",
        "com.netflix.mediaclient": "Netflix",
        "com.amazon.avod": "Prime Video",
        "com.amazon.amazonvideo.livingroom": "Prime Video",
        "com.disney.disneyplus": "Disney+",
        "com.wbd.stream": "Max",
        "com.apple.atve.androidtv.appletv": "Apple TV",
        "com.apple.atve.amazon.appletv": "Apple TV",
        "com.google.android.videos": "Google TV",
        "tv.twitch.android.app": "Twitch",
        // Médiathèques locales
        "com.plexapp.android": "Plex",
        "org.jellyfin.androidtv": "Jellyfin",
        "org.xbmc.kodi": "Kodi",
        // Audio / jeu
        "com.spotify.tv.android": "Spotify",
        "com.spotify.music": "Spotify",
        "com.valvesoftware.steamlink": "Steam Link",
    ]
}

// MARK: - Outillage couleur

private extension Color {
    /// Les couleurs sont saisies en hexadécimal parce qu'elles sont recopiées
    /// des variables CSS : les transcrire en composantes flottantes les ferait
    /// dériver dès le premier ajustement, et les deux interfaces divergeraient.
    init(rack hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
