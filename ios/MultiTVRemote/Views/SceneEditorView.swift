import SwiftUI

// Éditeur d'une scène personnalisée.
//
// Trois partis pris commandent tout ce fichier :
//
// 1. La validation appartient au SERVEUR (`server/src/scenes.js`). On ne
//    reproduit ici NI la règle du nom obligatoire NI celle de l'action minimum :
//    on envoie ce que l'utilisateur a composé et on affiche le refus tel quel,
//    ces messages étant déjà rédigés en français pour l'utilisateur final.
//    Dupliquer les règles côté client, c'est se condamner à diverger d'elles.
//
// 2. Le serveur exécute les actions DANS L'ORDRE du tableau (boucle de
//    `runScene`). L'ordre est donc numéroté à l'écran et réordonnable : « couper
//    le son puis lancer la lecture » n'a pas le même effet que l'inverse.
//
// 3. Rendu piloté par les capacités : on ne propose à un appareil que ce que son
//    pilote déclare savoir faire. Une scène qui contiendrait « Touche : Haut »
//    sur une TV sans pavé directionnel échouerait à l'exécution, longtemps après
//    qu'on l'ait composée — au moment le plus coûteux pour l'utilisateur.

// MARK: - Vocabulaire des actions

/// Les cinq actions acceptées par le serveur (`ACTIONS` dans `scenes.js`).
/// Type volontairement privé au fichier : c'est du vocabulaire d'édition, la
/// donnée qui circule reste `SceneAction` (miroir du JSON).
private enum SceneActionKind: String, CaseIterable, Identifiable, Hashable {
    case mute
    case unmute
    case playPause = "play_pause"
    case standby
    case key

    var id: String { rawValue }

    /// Mêmes mots que l'éditeur web : l'utilisateur passe d'un client à l'autre.
    var frenchLabel: String {
        switch self {
        case .mute: "Couper le son"
        case .unmute: "Rétablir le son"
        case .playPause: "Lecture / pause"
        case .standby: "Mettre en veille"
        case .key: "Touche…"
        }
    }

    /// Ce que l'appareil doit savoir faire pour que l'action ait un sens.
    static func available(on device: DeviceState) -> [SceneActionKind] {
        allCases.filter { kind in
            switch kind {
            case .mute, .unmute: device.can(.mute)
            case .playPause: device.can(.transport)
            case .standby: device.can(.power)
            case .key: !keys(on: device).isEmpty
            }
        }
    }

    /// Touches proposées pour l'action « Touche… ». Le filtrage reprend
    /// exactement celui des bandeaux de la PWA : le volume reste offert aux
    /// appareils qui ne déclarent que `mute`, parce que la touche existe quand
    /// même sur leur télécommande.
    static func keys(on device: DeviceState) -> [RemoteKey] {
        RemoteKey.allCases.filter { key in
            switch key {
            case .mute: device.can(.mute)
            case .volUp, .volDown: device.can(.volume) || device.can(.mute)
            case .playPause: device.can(.transport)
            case .power: device.can(.power)
            case .up, .down, .left, .right, .ok, .back, .home, .menu: device.can(.dpad)
            }
        }
    }
}

// MARK: - Ligne en cours d'édition

/// Copie de travail d'une action. L'identité (`UUID`) est locale à l'écran :
/// le serveur ne numérote pas les actions, et sans identité stable une ligne
/// déplacée perdrait son geste de glissement en cours de route.
private struct DraftAction: Identifiable, Equatable {
    let id = UUID()
    var deviceId: String
    var kind: SceneActionKind
    var key: RemoteKey
}

private extension DraftAction {
    /// Dans une extension pour conserver l'initialiseur membre à membre.
    init(_ action: SceneAction) {
        // Une action inconnue de cette version de l'app se présente comme
        // « Couper le son » : on ne peut pas afficher ce qu'on ne sait pas
        // décrire, et laisser la ligne vide inviterait à l'enregistrer telle
        // quelle.
        self.init(
            deviceId: action.deviceId,
            kind: SceneActionKind(rawValue: action.action) ?? .mute,
            key: action.key.flatMap(RemoteKey.init(rawValue:)) ?? .ok
        )
    }

    /// Première ligne proposée : le premier appareil réellement pilotable.
    static func seed(devices: [DeviceState]) -> DraftAction? {
        guard let device = devices.first(where: { !SceneActionKind.available(on: $0).isEmpty }) else {
            return nil
        }
        return DraftAction(
            deviceId: device.id,
            kind: SceneActionKind.available(on: device).first ?? .mute,
            key: SceneActionKind.keys(on: device).first ?? .ok
        )
    }
}

