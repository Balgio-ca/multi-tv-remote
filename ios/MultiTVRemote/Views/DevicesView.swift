//  DevicesView.swift — le registre des appareils.
//
//  C'est ici que l'app dépasse l'interface web : le registre y est modifiable,
//  pas seulement consultable. La fiche vient de /api/devices (DeviceRecord),
//  pas de l'état runtime : ce sont ces champs-là qui partent en PATCH.
//
//  Deux règles portent tout l'écran :
//
//  1. La suppression détruit le certificat d'appairage (devices.js supprime
//     `cert-<id>.json` avec la fiche). Un tap malencontreux coûterait donc un
//     ré-appairage complet de la TV, code à 6 caractères compris — d'où une
//     confirmation explicite qui NOMME cette conséquence, et jamais un simple
//     balayage.
//  2. Les retours d'erreur sont affichés dans l'écran lui-même, pas seulement
//     dans le toast global : cette vue est présentée en feuille et recouvre la
//     racine, un toast rendu derrière serait invisible.

import SwiftUI

struct DevicesView: View {

    private let store = AppStore.shared

    @State private var records: [DeviceRecord] = []
    @State private var isLoading = true
    @State private var notice: DevicesNotice?
    @State private var editor: EditorTarget?
    @State private var pendingDeletion: DeviceRecord?
    @State private var deletingID: String?
    @State private var showsDiscovery = false

