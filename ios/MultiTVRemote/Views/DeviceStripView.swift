import SwiftUI

// Bandeau de contrôle d'un appareil — le cœur de l'app, une « tranche de rack »
// par TV.
//
// Tout ce qui s'affiche ici est commandé par les CAPACITÉS déclarées par le
// pilote (`server/src/catalog.js`) : pas de VU-mètre sans volume absolu, pas de
// pavé sans `dpad`, pas de bouton « Connecter » sans canal adb. Un bouton qui ne
// peut pas marcher est pire qu'un bouton absent — il fait douter de tout le
// reste au moment précis où l'utilisateur essaie de couper le son.
//
// Le bandeau n'invente jamais d'état : il affiche ce que le dernier /api/state a
// dit. En particulier le mute, que le serveur lit → écrit en absolu → vérifie
// (server/CLAUDE.md). Une bascule optimiste ici ferait réapparaître les solos
// inversés que toute cette machinerie existe pour éviter.

struct DeviceStripView: View {

    let device: DeviceState

    init(device: DeviceState) {
        self.device = device
    }

    private let store = AppStore.shared

    /// Le pavé est replié par défaut : neuf touches occupent presque un écran,
    /// alors qu'on navigue dans les menus bien moins souvent qu'on ne coupe le
    /// son. L'état survit aux sondages tant que l'identité de la vue tient.
    @State private var padOpen = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let inset: CGFloat = 14

    var body: some View {
        GlassCard(cornerRadius: 20) {
            VStack(spacing: 0) {
                header
                if hasReadout { readout }
                if !transportKeys.isEmpty { transportRow }
                if hasNetworkRow { networkRow }
                if needsResync { resyncRow }
                if device.can(.dpad) { padSection }
            }
        }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack(spacing: 10) {
            StatusLED(device: device)

            Text(device.name)
                .font(Typo.label(20, weight: .bold))
                .tracking(Typo.tracking(20, em: 0.1))
                .textCase(.uppercase)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Text(stateText)
                .font(Typo.mono(10))
                .tracking(Typo.tracking(10, em: 0.08))
                .textCase(.uppercase)
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 13)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { hairline }
        .accessibilityElement(children: .combine)
    }

    /// Mêmes mots que l'interface web, dans le même ordre de priorité : hors
    /// ligne d'abord (rien d'autre n'est vrai), puis l'appairage en cours, puis
    /// le muet — c'est l'information qu'on cherche en entrant dans la pièce.
    private var stateText: String {
        if !device.online { return "hors ligne" }
        if device.pairing { return "pairing…" }
        if device.muted { return device.awake ? "muet" : "veille · muet" }
        return device.awake ? "en ligne" : "veille"
    }

    // MARK: - Relevé

    private var hasReadout: Bool { device.can(.appInfo) || device.can(.volume) }