// MARK: - Écran

struct SceneEditorView: View {

    /// `nil` = création.
    private let existing: CustomScene?
    private let store: AppStore
    private let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var label: String
    @State private var room: String?
    @State private var actions: [DraftAction]
    @State private var isSaving = false
    /// Message du serveur, affiché tel quel. Il vit ici et pas dans le toast de
    /// l'app : cet écran est présenté en feuille, il recouvre le toast.
    @State private var failure: String?

    // Glissement : la ligne saisie suit le doigt, le tableau est déplacé dès
    // qu'on a franchi une hauteur de ligne.
    @State private var draggedID: DraftAction.ID?
    @State private var dragOffset: CGFloat = 0
    /// Ce que les déplacements déjà effectués ont absorbé du geste en cours.
    @State private var dragConsumed: CGFloat = 0

    /// Hauteur de ligne FIXE : c'est elle qui convertit une distance parcourue
    /// en nombre de crans. `@ScaledMetric` la fait suivre Dynamic Type, sinon
    /// le calcul mentirait dès que l'utilisateur grossit le texte.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 104
    private let rowSpacing: CGFloat = 8

    init(scene: CustomScene? = nil, store: AppStore = .shared, onSaved: @escaping () -> Void = {}) {
        existing = scene
        self.store = store
        self.onSaved = onSaved
        _label = State(initialValue: scene?.label ?? "")
        // `scene.map` puis `??` : une scène existante SANS pièce doit rester
        // sans pièce. Un simple `scene?.room ?? activeRoom` la rattacherait à la
        // pièce courante à la première ouverture de l'éditeur.
        _room = State(initialValue: scene.map(\.room) ?? store.activeRoom)
        let devices = store.server?.devices ?? []
        _actions = State(
            initialValue: scene.map { $0.actions.map(DraftAction.init) }
                ?? [DraftAction.seed(devices: devices)].compactMap { $0 }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                identityCard
                actionsSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 28)
        }
        .background(Palette.bg.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { commandBar }
        .presentationBackground(Palette.bg)
        .presentationDragIndicator(.visible)
    }

    // MARK: - En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(existing == nil ? "Nouvelle scène" : "Modifier la scène")
                .font(Typo.label(26, weight: .bold))
                .tracking(Typo.tracking(26, em: 0.02))
                .foregroundStyle(Palette.text)
            Text("Une scène enchaîne des actions sur tes appareils, dans l'ordre. Elle apparaît ensuite avec les autres boutons de scène.")
                .font(Typo.mono(11))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Nom et pièce