    init() {}

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 12) {
                    if let notice {
                        DevicesNoticeBanner(notice: notice)
                            .transition(.opacity)
                    }

                    if isLoading && records.isEmpty {
                        loadingBlock
                    } else if records.isEmpty {
                        emptyBlock
                    } else {
                        listHeading
                        ForEach(records) { record in
                            row(for: record)
                        }
                        Text("Touche une fiche pour corriger son nom, son adresse ou sa pièce. Modifier une IP conserve l’appairage de la TV.")
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .animation(.easeOut(duration: 0.18), value: records)
                .animation(.easeOut(duration: 0.18), value: notice?.id)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) { actionBar }
        // L'écran est empilé depuis les réglages : on garde la barre système
        // (retour, geste de balayage) plutôt qu'un en-tête maison qui ferait
        // doublon. Les deux surfaces de verre de l'écran restent la barre de
        // navigation et la barre d'actions, toutes deux flottantes.
        .navigationTitle("Appareils")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $editor) { target in
            DeviceEditorView(device: target.record, rooms: knownRooms) { saved in
                notice = DevicesNotice("« \(saved.name) » enregistré.", ok: true)
                Task { await load() }
            }
        }
        .sheet(isPresented: $showsDiscovery) {
            // La pièce ouverte dans l'app est le meilleur pari sur l'endroit où
            // se trouve l'utilisateur — donc sur celui de la TV qu'il ajoute.
            DiscoverySheet(defaultRoom: store.activeRoom ?? knownRooms.first) {
                Task { await load() }
            }
        }
        .confirmationDialog(
            "Supprimer « \(pendingDeletion?.name ?? "cet appareil") » ?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { device in
            Button("Supprimer et oublier l’appairage", role: .destructive) {
                Task { await delete(device) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { device in
            Text("Le certificat d’appairage de \(device.name) sera détruit avec la fiche. Pour la piloter de nouveau, il faudra ré-appairer la TV : nouveau code à 6 caractères affiché à l’écran.\n\nPour corriger une adresse IP qui a changé, utilise plutôt « Modifier » : l’appairage est conservé.")
        }
    }

    // MARK: - Intitulé de liste et barre d'actions

    private var listHeading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SectionLabel(text: "Fiches enregistrées")
            Spacer(minLength: 4)
            Text(countSummary)
                .font(Typo.mono(11))
                .foregroundStyle(Palette.faint)
                .lineLimit(1)
        }
    }

    /// Les deux actions les plus fréquentes de l'écran, dans la zone du pouce.
    /// C'est la seule surface flottante ajoutée par la vue : le reste de la
    /// liste défile dessous en translucidité simple (budget de flou).
    private var actionBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                ChipButton(title: "Ajouter", tint: Palette.green, isProminent: true) {
                    editor = .new
                }
                ChipButton(title: "Scanner le réseau", tint: Palette.phosphor) {
                    showsDiscovery = true
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(Palette.panel.opacity(0.5)), in: .rect(cornerRadius: 26))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    // MARK: - Fiche

    private func row(for record: DeviceRecord) -> some View {
        GlassCard(cornerRadius: 18) {
            HStack(spacing: 10) {
                Button {
                    Haptics.selection()
                    editor = .existing(record)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.name)
                            .font(Typo.label(17, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        Text(subtitle(for: record))
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.dim)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(record.name))
                .accessibilityValue(Text(subtitle(for: record)))
                .accessibilityHint(Text("Modifier la fiche"))

                Button {
                    Haptics.warning()
                    pendingDeletion = record
                } label: {
                    Group {
                        if deletingID == record.id {
                            ProgressView().tint(Palette.dim)
                        } else {
                            Text("Suppr.")
                                .font(Typo.label(12, weight: .semibold))
                                .tracking(Typo.tracking(12, em: 0.08))
                                .textCase(.uppercase)
                                .foregroundStyle(Palette.redSoft)
                        }
                    }
                    .frame(minWidth: 60, minHeight: 44)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Palette.red.opacity(0.12))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(Palette.red.opacity(0.35), lineWidth: 1)
                            }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(deletingID != nil)
                .accessibilityLabel(Text("Supprimer \(record.name)"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var loadingBlock: some View {
        GlassCard {
            HStack(spacing: 12) {
                ProgressView().tint(Palette.green)
                Text("Lecture du registre…")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
            }
            .padding(18)
        }
    }

    private var emptyBlock: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Aucun appareil enregistré")
                    .font(Typo.label(17, weight: .semibold))
                    .foregroundStyle(Palette.text)

                Text("Ajoute une TV à la main si tu connais son adresse IP, ou lance le scan du réseau : il repère les Android TV et les Fire TV allumées et devine leur type d’après les ports ouverts.")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
    }

    // MARK: - Données

    /// Pièces déjà utilisées, dans l'ordre d'apparition du registre — c'est
    /// l'ordre que le serveur emploie aussi pour les onglets de pièce.
    private var knownRooms: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for record in records where !record.room.isEmpty {
            if seen.insert(record.room).inserted { ordered.append(record.room) }
        }
        return ordered
    }

    private var countSummary: String {
        let rooms = knownRooms.count
        let devices = records.count
        let devicePart = devices <= 1 ? "\(devices) appareil" : "\(devices) appareils"
        let roomPart = rooms <= 1 ? "\(rooms) pièce" : "\(rooms) pièces"
        return "\(devicePart) · \(roomPart)"
    }

    private func subtitle(for record: DeviceRecord) -> String {
        var parts = [typeLabel(record.type)]
        // Le port n'est affiché que s'il s'écarte du défaut du type : sinon il
        // encombre la ligne sans rien apprendre.
        let standard = store.catalog.first { $0.id == record.type }?.defaultPort
        if let port = record.port, port != standard {
            parts.append("\(record.host):\(port)")
        } else {
            parts.append(record.host)
        }
        parts.append(record.room)
        return parts.joined(separator: " · ")
    }

    private func typeLabel(_ type: String) -> String {
        store.catalog.first { $0.id == type }?.label ?? type
    }

    private func load() async {
        guard let api = store.api else {
            isLoading = false
            notice = DevicesNotice("Aucun serveur configuré.", ok: false)
            return
        }
        isLoading = true
        defer { isLoading = false }
        // Le catalogue nomme les types et porte les guides : sans lui, l'écran
        // afficherait « androidtv » au lieu de « Android TV / Google TV ».
        if store.catalog.isEmpty { await store.reloadCatalog() }
        do {
            records = try await api.devices()
        } catch {
            notice = DevicesNotice(humanMessage(error), ok: false)
        }
    }

    private func delete(_ record: DeviceRecord) async {
        guard let api = store.api else { return }
        deletingID = record.id
        defer { deletingID = nil }
        do {
            try await api.deleteDevice(id: record.id)
            Haptics.success()
            notice = DevicesNotice("« \(record.name) » supprimé — appairage oublié.", ok: true)
            await load()
            // Le reste de l'app tient sa liste de /api/state : sans cette
            // relecture, la pièce afficherait encore la TV disparue.
            await store.refreshNow()
        } catch {
            Haptics.warning()
            notice = DevicesNotice(humanMessage(error), ok: false)
        }
    }

    /// Les messages du serveur sont déjà rédigés en français pour l'utilisateur
    /// final : ils sont repris mot pour mot, jamais reformulés.
    private func humanMessage(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError, !message.isEmpty { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        return (error as NSError).localizedDescription
    }

    // MARK: - Cible de l'éditeur

    /// `.sheet(item:)` réclame un identifiant : « nouvel appareil » n'en a pas
    /// encore, d'où cette énumération plutôt qu'un `DeviceRecord?`.
    private enum EditorTarget: Identifiable {
        case new
        case existing(DeviceRecord)

        var id: String {
            switch self {
            case .new: "nouveau"
            case .existing(let record): record.id
            }
        }

        var record: DeviceRecord? {
            switch self {
            case .new: nil
            case .existing(let record): record
            }
        }
    }
}

// MARK: - Bandeau d'information

/// Message inline. Il double le toast global parce que cet écran est présenté
/// en feuille : un toast affiché par la vue racine passerait derrière.
struct DevicesNotice: Identifiable, Equatable, Sendable {
    let id = UUID()
    let text: String
    let ok: Bool

    init(_ text: String, ok: Bool) {
        self.text = text
        self.ok = ok
    }
}

/// Bandeau posé DANS le flux : translucidité simple, pas de flou (le budget de
/// verre est réservé à l'en-tête et à la barre d'actions).
struct DevicesNoticeBanner: View {
    let notice: DevicesNotice

    var body: some View {
        Text(notice.text)
            .font(Typo.mono(12))
            .foregroundStyle(notice.ok ? Palette.phosphor : Palette.redSoft)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill((notice.ok ? Palette.green : Palette.red).opacity(0.10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder((notice.ok ? Palette.green : Palette.red).opacity(0.35), lineWidth: 1)
                    }
            }
            .accessibilityElement(children: .combine)
    }
}
