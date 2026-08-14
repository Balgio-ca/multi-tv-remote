//  DiscoverySheet.swift — scan du réseau local et ajout en un tap.
//
//  Le serveur balaye 254 adresses par sous-réseau sur tous les ports déclarés
//  au catalogue, puis interroge adb pour relever le modèle : quelques secondes,
//  parfois plus de dix. Il ne rend AUCUNE progression intermédiaire — d'où le
//  parti pris ici : afficher le temps écoulé et dire ce qui se passe, plutôt
//  qu'une barre qui avancerait toute seule en mentant sur l'avancement réel.
//
//  Le type de chaque candidat est DEVINÉ par le serveur d'après les ports
//  ouverts (6466 = service Remote v2, 5555 = adb) et affiné par le modèle
//  relevé via adb. C'est une déduction, pas une certitude : le guide du type
//  détecté reste à un tap, et le type reste modifiable dans la fiche ensuite.

import SwiftUI

struct DiscoverySheet: View {

    @Environment(\.dismiss) private var dismiss

    private let store = AppStore.shared

    private let defaultRoom: String?
    private let onAdded: () -> Void

    @State private var candidates: [DiscoveryCandidate] = []
    @State private var subnets: [String] = []
    @State private var isScanning = false
    @State private var hasScanned = false
    @State private var elapsed = 0
    @State private var room: String
    @State private var addedHosts: Set<String> = []
    @State private var addingHost: String?
    @State private var notice: DevicesNotice?
    @State private var guideType: CatalogType?

    init(defaultRoom: String? = nil, onAdded: @escaping () -> Void = {}) {
        self.defaultRoom = defaultRoom
        self.onAdded = onAdded
        _room = State(initialValue: defaultRoom ?? "Salon")
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 12) {
                    if let notice {
                        DevicesNoticeBanner(notice: notice)
                    }

                    destinationRow

                    if isScanning {
                        progressBlock
                    } else if !hasScanned {
                        introBlock
                    } else if candidates.isEmpty {
                        emptyBlock
                    }

                    if !candidates.isEmpty {
                        SectionLabel(text: "Trouvés sur le réseau")
                        ForEach(candidates) { candidate in
                            row(for: candidate)
                        }
                        if !subnets.isEmpty {
                            Text("Sous-réseaux balayés : \(subnets.map { "\($0).x" }.joined(separator: ", "))")
                                .font(Typo.mono(11))
                                .foregroundStyle(Palette.faint)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .animation(.easeOut(duration: 0.18), value: candidates)
                .animation(.easeOut(duration: 0.18), value: isScanning)
                .animation(.easeOut(duration: 0.18), value: notice?.id)
            }
        }
        .safeAreaInset(edge: .top) { header }
        .safeAreaInset(edge: .bottom) { actionBar }
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .preferredColorScheme(.dark)
        .task {
            if store.catalog.isEmpty { await store.reloadCatalog() }
        }
        // Le guide est celui de tout le produit (Views/SetupGuideSheet.swift) :
        // le dupliquer ici ferait diverger deux explications du même geste.
        .sheet(item: $guideType) { SetupGuideSheet(type: $0) }
    }

    // MARK: - En-tête et barre d'action (surfaces flottantes → verre)

