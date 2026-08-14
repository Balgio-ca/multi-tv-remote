//  DeviceEditorView.swift — ajout ET modification d'une fiche d'appareil.
//
//  La modification est la raison d'être de cet écran, et c'est ce que
//  l'interface web n'a pas : sans elle, une IP qui change (bail DHCP renouvelé,
//  TV rebranchée sur une autre borne) oblige à supprimer puis recréer la fiche
//  — or la suppression détruit le certificat d'appairage (devices.js efface
//  `cert-<id>.json`), donc il faut ré-appairer la TV pour une adresse qui a
//  bougé toute seule. Un PATCH conserve l'identifiant, donc le certificat.
//
//  L'écran valide localement le strict minimum (les mêmes règles que
//  `normalizeDevice`) pour éviter un aller-retour évident, mais la validation
//  qui fait autorité reste celle du serveur : ses refus sont affichés TELS
//  QUELS, ils nomment le vrai problème (« Un appareil utilise déjà 192.168.0.70:5555 »).

import SwiftUI

struct DeviceEditorView: View {

    @Environment(\.dismiss) private var dismiss

    private let store = AppStore.shared

    /// `nil` = création.
    private let device: DeviceRecord?
    private let rooms: [String]
    private let onSaved: (DeviceRecord) -> Void

    @State private var name: String
    @State private var type: String
    @State private var host: String
    @State private var port: String
    @State private var room: String
    /// La pièce est saisie librement plutôt que choisie dans la liste.
    @State private var isNewRoom: Bool
    @State private var isSaving = false
    @State private var notice: DevicesNotice?
    @State private var guideType: CatalogType?
    @FocusState private var focus: Field?

