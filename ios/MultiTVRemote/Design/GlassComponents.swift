import SwiftUI

// Matière du produit, traduite d'iOS 26.
//
// `.glassEffect` est RÉSERVÉ aux surfaces qui flottent au-dessus du contenu :
// barre de pièces, en-tête, feuilles modales et toast. Dans ce fichier, seul
// `ToastView` flotte. Les tuiles et les bandeaux, eux, se comptent par dizaines
// à l'écran (jusqu'à huit scènes par pièce, plus un bandeau par appareil) :
// autant de couches de flou se paieraient en GPU et en batterie sur téléphone
// pour un gain que personne ne voit. Ils simulent donc le verre par
// translucidité + arête spéculaire, exactement comme la PWA.

// MARK: - Matière commune

/// Fond des surfaces non floutées : teinte de base, voile dégradé, liseré dont
/// l'arête haute est éclairée. C'est cette arête, pas le flou, qui fait le verre.
private struct RackSurface<S: InsettableShape>: View {
    let shape: S
    let base: Color
    let veil: LinearGradient
    let border: Color

    var body: some View {
        shape
            .fill(base)
            .overlay { shape.fill(veil) }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Palette.spec, border], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
            }
    }
}

/// Voile vertical : plus clair en haut, comme une vitre prenant la lumière
/// ambiante de la pièce.
private func rackVeil(_ top: Double, _ bottom: Double, tint: Color = .white) -> LinearGradient {
    LinearGradient(
        colors: [tint.opacity(top), tint.opacity(bottom)],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Enfoncement à la pression. Uniquement `scaleEffect` : animer un flou ou une
/// géométrie coûterait une recomposition à chaque image, et l'appui doit
/// répondre instantanément même quand le réseau, lui, met une seconde.
private struct RackPress: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, scale: scale)
    }

    // Vue imbriquée plutôt qu'un `@Environment` dans le style : les valeurs
    // d'environnement ne sont pas rafraîchies dans `makeBody` d'un ButtonStyle.
    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        let scale: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - GlassCard

/// Panneau de fond des bandeaux et des blocs de réglages. Translucide, jamais
/// flouté (voir l'entête du fichier).
struct GlassCard<Content: View>: View {
    private let cornerRadius: CGFloat
    private let content: Content

    init(cornerRadius: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RackSurface(
                    shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                    base: Palette.panel.opacity(0.72),
                    veil: rackVeil(0.045, 0.01),
                    border: Palette.glassLine
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.40), radius: 12, y: 8)
    }
}

// MARK: - SceneTile

/// Tuile de scène. La teinte vient de la famille (`kind`) et l'état « en cours »
/// est porté par la même teinte, en plus dense : une tuile allumée doit se
/// repérer d'un coup d'œil depuis le canapé, sans lire son libellé.
struct SceneTile: View {
    let scene: SceneItem
    let isLive: Bool
    let action: () -> Void

