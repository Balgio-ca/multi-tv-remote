//  ServerSetupView.swift — premier lancement : trouver le serveur.
//
//  L'app est un client, elle ne pilote rien elle-même. Sans adresse de serveur
//  elle ne peut strictement rien faire, et c'est le seul écran où l'utilisateur
//  peut se retrouver bloqué : il a donc deux chemins vers la même destination —
//  la liste des serveurs trouvés (Bonjour + balayage du sous-réseau) et la
//  saisie manuelle, pour les réseaux qui filtrent le multicast.
//
//  Rien n'est enregistré sans avoir répondu sur /healthz : enregistrer une
//  adresse morte renverrait l'utilisateur sur l'écran « serveur injoignable »
//  sans lui dire que c'est SON adresse qui est fausse.

import SwiftUI

struct ServerSetupView: View {

    @Environment(\.dismiss) private var dismiss

    private let store = AppStore.shared

    @State private var discovery = ServerDiscovery()
    @State private var manualEntry = ""
    /// Adresse en cours de test : sert aussi de verrou, deux sondes
    /// concurrentes pourraient enregistrer deux serveurs différents.
    @State private var testing: URL?
    @State private var failure: String?

    @FocusState private var editingManual: Bool

    /// Port par défaut du serveur (`server/src/config.js`). Sans lui, il
    /// faudrait taper « :8099 » à la main dans la quasi-totalité des cas.
    private static let defaultPort = 8099

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                intro
                foundSection
                manualSection
                if let failure { failureText(failure) }
                if isSheet { closeRow }
            }
            .padding(.horizontal, 16)
            // De quoi passer sous la poignée de glissement quand l'écran est
            // présenté en feuille ; négligeable quand il est la racine.
            .padding(.top, 14)
            .padding(.bottom, 32)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        // Présenté en feuille, cet écran doit garder le fond du produit : le
        // fond système clair trancherait avec le reste de l'app.
        .presentationBackground(Palette.bg)
        // Cet écran n'a pas de bouton « Annuler » en barre : la poignée est ce
        // qui dit qu'on peut le refermer d'un glissement (même règle que la
        // feuille d'appairage, jamais de modale sans sortie visible).
        .presentationDragIndicator(.visible)
        .task { await beginDiscovery() }
        .onDisappear { discovery.stopBonjour() }
        .onAppear {
            // Modifier le port d'un serveur déjà connu est le cas de figure le
            // plus fréquent après un déménagement de machine : on pré-remplit
            // plutôt que de faire retaper l'adresse de mémoire.
            if manualEntry.isEmpty, let url = store.serverURL {
                manualEntry = Self.label(url)
            }
        }
    }

    // MARK: - Pourquoi un serveur local

    private var intro: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Serveur")
            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Les protocoles des téléviseurs (adb, appairage Android TV) ne sortent jamais du réseau local : aucun service en ligne ne peut piloter tes TV, il faut un petit serveur allumé chez toi — NAS, Raspberry Pi ou ordinateur.")
                        .font(Typo.mono(12))
                        .foregroundStyle(Palette.dim)
                        .lineSpacing(3)

                    if let url = store.serverURL {
                        Text("Serveur actuel : \(Self.label(url))")
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.faint)
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: - Serveurs trouvés

    private var foundSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Serveurs trouvés")

            GlassCard {
                VStack(spacing: 0) {
                    if discovery.found.isEmpty {
                        emptyFoundRow
                    } else {
                        ForEach(discovery.found) { server in
                            if server.id != discovery.found.first?.id {
                                Divider().overlay(Palette.line)
                            }
                            foundRow(server)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }

            HStack(spacing: 10) {
                ChipButton(title: discovery.isScanning ? "Recherche…" : "Relancer la recherche") {
                    Task { await beginDiscovery() }
                }
                .disabled(discovery.isScanning)
                .opacity(discovery.isScanning ? 0.6 : 1)

                if discovery.isScanning {
                    ProgressView().tint(Palette.phosphor)
                }
            }
        }
    }

    private var emptyFoundRow: some View {
        HStack(spacing: 12) {
            if discovery.isScanning {
                ProgressView().tint(Palette.phosphor)
            } else {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(Palette.faint)
            }
            Text(discovery.isScanning
                 ? "Recherche sur le réseau local…"
                 : "Aucun serveur trouvé. Saisis son adresse ci-dessous.")
                .font(Typo.mono(12))
                .foregroundStyle(Palette.dim)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 52)
    }

    private func foundRow(_ server: FoundServer) -> some View {
        Button {
            Haptics.selection()
            Task { await save(server.url) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Palette.phosphor)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(Typo.label(15, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(Self.label(server.url))
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if testing == server.url {
                    ProgressView().tint(Palette.phosphor)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                }
            }
            // 52 pt : la ligne entière est la cible, pas seulement le texte.
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(testing != nil)
        .accessibilityLabel(Text(server.name))
        .accessibilityValue(Text(Self.label(server.url)))
        .accessibilityHint(Text("Utiliser ce serveur"))
    }

    // MARK: - Saisie manuelle

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Adresse manuelle")

            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(
                        "",
                        text: $manualEntry,
                        prompt: Text(verbatim: "192.168.0.191:8099")
                    )
                    .font(Typo.mono(15))
                    .foregroundStyle(Palette.text)
                    .tint(Palette.phosphor)
                    // Clavier URL : on accepte aussi bien une IP qu'un nom
                    // d'hôte (« nas.local »), que le serveur annonce en mDNS.
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($editingManual)
                    .onSubmit { Task { await saveManual() } }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Palette.raise.opacity(0.75))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(fieldBorder, lineWidth: 1)
                    }
                    .accessibilityLabel(Text("Adresse du serveur"))

                    Text(manualHint)
                        .font(Typo.mono(11))
                        .foregroundStyle(manualIsInvalid ? Palette.redSoft : Palette.faint)
                        .lineSpacing(2)
                }
                .padding(16)
            }

            HStack(spacing: 10) {
                ChipButton(title: "Tester et enregistrer", isProminent: true) {
                    Task { await saveManual() }
                }
                .disabled(manualURL == nil || testing != nil)
                .opacity(manualURL == nil || testing != nil ? 0.5 : 1)

                if let testing, testing == manualURL {
                    ProgressView().tint(Palette.phosphor)
                }
            }
        }
    }

    private var closeRow: some View {
        ChipButton(title: "Fermer") { dismiss() }
    }

    private func failureText(_ message: String) -> some View {
        // Message d'échec local (le sondage /healthz ne renvoie pas de corps) —
        // les messages venant du serveur, eux, s'affichent tels quels ailleurs.
        Text(message)
            .font(Typo.mono(12))
            .foregroundStyle(Palette.redSoft)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.red.opacity(0.10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.red.opacity(0.35), lineWidth: 1)
            }
    }

    // MARK: - Découverte

    /// Bonjour d'abord (instantané quand il passe), balayage ensuite. Le
    /// balayage est porté par `task` pour être annulé si l'écran se ferme : il
    /// dure plusieurs secondes et n'a plus de destinataire une fois parti.
    private func beginDiscovery() async {
        discovery.startBonjour()
        await discovery.scanSubnet()
    }

    // MARK: - Enregistrement

    private func saveManual() async {
        guard let url = manualURL else { return }
        await save(url)
    }

    private func save(_ url: URL) async {
        guard testing == nil else { return }
        editingManual = false
        failure = nil
        testing = url
        // Même pour un serveur sorti de la découverte : entre la sonde et le
        // tap, le bail DHCP a pu changer d'adresse ou la machine s'endormir.
        let reachable = await APIClient(baseURL: url).health()
        testing = nil

        guard reachable else {
            Haptics.warning()
            failure = "Aucun serveur ne répond sur \(Self.label(url)). Vérifie qu'il est démarré et que le téléphone est sur le même Wi-Fi."
            return
        }

        Haptics.success()
        // Le magasin repart de zéro et relance le sondage : c'est lui qui fait
        // passer la connexion de `needsSetup` à `connected`.
        store.serverURL = url
        dismiss()
    }

    // MARK: - Validation

    /// Vrai uniquement en feuille : sans serveur enregistré, cet écran EST
    /// l'application, il n'y a rien derrière à révéler en le fermant.
    private var isSheet: Bool { store.serverURL != nil }

    private var manualURL: URL? { Self.url(from: manualEntry) }

    private var manualIsInvalid: Bool {
        !manualEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && manualURL == nil
    }

    private var manualHint: String {
        manualIsInvalid
            ? "Adresse incomprise. Attendu : 192.168.0.191:8099 (ou nas.local)."
            : "Le port \(Self.defaultPort) est ajouté si tu ne le précises pas."
    }

    private var fieldBorder: Color {
        if manualIsInvalid { return Palette.red.opacity(0.45) }
        return editingManual ? Palette.phosphor.opacity(0.45) : Palette.glassLine
    }

    /// « 192.168.0.191:8099 », « http://nas.local », « nas.local » → URL propre.
    /// Sans schéma, `URLComponents` rangerait tout dans le chemin et l'hôte
    /// serait vide : on le préfixe avant d'analyser.
    private static func url(from raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        while text.hasSuffix("/") { text.removeLast() }

        let lowered = text.lowercased()
        if !lowered.hasPrefix("http://") && !lowered.hasPrefix("https://") {
            text = "http://" + text
        }

        guard let parsed = URLComponents(string: text),
              let host = parsed.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty
        else { return nil }

        // On reconstruit au lieu de nettoyer : chemin, requête et fragment
        // collés à une adresse copiée depuis un navigateur casseraient toutes
        // les routes de l'API, qui sont construites à partir de la base.
        var clean = URLComponents()
        clean.scheme = parsed.scheme?.lowercased() ?? "http"
        clean.host = host
        clean.port = parsed.port ?? defaultPort
        guard let port = clean.port, (1...65535).contains(port) else { return nil }
        return clean.url
    }

    private static func label(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }
}
