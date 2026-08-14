import SwiftUI

// Saisie du code d'appairage Android TV (protocole Remote v2 : la TV affiche
// six caractères hexadécimaux).
//
// La règle la plus importante de ce fichier n'est pas visuelle : cette feuille
// est TOUJOURS fermable. Côté web, une modale de pairing infermable bloquait
// l'application entière dès qu'un appairage n'aboutissait pas — plus moyen
// d'atteindre les réglages, donc plus moyen de supprimer l'appareil fautif.
// Trois sorties, volontairement redondantes : « Plus tard », le glissement vers
// le bas, et la fermeture automatique quand la TV sort de l'appairage.
//
// Une fois repoussé, l'appareil est mémorisé par AppStore.dismissedPairings :
// la feuille ne se rouvre pas d'elle-même au sondage suivant (2,5 s). Seul le
// bouton « Saisir le code » du bandeau la rappelle.

struct PairingSheet: View {

    let device: DeviceState

    init(device: DeviceState) {
        self.device = device
    }

    @Environment(\.dismiss) private var dismiss

    // Singleton plutôt qu'`@Environment(AppStore.self)` : cette feuille est
    // présentée depuis plusieurs endroits (ouverture automatique, bandeau
    // d'appareil, guide). Une injection oubliée par l'un d'eux ferait planter
    // l'écran au lieu d'afficher le code à saisir — trop cher pour un confort
    // d'écriture. L'observation fonctionne de la même façon : SwiftUI suit les
    // propriétés @Observable lues dans `body`, quelle que soit leur origine.
    private var store: AppStore { AppStore.shared }

    @State private var code = ""
    @State private var busy = false
    @State private var sent = false
    /// Refus du serveur, en français, affiché **tel quel**.
    @State private var refusal: String?
    /// Sortie déjà traitée (validée ou repoussée explicitement) : empêche
    /// `onDisappear` de repousser une seconde fois.
    @State private var handled = false
    @State private var showsGuide = false
    @FocusState private var focused: Bool

    private static let codeLength = 6