    init(scene: SceneItem, isLive: Bool, action: @escaping () -> Void) {
        self.scene = scene
        self.isLive = isLive
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 3) {
                Text(scene.label)
                    .font(Typo.label(15, weight: .semibold))
                    .tracking(Typo.tracking(15, em: 0.06))
                    .textCase(.uppercase)
                    .foregroundStyle(labelColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)

                if let sub = scene.sub, !sub.isEmpty {
                    Text(sub)
                        .font(Typo.mono(9))
                        .tracking(Typo.tracking(9, em: 0.08))
                        .foregroundStyle(isLive ? accent.opacity(0.85) : Palette.faint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            // 60 pt : bien au-delà des 44 pt requis, la scène est l'action la
            // plus fréquente de l'app et se tape sans regarder.
            .frame(maxWidth: .infinity, minHeight: 60)
            .background {
                RackSurface(
                    shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                    base: Palette.panel2.opacity(0.75),
                    veil: veil,
                    border: border
                )
            }
            .shadow(color: isLive ? accent.opacity(0.22) : .black.opacity(0.4), radius: isLive ? 12 : 6, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(RackPress())
        .accessibilityLabel(Text(scene.label))
        .accessibilityValue(Text(scene.sub ?? ""))
        .accessibilityAddTraits(isLive ? [.isSelected] : [])
    }

    private var accent: Color { Palette.tint(forSceneKind: scene.kind) }

    /// Familles qui portent une teinte. `pause` et les types encore inconnus de
    /// cette version de l'app restent neutres : mieux vaut une tuile sobre
    /// qu'une couleur qui mentirait sur ce que fait la scène.
    private var isAccented: Bool {
        ["solo", "switch", "silence", "off", "custom"].contains(scene.kind)
    }

    private var labelColor: Color {
        if isLive { return Palette.liveText }
        switch scene.kind {
        case "switch": return Palette.phosphor
        case "off": return Palette.redSoft
        default: return Palette.text
        }
    }

    private var border: Color {
        guard isAccented else { return Palette.glassLine }
        return accent.opacity(isLive ? 0.5 : 0.3)
    }

    private var veil: LinearGradient {
        guard isAccented else { return rackVeil(0.07, 0.02) }
        return isLive ? rackVeil(0.18, 0.06, tint: accent) : rackVeil(0.09, 0.02, tint: accent)
    }
}

// MARK: - ChipButton

/// Bouton en pastille : actions secondaires d'un bandeau (« Connecter »,
/// « Guide d'installation ») et validations des feuilles.
struct ChipButton: View {
    let title: String
    var tint: Color?
    var isProminent: Bool
    let action: () -> Void

    init(
        title: String,
        tint: Color? = nil,
        isProminent: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.tint = tint
        self.isProminent = isProminent
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(Typo.label(13, weight: .semibold))
                .tracking(Typo.tracking(13, em: 0.1))
                .textCase(.uppercase)
                .foregroundStyle(foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                // La hauteur minimale est sur le libellé, pas sur le bouton :
                // c'est elle qui définit la zone tactile réelle (≥ 44 pt).
                .frame(minHeight: 44)
                .background {
                    RackSurface(
                        shape: Capsule(style: .continuous),
                        base: isProminent ? Palette.panel2.opacity(0.7) : Palette.raise.opacity(0.75),
                        veil: veil,
                        border: border
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(RackPress())
    }

    /// Faute de teinte, une action mise en avant emprunte le vert « exécuter »
    /// de l'interface web.
    private var accent: Color { tint ?? Palette.green }

    private var foreground: Color {
        isProminent ? accent : (tint ?? Palette.text)
    }

    private var border: Color {
        if isProminent { return accent.opacity(0.5) }
        return tint.map { $0.opacity(0.3) } ?? Palette.glassLine
    }

    private var veil: LinearGradient {
        isProminent ? rackVeil(0.20, 0.08, tint: accent) : rackVeil(0.07, 0.02)
    }
}

// MARK: - StatusLED

/// Témoin d'état d'un appareil, façade d'ampli. Ordre de lecture volontaire :
/// hors ligne (éteinte) → muet (rouge) → éveillé (vert) → en veille (ambre).
/// Le muet passe AVANT l'éveil parce que c'est l'information qu'on cherche en
/// entrant dans la pièce : qui parle, qui se tait.
struct StatusLED: View {
    let device: DeviceState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    init(device: DeviceState) {
        self.device = device
    }

    var body: some View {
        Circle()
            .fill(color)
            .overlay {
                // Bille de plastique : point brillant en haut à gauche, cerne
                // sombre au bord. Sans eux la LED est un simple rond plat.
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.55), .clear],
                            center: UnitPoint(x: 0.32, y: 0.28),
                            startRadius: 0,
                            endRadius: 7
                        )
                    )
            }
            .overlay {
                Circle().strokeBorder(Color.black.opacity(0.55), lineWidth: 1)
            }
            .frame(width: 12, height: 12)
            .shadow(color: isLit ? color.opacity(0.65) : .clear, radius: 5)
            .opacity(pulsing ? 0.45 : 1)
            .animation(
                pulsing ? .easeInOut(duration: 0.85).repeatForever(autoreverses: true) : .default,
                value: pulsing
            )
            .onChange(of: device.pairing, initial: true) { _, isPairing in
                // La pulsation dit « en attente de code » sans occuper de place.
                pulsing = isPairing && !reduceMotion
            }
            .accessibilityElement()
            .accessibilityLabel(Text("État"))
            .accessibilityValue(Text(stateText))
    }

    private var isLit: Bool { device.online }

    private var color: Color {
        guard device.online else { return Palette.ledOff }
        if device.muted { return Palette.red }
        return device.awake ? Palette.green : Palette.amber
    }

    private var stateText: String {
        if !device.online { return "hors ligne" }
        if device.pairing { return "appairage en cours" }
        if device.muted { return device.awake ? "muet" : "en veille, muet" }
        return device.awake ? "en ligne" : "en veille"
    }
}

// MARK: - VUMeter

/// VU-mètre 20 segments — la signature du produit, reprise à l'identique de la
/// PWA. Il lit un état vérifié côté serveur (mute en boucle fermée), jamais une
/// bascule devinée : c'est pour ça qu'on peut lui faire confiance quand il
/// affiche MUET.
struct VUMeter: View {
    let volume: Int?
    let muted: Bool

    init(volume: Int?, muted: Bool) {
        self.volume = volume
        self.muted = muted
    }

    private static let segmentCount = 20
    /// Au-delà de 80 %, les segments passent en ambre : la zone où le voisinage
    /// commence à compter.
    private static let hotSegment = 16

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(0..<Self.segmentCount, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(segmentColor(at: index))
                }
            }
            .frame(height: 14)
            // Une seule ombre pour toute la barre : vingt lueurs individuelles
            // donneraient le même rendu pour vingt fois le coût.
            .shadow(color: glow, radius: 5)
            .animation(.easeOut(duration: 0.16), value: lit)
            .animation(.easeOut(duration: 0.16), value: muted)

            Text(readout)
                .font(Typo.mono(13))
                .monospacedDigit()
                .foregroundStyle(muted ? Palette.red : Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(muted ? "muet" : volume.map { "\($0) %" } ?? "inconnu"))
    }

