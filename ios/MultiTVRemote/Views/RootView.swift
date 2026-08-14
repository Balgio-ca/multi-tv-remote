//  RootView.swift — la coquille : ce qui reste à l'écran quoi qu'il arrive.
//
//  Deux partis pris de disposition, repris de l'interface web :
//
//  1. L'en-tête est une capsule de verre COLLANTE, le contenu passe dessous.
//  2. Le dock de pièces flotte EN BAS. Les onglets de pièce étaient en haut
//     dans la première version web : c'est la zone la plus dure à atteindre à
//     une main, or changer de pièce est L'ACTION fréquente de l'app. Il est
//     descendu sous le pouce, et il disparaît quand il n'y a qu'une pièce —
//     une barre à un seul onglet ne fait que voler de la place.
//
//  Ces deux surfaces et le toast sont les SEULES à porter un vrai
//  `.glassEffect` ici. Le contenu (tuiles, bandeaux) se compte par dizaines et
//  simule le verre par translucidité : chaque couche de flou se paie en GPU et
//  en batterie sur téléphone.

import SwiftUI

struct RootView: View {

    // Référence directe plutôt qu'`@Environment` : la coquille est le seul
    // écran que personne ne monte, elle ne peut pas dépendre d'une injection.
    // L'observation fonctionne de la même façon (le type est `@Observable`).
    private let store = AppStore.shared

    @State private var showsSettings = false
    @State private var showsServerSetup = false

