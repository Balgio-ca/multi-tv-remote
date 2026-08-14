import SwiftUI

// Guide d'installation d'un type d'appareil, servi par /api/catalog.
//
// Ce n'est pas un écran d'aide de politesse : c'est lui qui explique comment
// activer le débogage réseau. Sans débogage, le serveur perd le volume réel et
// le mute retombe en mode « intent » — deviné, donc faux tôt ou tard. Un
// utilisateur qui abandonne la lecture de ce guide est un utilisateur dont les
// solos s'inverseront. D'où le parti pris typographique : prose (jamais du
// condensé), 16 pt, interligne généreux, étapes numérotées, et les libellés de
// menu de la TV mis en évidence pour qu'on les retrouve à l'écran d'en face.
//
// Le contenu vient du serveur en Markdown restreint (**gras** dans les étapes)
// et n'est jamais réécrit ici.

struct SetupGuideSheet: View {

    private let typeID: String
    /// Fiche passée par l'appelant : sert de repli si le catalogue n'est pas
    /// (encore) chargé.
    private let provided: CatalogType?

    init(type: CatalogType) {
        typeID = type.id
        provided = type
    }

    init(typeID: String) {
        self.typeID = typeID
        provided = nil
    }

    @Environment(\.dismiss) private var dismiss

    // Même choix que PairingSheet : singleton, pour qu'un guide ouvert depuis
    // n'importe quel écran fonctionne sans injection préalable.
    private var store: AppStore { AppStore.shared }

    @State private var reloading = false

    // MARK: - Corps

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let type {
                    intro(type)
                    brands(type)
                    sections(type)
                } else {
                    unavailable
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .background(Palette.bg)
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .task {
            // Le guide peut être demandé avant que le catalogue soit arrivé
            // (premier lancement, réseau lent) : on retente une fois plutôt
            // que d'afficher un écran vide définitif.
            guard type == nil, !reloading else { return }
            reloading = true
            await store.reloadCatalog()
            reloading = false
        }
    }

    // MARK: - Entête flottant

    /// Le titre reste visible pendant qu'on fait défiler : on lit ce guide en
    /// alternant avec l'écran de la TV, et perdre le nom du type en cours de
    /// route oblige à remonter. Il flotte au-dessus du contenu, donc il a droit
    /// au verre — c'est la seule surface floutée de cette feuille.
    private var header: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: 3) {
                SectionLabel(text: "Guide d’installation")

                Text(title)
                    .font(Typo.label(21, weight: .bold))
                    .tracking(Typo.tracking(21, em: 0.02))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .glassEffect(
                .regular.tint(Palette.panel.opacity(0.45)),
                in: .rect(cornerRadius: 20)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Palette.glassLine, lineWidth: 1)
            }
        }
        .padding(.horizontal, 12)
        // Assez bas pour passer sous l'indicateur de glissement de la feuille :
        // le verre de l'entête ne doit pas venir mordre dessus.
        .padding(.top, 18)
        .padding(.bottom, 10)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Sections de contenu

    @ViewBuilder
    private func intro(_ type: CatalogType) -> some View {
        if let text = type.setup?.intro, !text.isEmpty {
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(Palette.dim)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 2)
        }
    }

    @ViewBuilder
    private func brands(_ type: CatalogType) -> some View {
        if let list = type.brands, !list.isEmpty {
            GlassCard(cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Marques compatibles")
                    // Séparateur « · » plutôt que des pastilles : la liste
                    // dépasse la dizaine d'entrées et doit rester lisible avec
                    // les grandes tailles de texte.
                    Text(list.joined(separator: " · "))
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.text)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private func sections(_ type: CatalogType) -> some View {
        let list = type.setup?.sections ?? []
        if list.isEmpty {
            Text("Le serveur ne publie aucune étape pour ce type d’appareil.")
                .font(.system(size: 15))
                .foregroundStyle(Palette.faint)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(list) { section in
                GuideSectionCard(section: section)
            }
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(reloading ? "Chargement du guide…" : "Guide indisponible pour ce type d’appareil.")
                .font(.system(size: 16))
                .foregroundStyle(Palette.dim)

            if !reloading {
                Text(verbatim: typeID)
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.faint)

                ChipButton(title: "Réessayer") {
                    Task {
                        reloading = true
                        await store.reloadCatalog()
                        reloading = false
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
    }

    // MARK: - Pied

    private var footer: some View {
        ChipButton(title: "Fermer") {
            dismiss()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(alignment: .top) {
            Palette.bg
                .overlay(alignment: .top) { Palette.line.frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - Résolution du type

    /// Le catalogue du magasin prime sur la fiche reçue : si le serveur a été
    /// mis à jour depuis l'ouverture de l'écran appelant, c'est sa version du
    /// guide qui compte.
    private var type: CatalogType? {
        store.catalog.first { $0.id == typeID } ?? provided
    }

    private var title: String {
        guard let type else { return "Guide" }
        let heading = type.setup?.title ?? ""
        return heading.isEmpty ? type.label : heading
    }
}

// MARK: - Une section, ses étapes numérotées

private struct GuideSectionCard: View {
    let section: SetupSection

    var body: some View {
        GlassCard(cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Text(section.heading)
                    .font(Typo.label(17, weight: .bold))
                    .tracking(Typo.tracking(17, em: 0.03))
                    .foregroundStyle(Palette.phosphor)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(section.steps.enumerated()), id: \.offset) { index, step in
                        GuideStepRow(number: index + 1, step: step)
                    }
                }
            }
            .padding(16)
        }
    }
}

private struct GuideStepRow: View {
    let number: Int
    let step: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(Typo.mono(12))
                .monospacedDigit()
                .foregroundStyle(Palette.phosphor)
                .frame(width: 26, height: 26)
                .background {
                    Circle()
                        .fill(Palette.raise.opacity(0.9))
                        .overlay { Circle().strokeBorder(Palette.glassLine, lineWidth: 1) }
                }
                // La pastille est un chiffre centré, pas une ligne de texte :
                // sans cet alignement elle glisse sous la première ligne dès
                // que l'étape tient sur deux lignes.
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 8 }

            Text(Self.styled(step))
                // Prose : police système normale. Le condensé de `Typo.label`
                // est fait pour des libellés de façade, pas pour un mode
                // d'emploi qu'on lit debout devant sa TV.
                .font(.system(size: 16))
                .foregroundStyle(Palette.text)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Étape \(number)"))
        .accessibilityValue(Text(Self.plain(step)))
    }

    /// Le serveur marque en `**gras**` les libellés exacts des menus de la TV
    /// (« **Options pour les développeurs** »). Ce sont les seuls mots que
    /// l'utilisateur doit retrouver sur l'autre écran : on les met en gras ET
    /// en phosphore, pour qu'ils se repèrent sans lire la phrase.
    static func styled(_ step: String) -> AttributedString {
        guard var text = try? AttributedString(
            markdown: step,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            // Repli : afficher les astérisques serait pire que perdre le gras.
            return AttributedString(plain(step))
        }
        // Les plages sont collectées avant modification : muter la chaîne
        // pendant qu'on parcourt ses `runs` invaliderait l'itération.
        let strong = text.runs
            .filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
            .map(\.range)
        for range in strong {
            text[range].font = .system(size: 16, weight: .bold)
            text[range].foregroundColor = Palette.phosphor
        }
        return text
    }

    /// Version sans balise, pour VoiceOver : « deux astérisques » lus à voix
    /// haute au milieu d'une consigne la rendent incompréhensible.
    static func plain(_ step: String) -> String {
        step.replacingOccurrences(of: "**", with: "")
    }
}