    private var identityCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Nom")
                    TextField("Match du samedi", text: $label)
                        .textFieldStyle(.plain)
                        .font(Typo.label(17, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .tint(Palette.green)
                        .textInputAutocapitalization(.sentences)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background { fieldBackground }
                        // Même limite que l'interface web : au-delà, le libellé
                        // ne tient plus sur une tuile de scène. C'est une
                        // contrainte d'affichage, pas une règle du serveur.
                        .onChange(of: label) { _, new in
                            if new.count > 24 { label = String(new.prefix(24)) }
                        }
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Pièce")
                    Menu {
                        Picker("Pièce", selection: roomSelection) {
                            Text("Toutes les pièces").tag("")
                            ForEach(rooms, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                    } label: {
                        menuLabel(room ?? "Toutes les pièces", icon: "square.grid.2x2")
                    }
                    .menuOrder(.fixed)
                    .accessibilityLabel("Pièce de la scène")

                    Text("Sans pièce, la scène reste visible partout.")
                        .font(Typo.mono(10))
                        .foregroundStyle(Palette.faint)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Actions, dans l'ordre")

            Text("Elles partent l'une après l'autre, de haut en bas.")
                .font(Typo.mono(10))
                .foregroundStyle(Palette.faint)

            if actions.isEmpty {
                Text("Aucune action pour l'instant.")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
            } else {
                actionRows
            }

            if usableDevices.isEmpty {
                Text(devices.isEmpty
                     ? "Ajoute d'abord un appareil pour composer une scène."
                     : "Aucun appareil ne déclare d'action pilotable.")
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            } else {
                ChipButton(title: "+ Ajouter une action", tint: Palette.custom) {
                    addAction()
                }
                .padding(.top, 4)
            }
        }
    }

    private var actionRows: some View {
        VStack(spacing: rowSpacing) {
            ForEach($actions) { $action in
                let isDragged = draggedID == action.id
                SceneActionRow(
                    action: $action,
                    position: position(of: action.id),
                    total: actions.count,
                    devices: devices,
                    pickableDevices: usableDevices,
                    height: rowHeight,
                    isDragged: isDragged,
                    onDrag: { drag(action.id, by: $0) },
                    onDragEnd: { endDrag() },
                    onShift: { move(action.id, by: $0) },
                    onDelete: { remove(action.id) }
                )
                .offset(y: isDragged ? dragOffset : 0)
                .scaleEffect(isDragged ? 1.02 : 1)
                .zIndex(isDragged ? 1 : 0)
                // La ligne saisie doit coller au doigt : son changement de place
                // est déjà compensé par l'offset, l'animer en plus la ferait
                // osciller d'un cran à chaque franchissement.
                .transaction { transaction in
                    if isDragged { transaction.animation = nil }
                }
            }
        }
    }

    // MARK: - Barre de commande

    /// Enregistrer et Annuler vivent en bas : c'est la zone du pouce, et cet
    /// écran se remplit d'un doigt sur un téléphone tenu à une main. La barre
    /// flotte au-dessus du contenu, elle a donc droit au verre.
    private var commandBar: some View {
        GlassEffectContainer {
            VStack(spacing: 10) {
                if let failure {
                    Text(failure)
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.redSoft)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isStaticText)
                }
                HStack(spacing: 12) {
                    ChipButton(title: "Annuler") { dismiss() }
                    Spacer(minLength: 8)
                    ChipButton(
                        title: isSaving ? "Envoi…" : "Enregistrer",
                        tint: Palette.green,
                        isProminent: true
                    ) {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Sources de données

    private var devices: [DeviceState] { store.server?.devices ?? [] }

    /// Appareils qui savent faire au moins une des cinq actions.
    private var usableDevices: [DeviceState] {
        devices.filter { !SceneActionKind.available(on: $0).isEmpty }
    }

    /// Pièces connues, plus celle de la scène si elle a disparu du registre :
    /// sinon le menu s'ouvrirait sur une sélection vide et un enregistrement
    /// déplacerait la scène à l'insu de l'utilisateur.
    private var rooms: [String] {
        var names = store.server?.rooms.map(\.name) ?? []
        if names.isEmpty { names = devices.map(\.room) }
        if let room, !room.isEmpty, !names.contains(room) { names.append(room) }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// « Toutes les pièces » se code par la chaîne vide côté menu et par `nil`
    /// côté serveur (`room: null`).
    private var roomSelection: Binding<String> {
        Binding {
            room ?? ""
        } set: { value in
            room = value.isEmpty ? nil : value
            Haptics.selection()
        }
    }

    // MARK: - Édition de la liste

    private func position(of id: DraftAction.ID) -> Int {
        (actions.firstIndex { $0.id == id } ?? 0) + 1
    }

    // `ChipButton` déclenche déjà le retour haptique de l'appui : en ajouter un
    // ici donnerait deux vibrations pour un seul geste.
    private func addAction() {
        guard let seed = DraftAction.seed(devices: usableDevices) else { return }
        withAnimation(.snappy(duration: 0.2)) { actions.append(seed) }
    }

    private func remove(_ id: DraftAction.ID) {
        Haptics.tap()
        withAnimation(.snappy(duration: 0.2)) { actions.removeAll { $0.id == id } }
    }

    /// Réordonnancement au clavier / VoiceOver / menu : l'alternative au geste,
    /// indispensable pour qui ne peut pas maintenir un glissement.
    private func move(_ id: DraftAction.ID, by delta: Int) {
        guard let from = actions.firstIndex(where: { $0.id == id }) else { return }
        let to = from + delta
        guard actions.indices.contains(to) else { return }
        Haptics.selection()
        withAnimation(.snappy(duration: 0.2)) { actions.swapAt(from, to) }
    }

    // MARK: - Glissement

    private func drag(_ id: DraftAction.ID, by translation: CGFloat) {
        if draggedID != id {
            draggedID = id
            dragConsumed = 0
            Haptics.selection()
        }
        dragOffset = translation - dragConsumed
        reorderWhileDragging(id)
    }

    private func reorderWhileDragging(_ id: DraftAction.ID) {
        guard let from = actions.firstIndex(where: { $0.id == id }) else { return }
        let step = rowHeight + rowSpacing
        let shift = Int((dragOffset / step).rounded())
        guard shift != 0 else { return }
        let to = min(max(from + shift, 0), actions.count - 1)
        guard to != from else { return }

        withAnimation(.snappy(duration: 0.18)) {
            let moved = actions.remove(at: from)
            actions.insert(moved, at: to)
        }
        // Le tableau vient de bouger sous le doigt : on retranche de l'offset
        // visuel ce que le déplacement a absorbé. Sans cette compensation, la
        // ligne saisie sauterait d'un cran à chaque franchissement.
        let travelled = CGFloat(to - from) * step
        dragConsumed += travelled
        dragOffset -= travelled
        Haptics.selection()
    }

    private func endDrag() {
        guard draggedID != nil else { return }
        Haptics.tap()
        withAnimation(.snappy(duration: 0.2)) {
            draggedID = nil
            dragOffset = 0
        }
        dragConsumed = 0
    }

    // MARK: - Enregistrement

    private func save() async {
        guard let api = store.api else {
            Haptics.warning()
            failure = "Aucun serveur configuré."
            return
        }
        isSaving = true
        failure = nil
        defer { isSaving = false }

        // On envoie ce qui est à l'écran, y compris une liste vide ou un nom
        // blanc : c'est le serveur qui tranche, et sa réponse est plus juste que
        // n'importe quel contrôle recopié ici.
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = actions.map {
            SceneAction(
                deviceId: $0.deviceId,
                action: $0.kind.rawValue,
                key: $0.kind == .key ? $0.key.rawValue : nil
            )
        }

        do {
            if let existing {
                _ = try await api.updateScene(id: existing.id, label: name, room: room, actions: payload)
            } else {
                _ = try await api.createScene(label: name, room: room, actions: payload)
            }
            Haptics.success()
            await store.reloadCustomScenes()
            // Les tuiles de scène viennent de /api/state : sans relecture
            // immédiate, la scène n'apparaîtrait qu'au tour de sonde suivant.
            await store.refreshNow()
            onSaved()
            dismiss()
        } catch {
            Haptics.warning()
            failure = Self.userMessage(error)
        }
    }

    /// Les messages du serveur sont déjà en français et destinés à
    /// l'utilisateur final : ils sont affichés tels quels, jamais reformulés.
    static func userMessage(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError, !message.isEmpty { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        return (error as NSError).localizedDescription
    }

    // MARK: - Matière

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Palette.raise.opacity(0.75))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Palette.glassLine, lineWidth: 1)
            }
    }

    private func menuLabel(_ text: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.faint)
            Text(text)
                .font(Typo.label(15, weight: .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.faint)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background { fieldBackground }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Ligne d'action

/// Une ligne = un appareil + une action (+ une touche si « Touche… »).
/// Elle est de hauteur fixe : c'est ce qui permet au glissement de convertir
/// une distance en nombre de crans sans mesurer la mise en page.
private struct SceneActionRow: View {

    @Binding var action: DraftAction
    let position: Int
    let total: Int
    /// Tous les appareils connus : sert à retrouver le nom de celui qui est déjà
    /// choisi, même s'il n'est plus pilotable.
    let devices: [DeviceState]
    let pickableDevices: [DeviceState]
    let height: CGFloat
    let isDragged: Bool
    let onDrag: (CGFloat) -> Void
    let onDragEnd: () -> Void
    let onShift: (Int) -> Void
    let onDelete: () -> Void

    var body: some View {
        GlassCard(cornerRadius: 16) {
            HStack(spacing: 8) {
                handle
                VStack(alignment: .leading, spacing: 6) {
                    deviceMenu
                    HStack(spacing: 6) {
                        kindMenu
                        if action.kind == .key { keyMenu }
                    }
                }
                optionsMenu
            }
            .padding(.trailing, 6)
        }
        .frame(height: height)
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.custom.opacity(isDragged ? 0.55 : 0), lineWidth: 1)
        }
    }

    // MARK: Poignée

    /// Numéro d'ordre ET poignée de glissement : le rang est l'information la
    /// plus utile de la ligne (l'ordre d'exécution), autant en faire la prise.
    private var handle: some View {
        VStack(spacing: 4) {
            Text("\(position)")
                .font(Typo.mono(15))
                .monospacedDigit()
                .foregroundStyle(isDragged ? Palette.phosphor : Palette.dim)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.faint)
        }
        .frame(width: 44, height: height)
        .contentShape(Rectangle())
        // Priorité haute : sans elle, le défilement de la page happerait le
        // geste vertical et la ligne ne bougerait jamais.
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { onDrag($0.translation.height) }
                .onEnded { _ in onDragEnd() }
        )
        .accessibilityElement()
        .accessibilityLabel("Action \(position) sur \(total)")
        .accessibilityHint("Glisse pour changer l'ordre d'exécution")
        .accessibilityAction(named: "Monter") { onShift(-1) }
        .accessibilityAction(named: "Descendre") { onShift(1) }
    }

    // MARK: Menus

    private var deviceMenu: some View {
        Menu {
            Picker("Appareil", selection: deviceBinding) {
                ForEach(pickableDevices) { device in
                    Text(title(of: device)).tag(device.id)
                }
                // L'appareil d'une scène ancienne peut avoir quitté le registre :
                // on garde l'entrée pour ne pas réécrire la scène en douce à
                // l'enregistrement — à l'utilisateur de corriger ou supprimer.
                if !pickableDevices.contains(where: { $0.id == action.deviceId }) {
                    Text(currentDeviceName).tag(action.deviceId)
                }
            }
        } label: {
            chip(currentDeviceName, icon: "tv", tint: currentDevice == nil ? Palette.amber : Palette.text)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Appareil de l'action \(position)")
    }

    private var kindMenu: some View {
        Menu {
            Picker("Action", selection: kindBinding) {
                ForEach(availableKinds) { kind in
                    Text(kind.frenchLabel).tag(kind)
                }
            }
        } label: {
            chip(action.kind.frenchLabel, icon: "bolt.horizontal", tint: Palette.text)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Type de l'action \(position)")
    }

    private var keyMenu: some View {
        Menu {
            Picker("Touche", selection: $action.key) {
                ForEach(availableKeys, id: \.self) { key in
                    Text(key.frenchLabel).tag(key)
                }
            }
        } label: {
            chip(action.key.frenchLabel, icon: "dot.circle", tint: Palette.phosphor)
        }
        .menuOrder(.fixed)
        .frame(maxWidth: 140)
        .accessibilityLabel("Touche de l'action \(position)")
    }

    /// Réordonnancement et suppression sans geste : la même liste sert de
    /// solution de repli quand le glissement n'est pas praticable.
    private var optionsMenu: some View {
        Menu {
            Button { onShift(-1) } label: { Label("Monter", systemImage: "arrow.up") }
                .disabled(position <= 1)
            Button { onShift(1) } label: { Label("Descendre", systemImage: "arrow.down") }
                .disabled(position >= total)
            Divider()
            Button(role: .destructive) { onDelete() } label: {
                Label("Retirer l'action", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.dim)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Options de l'action \(position)")
    }

    // MARK: Liaisons

    private var currentDevice: DeviceState? {
        devices.first { $0.id == action.deviceId }
    }

    private var currentDeviceName: String {
        currentDevice.map(title(of:)) ?? "Appareil retiré"
    }

    private func title(of device: DeviceState) -> String {
        device.room.isEmpty ? device.name : "\(device.name) · \(device.room)"
    }

    /// Actions réellement offertes par l'appareil choisi. Celle déjà en place est
    /// toujours conservée dans la liste : la retirer du menu la ferait basculer
    /// silencieusement sur une autre.
    private var availableKinds: [SceneActionKind] {
        // Appareil disparu : aucune capacité connue, donc aucun filtrage
        // possible. La ligne reste éditable uniquement pour être réparée.
        let list = currentDevice.map { SceneActionKind.available(on: $0) } ?? SceneActionKind.allCases
        return list.contains(action.kind) ? list : list + [action.kind]
    }

    private var availableKeys: [RemoteKey] {
        let list = currentDevice.map { SceneActionKind.keys(on: $0) } ?? RemoteKey.allCases
        return list.contains(action.key) ? list : list + [action.key]
    }

    /// Changer d'appareil recale l'action et la touche sur ses capacités :
    /// garder « Touche : Haut » sur une TV sans pavé directionnel produirait une
    /// scène qui n'échoue qu'à l'exécution, des jours plus tard.
    private var deviceBinding: Binding<String> {
        Binding {
            action.deviceId
        } set: { value in
            action.deviceId = value
            guard let device = devices.first(where: { $0.id == value }) else { return }
            let kinds = SceneActionKind.available(on: device)
            if !kinds.isEmpty, !kinds.contains(action.kind) {
                action.kind = kinds[0]
            }
            let keys = SceneActionKind.keys(on: device)
            if action.kind == .key, !keys.isEmpty, !keys.contains(action.key) {
                action.key = keys[0]
            }
            Haptics.selection()
        }
    }

    private var kindBinding: Binding<SceneActionKind> {
        Binding {
            action.kind
        } set: { value in
            action.kind = value
            if value == .key, !availableKeys.contains(action.key) {
                action.key = availableKeys.first ?? .ok
            }
            Haptics.selection()
        }
    }

    // MARK: Matière

    private func chip(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.faint)
            Text(text)
                .font(Typo.label(14, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Palette.faint)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Palette.raise.opacity(0.75))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Palette.glassLine, lineWidth: 1)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