    private var header: some View {
        GlassEffectContainer {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Scan réseau")
                        .font(Typo.label(21, weight: .semibold))
                        .tracking(Typo.tracking(21, em: 0.06))
                        .textCase(.uppercase)
                        .foregroundStyle(Palette.text)

                    Text(headerSubtitle)
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.dim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }

                Spacer(minLength: 8)

                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Text("Fermer")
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
        // Assez bas pour laisser respirer l'indicateur de glissement de la
        // feuille : le verre ne doit pas venir mordre dessus.
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private var actionBar: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                if isScanning {
                    ProgressView().tint(Palette.phosphor)
                    Text("Balayage en cours — \(elapsed) s")
                        .font(Typo.mono(12))
                        .monospacedDigit()
                        .foregroundStyle(Palette.dim)
                    Spacer(minLength: 0)
                } else {
                    ChipButton(
                        title: hasScanned ? "Relancer le scan" : "Lancer le scan",
                        tint: Palette.phosphor,
                        isProminent: true
                    ) {
                        Task { await scan() }
                    }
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

    // MARK: - Blocs

    /// La pièce de destination est choisie AVANT le scan : sans elle, « ajouter
    /// en un tap » enverrait les TV dans une pièce arbitraire, et les scènes
    /// « silence » de cette pièce se mettraient à couper des TV d'ailleurs.
    private var destinationRow: some View {
        GlassCard(cornerRadius: 16) {
            HStack(spacing: 12) {
                Text("Ajouter dans")
                    .font(Typo.label(12, weight: .semibold))
                    .tracking(Typo.tracking(12, em: 0.14))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.dim)

                Spacer(minLength: 8)

                Menu {
                    ForEach(availableRooms, id: \.self) { name in
                        Button {
                            Haptics.selection()
                            room = name
                        } label: {
                            Text(name)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(room)
                            .font(Typo.label(15, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.dim)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Palette.raise.opacity(0.7))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(Palette.glassLine, lineWidth: 1)
                            }
                    }
                    .contentShape(Capsule())
                }
                .accessibilityLabel(Text("Pièce de destination"))
                .accessibilityValue(Text(room))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var introBlock: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ce que fait le scan")
                    .font(Typo.label(16, weight: .semibold))
                    .foregroundStyle(Palette.text)

                Text("Le serveur teste les 254 adresses de chaque sous-réseau local, sur les ports des types qu’il sait piloter. Le port 6466 signe une Android TV, le port 5555 un canal adb (Fire TV, ou Android TV avec le débogage réseau activé).")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Compte une dizaine de secondes. Les TV éteintes ou en veille profonde ne répondent pas : allume-les avant de lancer.")
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
    }

    /// Indicateur honnête : le serveur ne rend rien avant la fin du balayage,
    /// on affiche donc le temps écoulé et l'étape en cours de description, sans
    /// jamais prétendre connaître un pourcentage.
    private var progressBlock: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ProgressView().tint(Palette.phosphor)
                    Text("\(elapsed) s écoulées")
                        .font(Typo.mono(13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.text)
                }

                Text(elapsed < 12
                     ? "Sondage des adresses du réseau local…"
                     : "Sondage toujours en cours : les appareils qui répondent en adb sont interrogés un par un pour relever leur modèle.")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Le serveur ne renvoie le résultat qu’une fois le balayage terminé : aucune progression intermédiaire n’existe.")
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
        .accessibilityElement(children: .combine)
    }

    private var emptyBlock: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Aucun appareil trouvé")
                    .font(Typo.label(16, weight: .semibold))
                    .foregroundStyle(Palette.text)

                Text("TV allumées ? Débogage activé ? Une Android TV sans débogage réseau reste détectable par le port 6466 ; une Fire TV, elle, n’apparaît qu’une fois le débogage ADB activé.")
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)

                if !subnets.isEmpty {
                    Text("Balayé : \(subnets.map { "\($0).x" }.joined(separator: ", "))")
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.faint)
                }