    private var readout: some View {
        VStack(alignment: .leading, spacing: 8) {
            if device.can(.appInfo) {
                Text(appText)
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.phosphor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Hauteur réservée : le relevé apparaît et disparaît au gré
                    // des sondages, le bandeau ne doit pas sauter pour autant.
                    .frame(minHeight: 16, alignment: .leading)
                    .accessibilityLabel(Text("Application"))
                    .accessibilityValue(Text(appText))
            }
            if device.can(.volume) {
                VUMeter(volume: device.volume, muted: device.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.inset)
        .padding(.top, 11)
        .padding(.bottom, 4)
    }

    /// Hors ligne, on n'écrit rien : un tiret laisserait croire qu'on interroge
    /// encore une TV qui ne répond plus.
    private var appText: String {
        if let package = device.app, !package.isEmpty { return package.frenchAppName }
        return device.online ? "—" : ""
    }

    // MARK: - Transport

    /// Vol − / Vol + suivent `volume` mais restent là dès que l'appareil sait se
    /// taire : sur un pilote sans volume absolu, ce sont des touches relatives
    /// qui marchent quand même.
    private var transportKeys: [RemoteKey] {
        var keys: [RemoteKey] = []
        if device.can(.mute) { keys.append(.mute) }
        if device.can(.volume) || device.can(.mute) { keys += [.volDown, .volUp] }
        if device.can(.transport) { keys.append(.playPause) }
        if device.can(.power) { keys.append(.power) }
        return keys
    }

    private var transportRow: some View {
        HStack(spacing: 7) {
            ForEach(transportKeys, id: \.self) { key in
                DeviceKeyButton(
                    key: key,
                    tint: key == .power ? Palette.redSoft : nil,
                    isArmed: key == .mute && device.muted
                ) {
                    Task { await send(key) }
                }
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    /// Le bouton Muet n'est pas une bascule : il envoie la touche et laisse le
    /// serveur lire l'état réel, écrire une valeur absolue puis vérifier par
    /// relecture. C'est la seule place où cette décision peut être atomique
    /// vis-à-vis du verrou adb.
    private func send(_ key: RemoteKey) async {
        if key == .mute {
            await store.toggleMute(device)
        } else {
            await store.press(device, key)
        }
    }

    // MARK: - Réseau

    /// Le bouton de code reste disponible tant que l'appareil réclame un
    /// appairage : c'est lui qui rouvre la saisie une fois qu'on l'a repoussée.
    private var showsPINButton: Bool { device.can(.pairing) && device.pairing }

    private var hasNetworkRow: Bool { device.can(.adb) || showsPINButton }

    private var networkRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if device.can(.adb) {
                HStack(spacing: 10) {
                    ChipButton(title: "Connecter") {
                        Task { await store.connectADB(device) }
                    }
                    Text(adbLabel)
                        .font(Typo.mono(10))
                        .tracking(Typo.tracking(10, em: 0.06))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.adbColor(device.adb))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel(Text("État adb"))
                        .accessibilityValue(Text(adbLabel))
                    Spacer(minLength: 0)
                }
            }
            if showsPINButton {
                // Sur sa propre ligne : à deux pastilles côte à côte, la plus
                // longue déborde dès qu'on grossit le texte.
                HStack(spacing: 10) {
                    ChipButton(title: "Saisir le code", tint: Palette.amber, isProminent: true) {
                        store.requestPairing(device.id)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.bottom, 12)
    }

    /// Libellés repris de l'interface web : des consignes d'action, pas des
    /// codes d'état — l'utilisateur est devant sa TV, pas devant un journal.
    private var adbLabel: String {
        switch device.adb {
        case "device": "adb connecté"
        case "unauthorized": "à autoriser sur la TV"
        case "offline": "adb hors ligne"
        case "absent": "adb absent"
        default: "—"
        }
    }

    // MARK: - Resynchronisation du suivi

    /// Uniquement quand l'état du mute n'est PAS lu sur l'appareil. Avec
    /// `volume` (adb) ou `device` (dumpsys), le serveur relit la TV : le bouton
    /// n'aurait rien à corriger et laisserait croire que l'affichage ment.
    /// Avec `events`, `intent` ou `assumed`, le suivi peut avoir dérivé.
    private var needsResync: Bool {
        device.can(.mute) && device.muteSource != "volume" && device.muteSource != "device"
    }

    private var resyncRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Son suivi")
                    .font(Typo.mono(10))
                    .tracking(Typo.tracking(10, em: 0.1))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.dim)

                ChipButton(
                    title: device.muted ? "Muet" : "Actif",
                    tint: device.muted ? Palette.red : nil
                ) {
                    Task { await store.resyncMute(device) }
                }
                Spacer(minLength: 0)
            }
            Text("appuie si le solo est à l’envers")
                .font(Typo.mono(9))
                .foregroundStyle(Palette.faint)
                .lineLimit(2)
        }
        .padding(.horizontal, Self.inset)
        .padding(.bottom, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Son suivi"))
    }

    // MARK: - Pavé directionnel

    private var padSection: some View {
        VStack(spacing: 0) {
            Button {
                if reduceMotion {
                    padOpen.toggle()
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { padOpen.toggle() }
                }
                // Pas d'appel réseau ici : c'est la seule action du bandeau qui
                // doit fabriquer son propre retour, et une sélection suffit.
                Haptics.selection()
            } label: {
                HStack(spacing: 8) {
                    Text("Pavé directionnel")
                        .font(Typo.label(12, weight: .semibold))
                        .tracking(Typo.tracking(12, em: 0.18))
                        .textCase(.uppercase)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(padOpen ? 180 : 0))
                }
                .foregroundStyle(Palette.dim)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) { hairline }
            .accessibilityLabel(Text("Pavé directionnel"))
            .accessibilityHint(Text(padOpen ? "Replier" : "Déplier"))
            .accessibilityAddTraits(padOpen ? [.isSelected] : [])

            if padOpen {
                DPadView(device: device)
                    .padding(.horizontal, Self.inset)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Matière

    /// Séparateur d'un pixel : c'est lui qui découpe le bandeau en tranches de
    /// façade. Un `Divider` prendrait la couleur du système et casserait la
    /// palette du rack.
    private var hairline: some View {
        Rectangle()
            .fill(Palette.lineSoft)
            .frame(height: 1)
    }
}
