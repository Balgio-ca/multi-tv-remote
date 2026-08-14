//  SettingsView.swift — réglages de l'app.
//
//  Écran volontairement NATIF (Form, LabeledContent, alerte, liens de
//  navigation) là où le reste du produit est dessiné à la main. Deux raisons :
//  on ne règle rien depuis le canapé dans le noir — on règle une fois, assis,
//  et les gestes attendus (champ à droite, section, bouton rouge en bas) sont
//  ceux de Réglages ; et un formulaire recopié à la main perdrait au passage la
//  gestion du clavier, de Dynamic Type et de VoiceOver.
//
//  L'identité tient donc aux couleurs, aux intitulés sérigraphiés
//  (`SectionLabel`) et au chiffrage en chasse fixe, pas à la structure.
//
//  Verre : rien ici ne flotte au-dessus du contenu sauf le toast, seule surface
//  qui porte un `.glassEffect` (il l'embarque déjà). Les rangées du Form sont
//  translucides, jamais floutées — budget GPU, comme la PWA.

import SwiftUI

struct SettingsView: View {

    @Environment(\.dismiss) private var dismiss

    private let store = AppStore.shared

    // La découverte n'est PAS lancée à l'ouverture de l'écran : elle réveille la
    // radio Wi-Fi et balaie 254 adresses. Ici elle ne sert qu'au dépannage (le
    // serveur a changé d'IP), donc elle attend un appui explicite.
    @State private var discovery = ServerDiscovery()

    @State private var brandName = ""
    @State private var tagline = ""
    @State private var savedBrand = Settings(brandName: "", tagline: "")
    @State private var brandLoaded = false
    @State private var savingBrand = false

    @State private var roomToRename: String?
    @State private var isRenamingRoom = false
    @State private var newRoomName = ""

    @State private var confirmsServerChange = false

    // Retour local plutôt que le toast global de l'AppStore : cet écran se
    // présente en feuille, et une superposition posée par la racine passerait
    // DERRIÈRE elle — le message d'erreur du serveur ne serait jamais lu.
    @State private var notice: ToastMessage?

