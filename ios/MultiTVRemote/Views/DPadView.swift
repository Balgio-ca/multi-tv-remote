import SwiftUI

// Pavé directionnel d'un appareil, et la touche physique dont il est fait.
//
// Deux règles héritées du serveur gouvernent ce fichier :
//
// 1. Aucune répétition automatique à l'appui long. Tout finit dans un verrou adb
//    unique dont la file n'est pas bornée (server/CLAUDE.md) : une touche
//    maintenue empilerait des dizaines de commandes qui continueraient de se
//    dérouler bien après que le doigt a quitté l'écran, et la connexion adb TCP
//    des TV décroche dès qu'on la frappe en rafale. Un appui = une commande.
//
// 2. Aucun retour haptique déclenché ici. `AppStore.press` vibre déjà pour
//    chaque touche envoyée ; en ajouter un sur le bouton donnerait deux coups
//    pour un seul appui, ce qui se sent immédiatement sur un pavé qu'on
//    enchaîne.

// MARK: - Touche

/// Touche du produit : icône au-dessus d'un libellé sérigraphié, façade d'ampli.
/// Partagée par la rangée de transport du bandeau et par le pavé directionnel —
/// une seule et même touche, deux tailles.
struct DeviceKeyButton: View {

    let key: RemoteKey
    /// `nil` = libellé standard de la touche, chaîne vide = icône seule.
    let caption: String?
    let tint: Color?
    /// Touche « armée » (le mute est actif). L'état vient de la relecture faite
    /// par le serveur, jamais d'une bascule devinée côté app.
    let isArmed: Bool
    let minHeight: CGFloat
    let action: () -> Void

    init(
        key: RemoteKey,
        caption: String? = nil,
        tint: Color? = nil,
        isArmed: Bool = false,
        minHeight: CGFloat = 56,
        action: @escaping () -> Void
    ) {
        self.key = key
        self.caption = caption
        self.tint = tint
        self.isArmed = isArmed
        self.minHeight = minHeight
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(foreground)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .background { face }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(KeyPressStyle())
        .accessibilityLabel(Text(caption?.isEmpty == false ? caption! : key.spokenLabel))
        .accessibilityAddTraits(isArmed ? [.isSelected] : [])
    }