    init(
        device: DeviceRecord? = nil,
        rooms: [String] = [],
        onSaved: @escaping (DeviceRecord) -> Void = { _ in }
    ) {
        self.device = device
        self.rooms = rooms
        self.onSaved = onSaved

        _name = State(initialValue: device?.name ?? "")
        _type = State(initialValue: device?.type ?? "")
        _host = State(initialValue: device?.host ?? "")
        _port = State(initialValue: device?.port.map(String.init) ?? "")
        let initialRoom = device?.room ?? rooms.first ?? "Salon"
        _room = State(initialValue: initialRoom)
        // Une pièce absente de la liste (celle d'une fiche qu'on vient de
        // déplacer) doit rester éditable, pas être écrasée par le menu.
        _isNewRoom = State(initialValue: !rooms.contains(initialRoom))
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    if let notice {
                        DevicesNoticeBanner(notice: notice)
                    }

                    if device != nil {
                        editingHint
                    }

                    identityBlock
                    networkBlock
                    roomBlock
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .animation(.easeOut(duration: 0.18), value: isNewRoom)
                .animation(.easeOut(duration: 0.18), value: notice?.id)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .top) { header }
        .safeAreaInset(edge: .bottom) { actionBar }
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .preferredColorScheme(.dark)
        .task {
            // Le catalogue est la source de vérité des types : sans lui on ne
            // peut ni nommer, ni proposer, ni valider un type.
            if store.catalog.isEmpty { await store.reloadCatalog() }
            if type.isEmpty { type = store.catalog.first?.id ?? "" }
        }
        // Guide commun au produit (Views/SetupGuideSheet.swift) : c'est lui qui
        // explique comment activer le débogage réseau, sans quoi le mute
        // retombe en mode deviné.
        .sheet(item: $guideType) { SetupGuideSheet(type: $0) }
    }

    // MARK: - En-tête et barre d'action (surfaces flottantes → verre)

    private var header: some View {
        GlassEffectContainer {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(device == nil ? "Nouvel appareil" : "Modifier")
                        .font(Typo.label(21, weight: .semibold))
                        .tracking(Typo.tracking(21, em: 0.06))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.text)

                    Text(device?.name ?? "fiche du registre")
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.dim)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Text("Annuler")
                        .font(Typo.label(13, weight: .semibold))
                        .tracking(Typo.tracking(13, em: 0.1))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.dim)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(Palette.panel.opacity(0.55)), in: .rect(cornerRadius: 24))
        }
        .padding(.horizontal, 12)
        // Laisse la place à l'indicateur de glissement de la feuille.
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private var actionBar: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                if isSaving {
                    ProgressView().tint(Palette.green)
                    Text("Enregistrement…")
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.dim)
                    Spacer(minLength: 0)
                } else {
                    ChipButton(
                        title: device == nil ? "Ajouter l’appareil" : "Enregistrer",
                        tint: Palette.green,
                        isProminent: true
                    ) {
                        Task { await save() }
                    }
                    .disabled(!isValid)
                    .opacity(isValid ? 1 : 0.45)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(Palette.panel.opacity(0.5)), in: .rect(cornerRadius: 26))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    // MARK: - Blocs de saisie

    private var editingHint: some View {
        GlassCard(cornerRadius: 16) {
            Text("Corriger l’adresse ici conserve l’appairage de la TV. Supprimer puis recréer la fiche détruirait son certificat et imposerait un nouveau code à 6 caractères.")
                .font(Typo.mono(11))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
        }
    }

    private var identityBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Identité")

            GlassCard(cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    EditorField(title: "Nom") {
                        TextField("TV du bar", text: $name)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .name)
                            .onSubmit { focus = .host }
                            .editorTextStyle()
                    }

                    Divider().overlay(Palette.line)

                    EditorField(title: "Type") {
                        HStack(spacing: 10) {
                            Menu {
                                ForEach(store.catalog) { entry in
                                    Button {
                                        Haptics.selection()
                                        type = entry.id
                                    } label: {
                                        Text(entry.label)
                                    }
                                }
                            } label: {
                                MenuValue(text: typeLabel, isEmpty: type.isEmpty)
                            }
                            .disabled(store.catalog.isEmpty)

                            if let entry = selectedType, entry.setup != nil {
                                Button {
                                    Haptics.selection()
                                    guideType = entry
                                } label: {
                                    Text("Guide")
                                        .font(Typo.label(12, weight: .semibold))
                                        .tracking(Typo.tracking(12, em: 0.08))
                                        .textCase(.uppercase)
                                        .foregroundStyle(Palette.phosphor)
                                        .frame(minWidth: 64, minHeight: 44)
                                        .background {
                                            Capsule(style: .continuous)
                                                .fill(Palette.raise.opacity(0.7))
                                                .overlay {
                                                    Capsule(style: .continuous)
                                                        .strokeBorder(Palette.phosphor.opacity(0.3), lineWidth: 1)
                                                }
                                        }
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("Guide d’installation"))
                            }
                        }
                    }

                    if store.catalog.isEmpty {
                        Text("Catalogue indisponible : le serveur n’a pas encore répondu. Les types pris en charge viennent de lui, l’app n’en invente pas.")
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let capabilities = selectedType?.capabilities, !capabilities.isEmpty {
                        Text("Contrôles disponibles : \(capabilities.map(capabilityLabel).joined(separator: " · "))")
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
        }
    }

    private var networkBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Réseau")

            GlassCard(cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    EditorField(title: "Adresse IP") {
                        // `.decimalPad` n'offre PAS le point en français (la
                        // touche décimale y est une virgule) : le clavier
                        // numérique et ponctuation est le seul qui permette de
                        // taper 192.168.0.70 dans toutes les langues.
                        TextField("192.168.0.70", text: $host)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .host)
                            .onSubmit { focus = .port }
                            .editorTextStyle(mono: true)
                    }

                    if !host.isEmpty && !Self.isValidIPv4(host) {
                        Text("Adresse invalide : quatre nombres de 0 à 255 séparés par des points.")
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider().overlay(Palette.line)

                    EditorField(title: "Port") {
                        TextField(defaultPortPlaceholder, text: $port)
                            .keyboardType(.numberPad)
                            .focused($focus, equals: .port)
                            .editorTextStyle(mono: true)
                    }

                    Text(portHint)
                        .font(Typo.mono(11))
                        .foregroundStyle(portIsValid ? Palette.faint : Palette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            }
        }
    }

    private var roomBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Pièce")

            GlassCard(cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    EditorField(title: "Groupe") {
                        Menu {
                            ForEach(rooms, id: \.self) { existing in
                                Button {
                                    Haptics.selection()
                                    isNewRoom = false
                                    room = existing
                                } label: {
                                    Text(existing)
                                }
                            }
                            Button {
                                Haptics.selection()
                                isNewRoom = true
                                room = ""
                                focus = .room
                            } label: {
                                Text("Nouvelle pièce…")
                            }
                        } label: {
                            MenuValue(
                                text: isNewRoom ? "Nouvelle pièce…" : room,
                                isEmpty: !isNewRoom && room.isEmpty
                            )
                        }
                    }

                    if isNewRoom {
                        EditorField(title: "Nom") {
                            TextField("Man Cave", text: $room)
                                .textInputAutocapitalization(.words)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($focus, equals: .room)
                                .editorTextStyle()
                        }
                    }

                    Text("Les scènes « silence » et « solo » travaillent pièce par pièce : deux TV dans la même pièce se coupent mutuellement, deux pièces différentes s’ignorent.")
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            }
        }
    }

    // MARK: - Validation locale

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedRoom: String { room.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPort: String { port.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var portIsValid: Bool {
        guard !trimmedPort.isEmpty else { return true }
        guard let value = Int(trimmedPort) else { return false }
        return (1...65535).contains(value)
    }

    private var isValid: Bool {
        !trimmedName.isEmpty
            && !type.isEmpty
            && Self.isValidIPv4(trimmedHost)
            && portIsValid
            && !trimmedRoom.isEmpty
    }

    /// Mêmes bornes que `normalizeDevice` côté serveur : quatre octets 0-255.
    private static func isValidIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber),
                  let value = Int(part) else { return false }
            return value <= 255
        }
    }

    // MARK: - Catalogue

    private var selectedType: CatalogType? {
        store.catalog.first { $0.id == type }
    }

    private var typeLabel: String {
        selectedType?.label ?? (type.isEmpty ? "Choisir un type" : type)
    }

    private var defaultPortPlaceholder: String {
        selectedType?.defaultPort.map(String.init) ?? "auto"
    }

    private var portHint: String {
        if !portIsValid { return "Port invalide : un entier de 1 à 65535." }
        if let standard = selectedType?.defaultPort {
            return "Laisse vide pour le port habituel de ce type (\(standard))."
        }
        return "Laisse vide pour le port par défaut choisi par le serveur."
    }

    /// Libellés des capacités déclarées par le pilote (`catalog.js`). Un type
    /// inconnu de cette version de l'app garde son identifiant brut plutôt
    /// qu'une traduction inventée.
    private func capabilityLabel(_ raw: String) -> String {
        switch Capability(rawValue: raw) {
        case .mute: "muet"
        case .volume: "volume"
        case .transport: "lecture"
        case .dpad: "navigation"
        case .power: "veille"
        case .appInfo: "appli en cours"
        case .pairing: "appairage"
        case .adb: "adb"
        case nil: raw
        }
    }

    // MARK: - Enregistrement

    private func save() async {
        guard let api = store.api else {
            notice = DevicesNotice("Aucun serveur configuré.", ok: false)
            return
        }
        guard isValid else { return }

        focus = nil
        isSaving = true
        defer { isSaving = false }

        do {
            let saved: DeviceRecord
            if let device {
                // PATCH n'envoie que des chaînes (contrat de l'APIClient). Un
                // port vide part explicitement à "" : le serveur le relit comme
                // « remets le port par défaut du type », ce qu'une clé absente
                // ne ferait pas.
                saved = try await api.updateDevice(id: device.id, patch: [
                    "name": trimmedName,
                    "type": type,
                    "host": trimmedHost,
                    "port": trimmedPort,
                    "room": trimmedRoom,
                ])
            } else {
                saved = try await api.addDevice(
                    name: trimmedName,
                    type: type,
                    host: trimmedHost,
                    room: trimmedRoom,
                    port: trimmedPort.isEmpty ? nil : Int(trimmedPort)
                )
            }
            Haptics.success()
            onSaved(saved)
            // Le pilote est recréé à chaud côté serveur : la relecture ramène
            // le nouvel état (adb, appairage) sans attendre le prochain sondage.
            await store.refreshNow()
            dismiss()
        } catch {
            Haptics.warning()
            notice = DevicesNotice(humanMessage(error), ok: false)
        }
    }

    /// Message serveur affiché mot pour mot : il désigne le vrai problème
    /// (« Un appareil utilise déjà 192.168.0.70:5555 »), une reformulation le
    /// perdrait.
    private func humanMessage(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError, !message.isEmpty { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        return (error as NSError).localizedDescription
    }

    private enum Field: Hashable { case name, host, port, room }
}