    var body: some View {
        // Pile de navigation intégrée : l'écran se présente en feuille et doit
        // pouvoir pousser les appareils, les scènes et les guides tout seul.
        NavigationStack {
            Form {
                serverSection
                brandSection
                roomsSection
                devicesSection
                scenesSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(Palette.bg.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .tint(Palette.green)
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    ToastView(message: notice)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 26)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        // La palette n'existe qu'en sombre (Design/Theme.swift : un rack de salon
        // se regarde dans le noir). Sans cela, les libellés fournis par le Form
        // passeraient en noir sur nos rangées sombres en thème clair.
        .preferredColorScheme(.dark)
        .task { await loadBrand() }
        .task(id: notice?.id) { await fadeNotice() }
        .onDisappear { discovery.stopBonjour() }
        .alert(
            Text("Renommer « \(roomToRename ?? "") »"),
            isPresented: $isRenamingRoom
        ) {
            TextField("Nom de la pièce", text: $newRoomName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            Button("Annuler", role: .cancel) {}
            Button("Renommer") { Task { await commitRename() } }
        } message: {
            Text("Tous les appareils de cette pièce suivent. Reprendre le nom d’une pièce existante fusionne les deux.")
        }
        .confirmationDialog(
            Text("Oublier ce serveur ?"),
            isPresented: $confirmsServerChange,
            titleVisibility: .visible
        ) {
            Button("Changer de serveur", role: .destructive) { forgetServer() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("L’adresse enregistrée est effacée et l’app repart sur l’écran de recherche. Les appareils, les scènes et la marque restent sur le serveur.")
        }
    }

    // MARK: - Serveur

    private var serverSection: some View {
        Section {
            LabeledContent {
                Text(store.serverURL.map(Self.shortAddress) ?? "aucune")
                    .font(Typo.mono(13))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } label: {
                Text("Adresse").foregroundStyle(Palette.dim)
            }

            LabeledContent {
                HStack(spacing: 7) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 9, height: 9)
                        .shadow(color: connectionColor.opacity(0.6), radius: 4)
                    Text(connectionLabel).foregroundStyle(connectionColor)
                }
            } label: {
                Text("État").foregroundStyle(Palette.dim)
            }
            .accessibilityElement(children: .combine)

            Button {
                Task { await rediscover() }
            } label: {
                HStack {
                    Text(discovery.isScanning ? "Recherche en cours…" : "Relancer la découverte")
                    Spacer()
                    if discovery.isScanning { ProgressView().controlSize(.small) }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .disabled(discovery.isScanning)

            ForEach(discovery.found) { server in
                Button {
                    select(server)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name)
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            Text(Self.shortAddress(server.url))
                                .font(Typo.mono(11))
                                .foregroundStyle(Palette.faint)
                        }
                        Spacer(minLength: 8)
                        if server.url == store.serverURL {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Palette.green)
                                .accessibilityLabel(Text("serveur actuel"))
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .disabled(server.url == store.serverURL)
            }

            Button(role: .destructive) {
                confirmsServerChange = true
            } label: {
                Text("Changer de serveur")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
        } header: {
            SectionLabel(text: "Serveur")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                // Message déjà rédigé en français par le serveur ou par la couche
                // réseau : affiché tel quel, jamais reformulé.
                if case .unreachable(let message) = store.connection {
                    Text(message).foregroundStyle(Palette.redSoft)
                }
                Text("La découverte interroge le réseau local : Bonjour d’abord, puis un balayage du sous-réseau si le multicast ne passe pas (quelques secondes).")
                    .foregroundStyle(Palette.faint)
            }
            .font(.footnote)
        }
        .listRowBackground(Palette.panel)
    }

    // MARK: - Marque

    private var brandSection: some View {
        Section {
            HStack(spacing: 12) {
                Text("Nom").foregroundStyle(Palette.dim)
                Spacer(minLength: 12)
                TextField("DECK", text: $brandName)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .foregroundStyle(Palette.text)
            }
            .frame(minHeight: 44)

            HStack(spacing: 12) {
                Text("Sous-titre").foregroundStyle(Palette.dim)
                Spacer(minLength: 12)
                TextField("tv control", text: $tagline)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Palette.text)
            }
            .frame(minHeight: 44)

            Button {
                Task { await saveBrand() }
            } label: {
                HStack {
                    Text("Enregistrer la marque")
                    Spacer()
                    if savingBrand { ProgressView().controlSize(.small) }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .disabled(savingBrand || !brandChanged)
        } header: {
            SectionLabel(text: "Marque")
        } footer: {
            Text("Le nom et le sous-titre coiffent l’app comme l’interface web. Les longueurs acceptées sont celles du serveur : c’est lui qui refuse, et il le dit.")
                .font(.footnote)
                .foregroundStyle(Palette.faint)
        }
        .listRowBackground(Palette.panel)
    }

    // MARK: - Pièces

    private var roomsSection: some View {
        Section {
            if rooms.isEmpty {
                Text("Aucune pièce — elles naissent avec le premier appareil.")
                    .foregroundStyle(Palette.faint)
                    .frame(minHeight: 44)
            } else {
                ForEach(rooms) { room in
                    Button {
                        beginRename(room.name)
                    } label: {
                        HStack(spacing: 12) {
                            Text(room.name)
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Self.deviceCount(room.devices.count))
                                .font(Typo.mono(12))
                                .foregroundStyle(Palette.faint)
                            Image(systemName: "pencil")
                                .font(.footnote)
                                .foregroundStyle(Palette.dim)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .accessibilityLabel(Text("Renommer \(room.name)"))
                }
            }
        } header: {
            SectionLabel(text: "Pièces")
        } footer: {
            // Le renommage n'existe pas dans l'interface web : une faute de frappe
            // sur le nom de pièce y crée une pièce en double qu'on ne peut plus
            // fusionner autrement qu'en rééditant chaque appareil.
            Text("Une pièce se renomme ici, pas dans l’interface web. C’est aussi la façon de rattraper une pièce créée en double par une faute de frappe : lui redonner le nom exact de l’autre les fusionne.")
                .font(.footnote)
                .foregroundStyle(Palette.faint)
        }
        .listRowBackground(Palette.panel)
    }

    // MARK: - Appareils et scènes

    private var devicesSection: some View {
        Section {
            NavigationLink {
                DevicesView()
            } label: {
                LabeledContent {
                    Text(Self.deviceCount(store.server?.devices.count ?? 0))
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.faint)
                } label: {
                    Text("Appareils enregistrés").foregroundStyle(Palette.text)
                }
                .frame(minHeight: 44)
            }
        } header: {
            SectionLabel(text: "Appareils")
        } footer: {
            Text("Ajouter, modifier ou retirer un téléviseur, et scanner le réseau à leur recherche.")
                .font(.footnote)
                .foregroundStyle(Palette.faint)
        }
        .listRowBackground(Palette.panel)
    }

    private var scenesSection: some View {
        Section {
            NavigationLink {
                CustomScenesView()
            } label: {
                LabeledContent {
                    Text(store.customScenes.count == 1 ? "1 scène" : "\(store.customScenes.count) scènes")
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.faint)
                } label: {
                    Text("Scènes personnalisées").foregroundStyle(Palette.text)
                }
                .frame(minHeight: 44)
            }
        } header: {
            SectionLabel(text: "Scènes")
        } footer: {
            Text("Les scènes solo, silence et extinction sont générées par le serveur. Ici on compose les siennes, action par action.")
                .font(.footnote)
                .foregroundStyle(Palette.faint)
        }
        .listRowBackground(Palette.panel)
    }

    // MARK: - À propos

    private var aboutSection: some View {
        Section {
            LabeledContent {
                Text(Self.appVersion)
                    .font(Typo.mono(13))
                    .foregroundStyle(Palette.text)
            } label: {
                Text("Version").foregroundStyle(Palette.dim)
            }

            NavigationLink {
                SetupGuidesListView()
            } label: {
                Text("Guides d’installation").foregroundStyle(Palette.text)
                    .frame(minHeight: 44)
            }
        } header: {
            SectionLabel(text: "À propos")
        } footer: {
            // Rappel structurant, pas une précaution de forme : les protocoles des
            // téléviseurs (adb, Remote v2) sont strictement locaux. Aucun service
            // en ligne ne peut piloter les TV — le serveur doit rester sur le LAN.
            Text("Les téléviseurs ne se pilotent que depuis leur propre réseau : le serveur doit rester allumé sur le même réseau local que ce téléphone (un NAS, un mini-PC). Aucun service en ligne ne peut le remplacer.")
                .font(.footnote)
                .foregroundStyle(Palette.faint)
        }
        .listRowBackground(Palette.panel)
    }

    // MARK: - Découverte du serveur

    private func rediscover() async {
        Haptics.tap()
        discovery.startBonjour()
        await discovery.scanSubnet()
        if discovery.found.isEmpty {
            Haptics.warning()
            flash("Aucun serveur trouvé — ce téléphone est-il sur le même Wi-Fi ?", ok: false)
        } else {
            Haptics.success()
        }
    }

    private func select(_ server: FoundServer) {
        Haptics.selection()
        store.serverURL = server.url
        flash("Serveur : \(server.name)", ok: true)
    }

    private func forgetServer() {
        Haptics.warning()
        discovery.stopBonjour()
        // Effacer l'adresse fait repasser l'AppStore en `needsSetup` : c'est la
        // racine qui affiche alors ServerSetupView. On referme cet écran pour ne
        // pas rester posé par-dessus, feuille orpheline d'un serveur disparu.
        store.serverURL = nil
        dismiss()
    }

    // MARK: - Marque

    private var brandChanged: Bool {
        brandName.trimmed != savedBrand.brandName || tagline.trimmed != savedBrand.tagline
    }

    private func loadBrand() async {
        guard !brandLoaded, let api = store.api else { return }
        // Repli sur la marque déjà reçue dans /api/state : l'écran reste
        // renseigné même si la requête dédiée passe à côté d'un paquet.
        let loaded = (try? await api.settings())
            ?? store.server.map { Settings(brandName: $0.brand.name, tagline: $0.brand.tagline) }
        guard let loaded else { return }
        brandLoaded = true
        apply(brand: loaded)
    }

    private func saveBrand() async {
        guard let api = store.api else {
            Haptics.warning()
            return flash("Aucun serveur configuré", ok: false)
        }
        savingBrand = true
        defer { savingBrand = false }
        do {
            // Les deux champs partent tels que saisis, vides compris : les bornes
            // (1-24 et 40) appartiennent au serveur, et son refus est déjà écrit
            // pour l'utilisateur. Les redire ici, c'est prendre le risque de le
            // contredire le jour où elles bougeront.
            let saved = try await api.saveSettings(brandName: brandName.trimmed, tagline: tagline.trimmed)
            apply(brand: saved)
            Haptics.success()
            flash("Marque enregistrée", ok: true)
            // L'en-tête de l'app lit la marque dans /api/state, pas ici : on relit
            // plutôt que d'entretenir une seconde copie qui dériverait.
            await store.refreshNow()
        } catch {
            Haptics.warning()
            flash(serverMessage(error), ok: false)
        }
    }

    private func apply(brand: Settings) {
        savedBrand = brand
        brandName = brand.brandName
        tagline = brand.tagline
    }

    // MARK: - Pièces

    private var rooms: [RoomState] { store.server?.rooms ?? [] }

    private func beginRename(_ room: String) {
        Haptics.selection()
        roomToRename = room
        newRoomName = room
        isRenamingRoom = true
    }

    private func commitRename() async {
        guard let api = store.api, let from = roomToRename else { return }
        let to = newRoomName.trimmed
        do {
            let moved = try await api.renameRoom(from: from, to: to)
            Haptics.success()
            let text = switch moved {
            case 0: "Aucun appareil dans « \(from) »"
            case 1: "1 appareil déplacé vers « \(to) »"
            default: "\(moved) appareils déplacés vers « \(to) »"
            }
            flash(text, ok: moved > 0)
            // La liste des pièces est dérivée des appareils côté serveur : on la
            // relit au lieu de retoucher une copie locale.
            await store.refreshNow()
        } catch {
            Haptics.warning()
            flash(serverMessage(error), ok: false)
        }
    }

    // MARK: - Retour visuel

    private func flash(_ text: String, ok: Bool) {
        withAnimation(.easeOut(duration: 0.18)) {
            notice = ToastMessage(text, ok: ok)
        }
    }

    /// Effacement différé. Piloté par `.task(id:)` : un nouveau message annule
    /// l'attente du précédent, sinon le premier minuteur emporterait le second.
    private func fadeNotice() async {
        guard notice != nil else { return }
        try? await Task.sleep(for: .seconds(2.8))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.18)) { notice = nil }
    }

    /// Les messages du serveur sont déjà en français et destinés à l'utilisateur
    /// final : ils ressortent tels quels, sans préfixe ni reformulation.
    private func serverMessage(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            return apiError.errorDescription ?? "Serveur injoignable"
        }
        return (error as NSError).localizedDescription
    }