    var body: some View {
        NavigationStack {
            ZStack {
                RootBackdrop()

                // En haut, un insert de zone sûre : le contenu défile SOUS la
                // capsule (c'est ce qui fait la profondeur) sans jamais y
                // rester coincé au repos. En bas au contraire, le dock est une
                // superposition : les écrans de contenu réservent déjà la
                // hauteur qu'il occupe (RoomView), un second insert ajouterait
                // une bande vide sous le dernier bandeau.
                content
                    .safeAreaInset(edge: .top, spacing: 0) { header }
            }
            .overlay(alignment: .bottom) { dock }
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) { toastLayer }
                    .animation(.snappy(duration: 0.22), value: store.toast)
            }
            // Modale d'appairage : elle appartient à la racine parce que la
            // demande vient du serveur, pas d'un écran. Le bandeau d'appareil ne
            // fait que lever l'oubli (`requestPairing`), c'est ici que la
            // feuille s'ouvre — et elle reste fermable, toujours.
            .sheet(item: pairingDevice) { device in
                PairingSheet(device: device)
            }
            .toolbar { toolbar }
            // La barre de navigation ne sert qu'à porter l'accès aux réglages :
            // son fond opaque ferait une seconde bande au-dessus de l'en-tête.
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Palette.phosphor)
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .sheet(isPresented: $showsServerSetup) { ServerSetupView() }
    }

    // MARK: - En-tête

    private var header: some View {
        HeaderCapsule(brand: brand)
    }

    /// Avant la première réponse du serveur, la marque n'est pas encore connue :
    /// on affiche celle du produit plutôt qu'un en-tête vide qui donnerait
    /// l'impression que l'app est cassée.
    private var brand: Brand {
        store.server?.brand ?? Brand(name: "Multi TV Remote", tagline: "multi tv universal remote")
    }

    // MARK: - Barre d'outils

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // Sans serveur, les réglages n'auraient rien à lire : le bouton
            // n'apparaît qu'une fois une adresse enregistrée (même règle que le
            // rendu piloté par les capacités — jamais de commande inopérante).
            if store.serverURL != nil {
                Button {
                    Haptics.selection()
                    showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Réglages"))
            }
        }
    }

    // MARK: - Dock de pièces

    private var rooms: [RoomState] { store.server?.rooms ?? [] }

    /// Une seule pièce : pas de dock. Le contenu récupère la place, et
    /// l'utilisateur n'a de toute façon rien à choisir.
    private var dockIsVisible: Bool {
        if case .connected = store.connection { return rooms.count > 1 }
        return false
    }

    @ViewBuilder
    private var dock: some View {
        if dockIsVisible {
            RoomDock(rooms: rooms, active: store.activeRoom) { name in
                guard store.activeRoom != name else { return }
                Haptics.selection()
                store.activeRoom = name
            }
        }
    }

    // MARK: - Appairage

    /// `sheet(item:)` réclame un binding, or l'appareil en attente de code est
    /// déduit de l'état serveur : la lecture vient du magasin, et l'écriture à
    /// `nil` (glissement vers le bas) vaut « plus tard ». Sans cet oubli, la
    /// feuille reviendrait au sondage suivant, 2,5 s plus tard, indéfiniment.
    private var pairingDevice: Binding<DeviceState?> {
        Binding(
            get: { store.pairingDevice },
            set: { updated in
                guard updated == nil, let pending = store.pairingDevice else { return }
                store.dismissPairing(pending.id)
            }
        )
    }

    // MARK: - Toast

    @ViewBuilder
    private var toastLayer: some View {
        if let toast = store.toast {
            ToastView(message: toast)
                .padding(.horizontal, 16)
                // Le toast se pose AU-DESSUS du dock : recouvrir les onglets
                // pendant 2,8 s rendrait le changement de pièce impossible au
                // moment précis où l'utilisateur enchaîne les actions.
                .padding(.bottom, dockIsVisible ? 84 : 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Aiguillage des états de connexion

    @ViewBuilder
    private var content: some View {
        switch store.connection {
        case .needsSetup:
            ServerSetupView()

        case .searching:
            ConnectionNotice(
                symbol: "antenna.radiowaves.left.and.right",
                title: "Connexion",
                message: searchingMessage,
                isBusy: true
            ) {
                ChipButton(title: "Changer de serveur") { showsServerSetup = true }
            }

        case .unreachable(let message):
            ConnectionNotice(
                symbol: "exclamationmark.triangle",
                title: "Serveur injoignable",
                // Message déjà rédigé en français pour l'utilisateur final
                // (serveur ou couche transport) : affiché tel quel.
                message: message
            ) {
                ChipButton(title: "Réessayer", isProminent: true) {
                    Task { await store.refreshNow() }
                }
                ChipButton(title: "Changer de serveur") { showsServerSetup = true }
            }

        case .connected:
            connectedContent
        }
    }

    private var searchingMessage: String {
        guard let url = store.serverURL else { return "Recherche du serveur sur le réseau local…" }
        return "Connexion à \(Self.label(url))…"
    }

    @ViewBuilder
    private var connectedContent: some View {
        if let room = activeRoom {
            // RoomView porte son propre défilement et réserve la hauteur du
            // dock : on ne l'emboîte surtout pas dans un second ScrollView.
            RoomView(room: room)
                // Largeur maximale identique à la PWA : sur iPad, une colonne
                // pleine largeur éloignerait les commandes du pouce.
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
        } else {
            ConnectionNotice(
                symbol: "tv",
                title: "Aucun appareil",
                message: "Ajoute tes TV pour commencer.\nLe scan réseau les trouve automatiquement."
            ) {
                ChipButton(title: "Ouvrir les réglages", isProminent: true) {
                    showsSettings = true
                }
            }
        }
    }

    /// Le serveur peut renommer ou supprimer une pièce entre deux sondages : on
    /// retombe sur la première plutôt que d'afficher un écran vide.
    private var activeRoom: RoomState? {
        rooms.first { $0.name == store.activeRoom } ?? rooms.first
    }

    private static func label(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }
}

// MARK: - Fond

/// Lueurs ambiantes fixes (phosphore, ambre, bleu), comme dans l'interface web :
/// c'est la lumière que les surfaces de verre réfractent. Statiques
/// volontairement — animer un fond situé sous des couches floutées obligerait le
/// GPU à recomposer tout l'écran à chaque image.
private struct RootBackdrop: View {
    var body: some View {
        ZStack {
            Palette.bg
            RadialGradient(
                colors: [Palette.green.opacity(0.10), .clear],
                center: UnitPoint(x: 0.12, y: 0.06),
                startRadius: 0,
                endRadius: 360
            )
            RadialGradient(
                colors: [Palette.amber.opacity(0.07), .clear],
                center: UnitPoint(x: 0.88, y: 0.20),
                startRadius: 0,
                endRadius: 320
            )
            RadialGradient(
                colors: [Palette.custom.opacity(0.08), .clear],
                center: UnitPoint(x: 0.5, y: 1.0),
                startRadius: 0,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }
}

// MARK: - En-tête

/// Capsule de verre : marque, sous-titre, heure. Elle flotte au-dessus du
/// contenu, c'est donc l'une des rares surfaces à mériter un vrai flou.
private struct HeaderCapsule: View {
    let brand: Brand

    var body: some View {
        GlassEffectContainer {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(brand.name)
                    .font(Typo.label(nameSize, weight: .bold))
                    .tracking(Typo.tracking(nameSize, em: brand.name.count > 9 ? 0.10 : 0.16))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                if !brand.tagline.isEmpty {
                    Text(brand.tagline)
                        .font(Typo.mono(9))
                        .tracking(Typo.tracking(9, em: 0.18))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        // Le sous-titre cède la place avant le nom : c'est la
                        // marque qui identifie l'écran, pas la baseline.
                        .layoutPriority(-1)
                }

                Spacer(minLength: 8)

                clock
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
    }

    /// `TimelineView` plutôt qu'un Timer : le système réveille la vue au début
    /// de chaque minute et rien ne tourne pendant que l'app est en arrière-plan.
    private var clock: some View {
        TimelineView(.everyMinute) { context in
            Text(Self.hourMinute(context.date))
                .font(Typo.mono(10))
                .tracking(Typo.tracking(10, em: 0.12))
                .monospacedDigit()
                .foregroundStyle(Palette.faint)
                .accessibilityLabel(Text("Heure"))
        }
    }

    private var nameSize: CGFloat { brand.name.count > 9 ? 20 : 26 }

    /// Affichage 24 h quelle que soit la locale du téléphone : c'est un relevé
    /// de façade, comme sur un ampli, pas une date à localiser.
    private static func hourMinute(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

// MARK: - Dock de pièces

private struct RoomDock: View {
    let rooms: [RoomState]
    let active: String?
    let select: (String) -> Void

    var body: some View {
        GlassEffectContainer {
            // Deux pièces tiennent sans défiler et la capsule se resserre
            // autour d'elles ; au-delà, elle défile. Un dock pleine largeur à
            // deux onglets ferait une barre vide aux trois quarts.
            ViewThatFits(in: .horizontal) {
                tabs
                ScrollView(.horizontal) { tabs }
                    .scrollIndicators(.hidden)
            }
            .padding(5)
            .glassEffect(.regular, in: .capsule)
        }
        .frame(maxWidth: 596)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .shadow(color: .black.opacity(0.55), radius: 16, y: 10)
        .accessibilityLabel(Text("Pièces"))
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(rooms) { room in
                RoomTab(room: room, isActive: room.name == active) {
                    select(room.name)
                }
            }
        }
    }
}

private struct RoomTab: View {
    let room: RoomState
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(room.name)
                    .font(Typo.label(14, weight: .semibold))
                    .tracking(Typo.tracking(14, em: 0.14))
                    .textCase(.uppercase)
                    .foregroundStyle(isActive ? Palette.text : Palette.dim)
                    .lineLimit(1)

                // Le compte d'appareils dit tout de suite si la pièce vaut le
                // détour ; en mono, il ne se confond pas avec le nom.
                Text("\(room.devices.count)")
                    .font(Typo.mono(9))
                    .monospacedDigit()
                    .foregroundStyle(isActive ? Palette.phosphor.opacity(0.85) : Palette.faint)
            }
            .padding(.horizontal, 18)
            // 44 pt : l'onglet se tape au pouce, souvent sans regarder.
            .frame(minHeight: 44)
            .background {
                Capsule(style: .continuous)
                    .fill(isActive ? Palette.phosphor.opacity(0.14) : Color.clear)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isActive ? Palette.phosphor.opacity(0.35) : .clear, lineWidth: 1)
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(DockPress())
        .accessibilityLabel(Text(room.name))
        .accessibilityValue(Text("\(room.devices.count) appareils"))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

/// Enfoncement à la pression, en `scaleEffect` seul : animer une géométrie ou un
/// flou au-dessus d'une surface de verre coûterait une recomposition par image.
private struct DockPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration)
    }

    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - Écrans d'état

/// Panneau plein écran des états sans contenu : recherche, panne, pièce vide.
/// Défilable parce que le message peut venir du serveur — il n'a aucune raison
/// d'être court, et il ne doit jamais devenir illisible en gros caractères.
private struct ConnectionNotice<Actions: View>: View {
    private let symbol: String
    private let title: String
    private let message: String
    private let isBusy: Bool
    private let actions: Actions

    init(
        symbol: String,
        title: String,
        message: String,
        isBusy: Bool = false,
        @ViewBuilder actions: () -> Actions
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.isBusy = isBusy
        self.actions = actions()
    }

    var body: some View {
        ScrollView {
            GlassCard {
                VStack(spacing: 14) {
                    Image(systemName: symbol)
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Palette.dim)

                    Text(title)
                        .font(Typo.label(18, weight: .semibold))
                        .tracking(Typo.tracking(18, em: 0.12))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.text)
                        .multilineTextAlignment(.center)

                    Text(message)
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.dim)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)

                    if isBusy {
                        ProgressView()
                            .tint(Palette.phosphor)
                    }

                    // Les actions passent à la ligne plutôt que de rétrécir :
                    // deux pastilles compressées descendraient sous 44 pt.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actions }
                        VStack(spacing: 10) { actions }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(22)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }
}