// MARK: - Briques de saisie

/// Libellé sérigraphié + champ. Le libellé est au-dessus et non à gauche :
/// une IP en chiffres monospacés a besoin de toute la largeur sur un téléphone.
private struct EditorField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Typo.label(11, weight: .semibold))
                .tracking(Typo.tracking(11, em: 0.18))
                .textCase(.uppercase)
                .foregroundStyle(Palette.dim)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Valeur affichée par un `Menu` : même hauteur et même matière qu'un champ de
/// saisie, pour que la ligne « Type » ne paraisse pas d'une autre famille.
private struct MenuValue: View {
    let text: String
    let isEmpty: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(Typo.label(15, weight: .medium))
                .foregroundStyle(isEmpty ? Palette.faint : Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.dim)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.raise.opacity(0.7))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.glassLine, lineWidth: 1)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private extension View {
    /// Habillage commun des champs : creux sombre, texte clair, curseur vert.
    /// `minHeight: 44` porte la zone tactile bien au-delà de la hauteur du
    /// texte, qui suffirait à peine sur un téléphone tenu d'une main.
    func editorTextStyle(mono: Bool = false) -> some View {
        self
            .textFieldStyle(.plain)
            .font(mono ? Typo.mono(15) : Typo.label(15, weight: .medium))
            .foregroundStyle(Palette.text)
            .tint(Palette.green)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.bg.opacity(0.55))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Palette.line, lineWidth: 1)
                    }
            }
    }
}