    /// Un segment vaut 5 % : 20 segments pour la plage 0-100 du serveur.
    private var lit: Int {
        guard let volume else { return 0 }
        return min(Self.segmentCount, max(0, Int((Double(volume) / 5).rounded())))
    }

    private func segmentColor(at index: Int) -> Color {
        guard index < lit else { return Palette.segmentOff }
        if muted { return Palette.segmentMuted }
        return index >= Self.hotSegment ? Palette.amber : Palette.green
    }

    private var glow: Color {
        guard !muted, lit > 0 else { return .clear }
        return (lit > Self.hotSegment ? Palette.amber : Palette.green).opacity(0.35)
    }

    private var readout: String {
        if muted { return "MUET" }
        guard let volume else { return "—" }
        // Espace fine insécable avant le %, comme le veut la typographie
        // française — et elle empêche le signe de passer seul à la ligne.
        return "\(volume)\u{202F}%"
    }
}

// MARK: - SectionLabel

/// Intitulé de section, sérigraphié : petit, très espacé, discret. Il structure
/// sans jamais concurrencer les commandes.
struct SectionLabel: View {
    let text: String

    init(text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Typo.label(11, weight: .semibold))
            .tracking(Typo.tracking(11, em: 0.24))
            // `textCase` plutôt qu'une chaîne majuscule : VoiceOver lit alors le
            // libellé d'origine, sans épeler les capitales.
            .textCase(.uppercase)
            .foregroundStyle(Palette.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - ToastView

/// Toast : la seule surface de ce fichier qui flotte au-dessus du contenu, donc
/// la seule à mériter un vrai verre. Le texte vient du serveur et est déjà
/// rédigé en français pour l'utilisateur final : il est affiché tel quel.
struct ToastView: View {
    let message: ToastMessage

    init(message: ToastMessage) {
        self.message = message
    }

    var body: some View {
        // Conteneur même pour une surface unique : c'est lui qui fait fondre le
        // verre proprement quand le toast apparaît, disparaît ou se remplace.
        GlassEffectContainer {
            Text(message.text)
                .font(Typo.mono(12))
                .foregroundStyle(message.ok ? Palette.phosphor : Palette.redSoft)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .glassEffect(.regular.tint(accent.opacity(0.16)), in: .capsule)
                .overlay {
                    Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 1)
                }
        }
        .shadow(color: .black.opacity(0.5), radius: 14, y: 10)
        // Le toast ne doit jamais voler un appui destiné au dock de pièces qu'il
        // recouvre : il informe, il n'est pas une cible.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private var accent: Color { message.ok ? Palette.green : Palette.red }
}