    @ViewBuilder
    private var content: some View {
        if let symbol = key.symbolName {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    // Hauteur fixée : sans elle, les glyphes de gabarits
                    // différents (haut-parleur, triangle, maison) décalent les
                    // libellés d'une touche à l'autre dans la même rangée.
                    .frame(height: 22)

                if let text = label, !text.isEmpty {
                    Text(text)
                        .font(Typo.label(10, weight: .semibold))
                        .tracking(Typo.tracking(10, em: 0.08))
                        .textCase(.uppercase)
                        .foregroundStyle(captionColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        } else {
            // Touches sans icône (OK) : le libellé devient la touche.
            Text(label ?? key.frenchLabel)
                .font(Typo.label(17, weight: .bold))
                .tracking(Typo.tracking(17, em: 0.1))
                .textCase(.uppercase)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var label: String? { caption ?? key.frenchLabel }

    private var foreground: Color {
        if let tint { return tint }
        return isArmed ? Palette.red : Palette.text
    }

    /// Le libellé reste discret tant que la touche est au repos ; il ne prend la
    /// teinte que lorsqu'elle dit quelque chose (muet actif, alimentation).
    private var captionColor: Color {
        guard let accent = tint ?? (isArmed ? Palette.red : nil) else { return Palette.dim }
        return accent.opacity(0.85)
    }

    /// Face de la touche : teinte de base, voile dégradé, liseré dont l'arête
    /// haute est éclairée. C'est ce reflet, pas un flou, qui fait le verre — le
    /// budget de `.glassEffect` est réservé aux surfaces flottantes.
    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let border = (tint ?? (isArmed ? Palette.red : nil))?.opacity(0.4) ?? Palette.glassLine
        return shape
            .fill(Palette.raise.opacity(0.8))
            .overlay {
                shape.fill(
                    LinearGradient(
                        colors: [.white.opacity(0.08), .white.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Palette.spec, border], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
}

/// Enfoncement à la pression. Uniquement `scaleEffect` : animer une géométrie ou
/// un flou coûterait une recomposition par image, alors que l'appui doit
/// répondre tout de suite — même quand le réseau, lui, met une seconde.
private struct KeyPressStyle: ButtonStyle {

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration)
    }

    // Vue imbriquée plutôt qu'un `@Environment` dans le style : les valeurs
    // d'environnement ne sont pas rafraîchies dans `makeBody`.
    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - Vocabulaire des touches

extension RemoteKey {

    /// Symbole SF de la touche. `nil` = touche écrite en toutes lettres (OK) :
    /// aucun pictogramme ne dit « valider » aussi clairement que le mot.
    var symbolName: String? {
        switch self {
        case .mute: "speaker.slash.fill"
        case .volDown: "speaker.minus.fill"
        case .volUp: "speaker.plus.fill"
        case .playPause: "playpause.fill"
        case .power: "power"
        case .up: "arrowtriangle.up.fill"
        case .down: "arrowtriangle.down.fill"
        case .left: "arrowtriangle.left.fill"
        case .right: "arrowtriangle.right.fill"
        case .ok: nil
        case .back: "arrow.uturn.backward"
        case .home: "house.fill"
        case .menu: "line.3.horizontal"
        }
    }

    /// Nom lu par VoiceOver. Les libellés de façade sont abrégés pour tenir sur
    /// une touche (« Lect. », « Alim. »), pas pour être prononcés.
    var spokenLabel: String {
        switch self {
        case .mute: "Muet"
        case .volDown: "Volume moins"
        case .volUp: "Volume plus"
        case .playPause: "Lecture ou pause"
        case .power: "Alimentation"
        default: frenchLabel
        }
    }
}

// MARK: - Pavé

/// Croix directionnelle + OK, puis Retour / Accueil / Menu. Les touches sont
/// volontairement larges (62 pt, bien au-delà des 44 pt requis) : on navigue
/// dans les menus d'une TV sans regarder son téléphone.
struct DPadView: View {

    let device: DeviceState

    init(device: DeviceState) {
        self.device = device
    }

    private let store = AppStore.shared

    /// Largeur de croix. Au-delà, les touches s'éloignent du pouce au lieu de
    /// tomber dessous — un pavé étalé sur toute la largeur se manie à deux mains.
    private static let maxWidth: CGFloat = 300
    private static let gap: CGFloat = 7

    var body: some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                blank
                key(.up)
                blank
            }
            HStack(spacing: Self.gap) {
                key(.left)
                key(.ok, tint: Palette.phosphor)
                key(.right)
            }
            HStack(spacing: Self.gap) {
                blank
                key(.down)
                blank
            }
            HStack(spacing: Self.gap) {
                // Rangée secondaire : plus basse que la croix, elle sert à
                // sortir d'un menu, pas à le parcourir.
                key(.back, minHeight: 56)
                key(.home, minHeight: 56)
                key(.menu, minHeight: 56)
            }
            .padding(.top, 2)
        }
        // Deux cadres : le premier borne la croix, le second la recentre dans
        // le bandeau quel que soit l'appareil.
        .frame(maxWidth: Self.maxWidth)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Pavé directionnel"))
    }

    private func key(_ key: RemoteKey, tint: Color? = nil, minHeight: CGFloat = 62) -> some View {
        DeviceKeyButton(
            key: key,
            // Croix : le pictogramme suffit et laisse la touche respirer.
            caption: Self.silentCaptionKeys.contains(key) ? "" : nil,
            tint: tint,
            minHeight: minHeight
        ) {
            Task { await store.press(device, key) }
        }
    }

    private static let silentCaptionKeys: Set<RemoteKey> = [.up, .down, .left, .right]

    /// Coin vide de la croix. Hauteur nulle : sans elle, une couleur souple
    /// accepterait toute la hauteur proposée et étirerait la rangée.
    private var blank: some View {
        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
    }
}