    // MARK: - Corps

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                codeField
                status
                guideLink
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Le clavier ne doit pas se refermer sur un glissement de lecture :
        // l'utilisateur lit le code sur la TV, pas sur le téléphone.
        .scrollDismissesKeyboard(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .background(Palette.bg)
        // Détente unique et pleine hauteur : à mi-hauteur, le clavier
        // recouvrirait la quasi-totalité de la feuille — le champ de saisie se
        // retrouverait sous les touches.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .task {
            // Sans ce délai, la mise au point est avalée par l'animation de
            // présentation et le clavier ne monte pas.
            try? await Task.sleep(for: .milliseconds(350))
            focused = true
        }
        .onChange(of: code) { _, entered in
            code = Self.normalized(entered)
            if refusal != nil { refusal = nil }
        }
        .onChange(of: pairingNow) { _, stillPairing in
            // La TV a accepté le code (ou le pilote a abandonné) : il n'y a
            // plus rien à saisir, on rend la main sans rien demander.
            guard !stillPairing else { return }
            handled = true
            dismiss()
        }
        .onDisappear {
            // Fermeture par glissement : c'est un « Plus tard » implicite.
            // Sans ça, la feuille reviendrait au sondage suivant et
            // l'utilisateur tournerait en rond.
            guard !handled, pairingNow else { return }
            store.dismissPairing(device.id)
        }
        .sheet(isPresented: $showsGuide) {
            SetupGuideSheet(typeID: device.type)
        }
    }

    // MARK: - Entête

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Appairage")

            Text(device.name)
                .font(Typo.label(24, weight: .bold))
                .tracking(Typo.tracking(24, em: 0.02))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
                .minimumScaleFactor(0.75)

            if !device.host.isEmpty {
                Text(device.host)
                    .font(Typo.mono(12))
                    .foregroundStyle(Palette.faint)
            }

            Text("Un code à 6 caractères (chiffres et lettres A–F) s’affiche sur l’écran de la TV. Saisis-le ci-dessous.")
                .font(.system(size: 15))
                .foregroundStyle(Palette.dim)
                .lineSpacing(3)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Champ

    /// Le champ est la seule surface floutée de la feuille : c'est l'objet qui
    /// flotte au-dessus du contenu et le seul qui réponde au doigt, donc le
    /// seul à mériter le coût d'une couche de verre.
    private var codeField: some View {
        GlassEffectContainer {
            TextField("", text: $code, prompt: Text(verbatim: "A1B2C3"))
                .textFieldStyle(.plain)
                .font(Typo.mono(34))
                .tracking(Typo.tracking(34, em: 0.12))
                .foregroundStyle(Palette.phosphor)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                // `asciiCapable` : le code est hexadécimal, un clavier
                // numérique cacherait les lettres A à F.
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focused)
                .onSubmit { Task { await submit() } }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 76)
                .glassEffect(
                    .regular.tint(fieldTint).interactive(),
                    in: .rect(cornerRadius: 22)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(fieldBorder, lineWidth: 1)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { focused = true }
        .accessibilityLabel(Text("Code d’appairage"))
        .accessibilityHint(Text("Six caractères, chiffres 0 à 9 et lettres A à F"))
    }

    private var fieldTint: Color {
        refusal == nil ? Palette.green.opacity(0.10) : Palette.red.opacity(0.12)
    }

    private var fieldBorder: Color {
        if refusal != nil { return Palette.red.opacity(0.55) }
        return focused ? Palette.green.opacity(0.45) : Palette.glassLine
    }

    // MARK: - Ligne d'état

    /// Hauteur réservée : le message de refus ne doit pas faire sauter le champ
    /// et les boutons au moment où l'utilisateur vise « Valider ».
    private var status: some View {
        Group {
            if let refusal {
                // Message du serveur : déjà rédigé en français pour
                // l'utilisateur final, affiché sans reformulation.
                Text(refusal)
                    .foregroundStyle(Palette.redSoft)
            } else if sent {
                Text("Code envoyé — la TV confirme dans un instant.")
                    .foregroundStyle(Palette.phosphor)
            } else {
                Text("6 caractères : chiffres 0-9 et lettres A à F.")
                    .foregroundStyle(Palette.faint)
            }
        }
        .font(Typo.mono(12))
        .lineSpacing(2)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
    }

    // MARK: - Renvoi vers le guide

    private var guideLink: some View {
        Button {
            Haptics.selection()
            showsGuide = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "book")
                Text("Aucun code sur la TV ? Ouvrir le guide")
            }
            .font(Typo.label(14, weight: .semibold))
            .foregroundStyle(Palette.dim)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Barre d'actions (zone du pouce)

    private var actions: some View {
        HStack(spacing: 12) {
            ChipButton(title: "Plus tard") { later() }

            ChipButton(
                title: busy ? "Envoi…" : "Valider",
                tint: Palette.green,
                isProminent: true
            ) {
                Task { await submit() }
            }
            .disabled(!isValid || busy)
            .opacity(!isValid || busy ? 0.45 : 1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(alignment: .top) {
            // Pas de verre ici : la barre est collée au fond de la feuille,
            // une couche de flou de plus ne se verrait pas et se paierait.
            Palette.bg
                .overlay(alignment: .top) { Palette.line.frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - Logique

    private var isValid: Bool { code.count == Self.codeLength }

    /// L'appareil réclame-t-il encore un code ? Lu dans l'état serveur, jamais
    /// déduit localement : le pilote peut abandonner l'appairage de son côté
    /// (délai dépassé) sans que l'app ne fasse rien.
    private var pairingNow: Bool {
        store.server?.devices.first { $0.id == device.id }?.pairing ?? false
    }

    private func submit() async {
        guard isValid, !busy else { return }
        busy = true
        refusal = nil
        // `sendPIN` valide, envoie, joue le retour haptique et rafraîchit
        // l'état : rien de tout ça n'est refait ici.
        let accepted = await store.sendPIN(device.id, code)
        busy = false
        if accepted {
            sent = true
            code = ""
            focused = false
        } else {
            sent = false
            // Le message d'échec vient du serveur et AppStore vient de le poser
            // dans le toast — lequel est masqué par cette feuille. On le reprend
            // ici, tel quel : c'est la seule façon pour l'utilisateur de savoir
            // pourquoi son code a été refusé.
            refusal = store.toast?.text ?? "Code refusé"
        }
    }

    private func later() {
        handled = true
        store.dismissPairing(device.id)
        dismiss()
    }

    /// Majuscules, hexadécimal seul, six caractères au plus. Filtrer à la
    /// frappe évite d'envoyer un code que le serveur rejettera (400) alors que
    /// l'utilisateur est en train de le lire sur la TV et l'aura oublié au
    /// moment où l'erreur revient.
    private static func normalized(_ raw: String) -> String {
        String(raw.uppercased().filter { $0.isASCII && $0.isHexDigit }.prefix(codeLength))
    }
}