                HStack(spacing: 10) {
                    ForEach(guidableTypes) { entry in
                        ChipButton(title: entry.label, tint: Palette.phosphor) {
                            guideType = entry
                        }
                    }
                }
                .padding(.top, 2)
            }
            .padding(18)
        }
    }

    // MARK: - Candidat

    private func row(for candidate: DiscoveryCandidate) -> some View {
        let known = isKnown(candidate)

        return GlassCard(cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(candidate.host)
                            .font(Typo.mono(15))
                            .foregroundStyle(known ? Palette.dim : Palette.phosphor)
                            .lineLimit(1)

                        Text(describe(candidate))
                            .font(Typo.mono(11))
                            .foregroundStyle(known ? Palette.faint : Palette.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    if known {
                        Text("Déjà ajouté")
                            .font(Typo.label(11, weight: .semibold))
                            .tracking(Typo.tracking(11, em: 0.12))
                            .textCase(.uppercase)
                            .foregroundStyle(Palette.faint)
                            .padding(.top, 2)
                    }
                }

                HStack(spacing: 10) {
                    if let entry = catalogType(candidate.type), entry.setup != nil {
                        ChipButton(title: "Guide", tint: Palette.dim) {
                            guideType = entry
                        }
                    }

                    Spacer(minLength: 0)

                    if !known {
                        if addingHost == candidate.host {
                            ProgressView()
                                .tint(Palette.green)
                                .frame(minWidth: 44, minHeight: 44)
                        } else {
                            ChipButton(title: "Ajouter", tint: Palette.green, isProminent: true) {
                                Task { await add(candidate) }
                            }
                            .disabled(addingHost != nil)
                        }
                    }
                }
            }
            .padding(14)
        }
        // Grisé, pas masqué : voir sa TV déjà enregistrée dans la liste est la
        // preuve que le scan l'a bien trouvée sur le réseau.
        .opacity(known ? 0.55 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(candidate.host))
        .accessibilityValue(Text(known ? "\(describe(candidate)), déjà ajouté" : describe(candidate)))
    }

    // MARK: - Données

    private var headerSubtitle: String {
        if isScanning { return "balayage… \(elapsed) s" }
        guard hasScanned else { return "aucun scan lancé" }
        let count = candidates.count
        if count == 0 { return "aucun candidat" }
        let addable = candidates.filter { !isKnown($0) }.count
        return count == 1
            ? "1 candidat · \(addable) à ajouter"
            : "\(count) candidats · \(addable) à ajouter"
    }

    /// Pièces existantes, plus celle passée par l'écran appelant. La création
    /// d'une pièce reste dans l'éditeur de fiche : ici on ajoute vite, on ne
    /// réorganise pas la maison.
    private var availableRooms: [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        for name in [defaultRoom, store.activeRoom].compactMap({ $0 }) where !name.isEmpty {
            if seen.insert(name).inserted { ordered.append(name) }
        }
        for state in store.server?.rooms ?? [] where !state.name.isEmpty {
            if seen.insert(state.name).inserted { ordered.append(state.name) }
        }
        if seen.insert("Salon").inserted { ordered.append("Salon") }
        return ordered
    }

    private var guidableTypes: [CatalogType] {
        store.catalog.filter { $0.setup != nil }
    }

    private func catalogType(_ id: String) -> CatalogType? {
        store.catalog.first { $0.id == id }
    }

    /// `known` vient du serveur (il compare aux hôtes du registre) ; on y
    /// ajoute ce qu'on vient d'ajouter soi-même, pour ne pas avoir à relancer
    /// dix secondes de scan juste pour griser une ligne.
    private func isKnown(_ candidate: DiscoveryCandidate) -> Bool {
        (candidate.known ?? false) || addedHosts.contains(candidate.host)
    }

    private func describe(_ candidate: DiscoveryCandidate) -> String {
        var parts = [catalogType(candidate.type)?.label ?? candidate.type]
        if let model = candidate.model, !model.isEmpty { parts.append(model) }
        if let ports = candidate.ports, !ports.isEmpty {
            parts.append("ports \(ports.map(String.init).joined(separator: "/"))")
        }
        return parts.joined(separator: " · ")
    }

    private func suggestedName(for candidate: DiscoveryCandidate) -> String {
        let base = catalogType(candidate.type)?.label ?? candidate.type
        // Le dernier octet suffit à distinguer deux TV du même modèle, et reste
        // court sur une tuile de scène (« Fire TV 13 »).
        let suffix = candidate.host.split(separator: ".").last.map(String.init) ?? candidate.host
        return "\(base) \(suffix)"
    }

    // MARK: - Actions

    private func scan() async {
        guard let api = store.api else {
            notice = DevicesNotice("Aucun serveur configuré.", ok: false)
            return
        }
        guard !isScanning else { return }

        Haptics.tap()
        isScanning = true
        elapsed = 0
        notice = nil

        // Compteur de secondes : la seule progression honnête dont on dispose.
        let ticker = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                elapsed += 1
            }
        }
        defer {
            ticker.cancel()
            isScanning = false
        }

        do {
            let result = try await api.discover()
            candidates = result.candidates
            subnets = result.subnets
            hasScanned = true
            if result.candidates.isEmpty {
                Haptics.warning()
            } else {
                Haptics.success()
            }
        } catch {
            Haptics.warning()
            hasScanned = true
            notice = DevicesNotice(humanMessage(error), ok: false)
        }
    }

    private func add(_ candidate: DiscoveryCandidate) async {
        guard let api = store.api else {
            notice = DevicesNotice("Aucun serveur configuré.", ok: false)
            return
        }
        addingHost = candidate.host
        defer { addingHost = nil }

        do {
            // Le port vient du scan (celui qui a répondu), pas du défaut du
            // type : une Android TV sans débogage réseau n'écoute que 6466.
            let saved = try await api.addDevice(
                name: suggestedName(for: candidate),
                type: candidate.type,
                host: candidate.host,
                room: room,
                port: candidate.port
            )
            addedHosts.insert(candidate.host)
            Haptics.success()
            notice = DevicesNotice("« \(saved.name) » ajouté dans \(saved.room). Renomme-le depuis la liste des appareils.", ok: true)
            onAdded()
            await store.refreshNow()
        } catch {
            Haptics.warning()
            notice = DevicesNotice(humanMessage(error), ok: false)
        }
    }

    private func humanMessage(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            if case .server(_, let message) = apiError, !message.isEmpty { return message }
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        if error is CancellationError { return "Requête interrompue" }
        return (error as NSError).localizedDescription
    }
}