    // MARK: - Formatage

    private var connectionLabel: String {
        switch store.connection {
        case .needsSetup: "aucun serveur"
        case .searching: "recherche…"
        case .connected: "connecté"
        case .unreachable: "injoignable"
        }
    }

    private var connectionColor: Color {
        switch store.connection {
        case .needsSetup: Palette.faint
        case .searching: Palette.amber
        case .connected: Palette.green
        case .unreachable: Palette.red
        }
    }

    private static func deviceCount(_ n: Int) -> String {
        n == 1 ? "1 appareil" : "\(n) appareils"
    }

    /// « 192.168.0.191:8099 » : l'IP et le port sont ce que l'utilisateur
    /// reconnaît, le schéma http:// n'apprend rien.
    private static func shortAddress(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}

// MARK: - Guides d'installation

/// Les guides viennent du catalogue du serveur (`src/catalog.js`), pas de l'app :
/// ajouter un type d'appareil côté serveur doit suffire à le documenter ici.
private struct SetupGuidesListView: View {

    private let store = AppStore.shared

    var body: some View {
        Group {
            if store.catalog.isEmpty {
                ContentUnavailableView {
                    Label("Guides indisponibles", systemImage: "book.closed")
                } description: {
                    Text("Le catalogue est servi par le serveur : sans connexion, les guides ne peuvent pas être lus.")
                }
            } else {
                List {
                    Section {
                        ForEach(store.catalog) { type in
                            NavigationLink {
                                SetupGuideDetailView(type: type)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(type.label).foregroundStyle(Palette.text)
                                    if let brands = type.brands, !brands.isEmpty {
                                        Text(brands.joined(separator: " · "))
                                            .font(.footnote)
                                            .foregroundStyle(Palette.faint)
                                            .lineLimit(2)
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    } footer: {
                        Text("Chaque type d’appareil a ses préalables : sans eux, le serveur voit la TV mais ne peut ni lire son volume ni la couper.")
                            .font(.footnote)
                            .foregroundStyle(Palette.faint)
                    }
                    .listRowBackground(Palette.panel)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .navigationTitle("Guides d’installation")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Le catalogue est chargé une fois au démarrage ; s'il manque, c'est
            // que la première tentative a échoué — on retente en arrivant ici.
            if store.catalog.isEmpty { await store.reloadCatalog() }
        }
    }
}

private struct SetupGuideDetailView: View {

    let type: CatalogType

    var body: some View {
        List {
            if let intro = type.setup?.intro, !intro.isEmpty {
                Section {
                    Text(intro)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(Palette.panel)
            }

            if let brands = type.brands, !brands.isEmpty {
                Section {
                    Text(brands.joined(separator: " · "))
                        .foregroundStyle(Palette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    SectionLabel(text: "Compatible")
                }
                .listRowBackground(Palette.panel)
            }

            ForEach(type.setup?.sections ?? []) { section in
                Section {
                    ForEach(Array(section.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .font(Typo.mono(12))
                                .foregroundStyle(Palette.green)
                                .frame(minWidth: 16, alignment: .trailing)
                            Text(Self.styled(step))
                                .foregroundStyle(Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    SectionLabel(text: section.heading)
                }
                .listRowBackground(Palette.panel)
            }

            if (type.setup?.sections ?? []).isEmpty {
                Section {
                    Text("Aucune étape publiée pour ce type d’appareil.")
                        .foregroundStyle(Palette.faint)
                }
                .listRowBackground(Palette.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.bg.ignoresSafeArea())
        .navigationTitle(type.setup?.title ?? type.label)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Les étapes du serveur marquent en gras avec la syntaxe Markdown
    /// (`**Options développeur**`) — la même chaîne alimente l'interface web.
    /// `AttributedString` la rend sans dépendance ; à défaut on affiche le texte
    /// brut, astérisques comprises, plutôt que de perdre l'étape.
    private static func styled(_ step: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: step, options: options)) ?? AttributedString(step)
    }
}

// MARK: - Outillage

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
