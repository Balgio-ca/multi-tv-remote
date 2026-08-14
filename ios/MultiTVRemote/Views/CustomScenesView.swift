import SwiftUI

// Liste des scènes personnalisées : création, modification, suppression.
//
// Cet écran ne connaît rien des règles du serveur. Il liste ce que
// `/api/scenes/custom` renvoie, ouvre l'éditeur et relaie les refus TELS QUELS.
//
// Deux détails hérités du produit :
//
// - Suppression en deux temps. Une scène retirée disparaît d'un coup de tous
//   les écrans (les tuiles viennent de /api/state) et rien ne permet de
//   l'annuler : le second appui n'est pas une politesse, c'est le seul filet.
//
// - Les erreurs s'affichent ICI et pas dans le toast de l'app : cet écran est
//   présenté au-dessus du contenu principal, il recouvrirait le toast.

struct CustomScenesView: View {

    private let store: AppStore

    @State private var editor: EditorTarget?
    @State private var pendingDelete: String?
    @State private var failure: String?

    init(store: AppStore = .shared) {
        self.store = store
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let failure {
                    banner(failure)
                }

                if store.customScenes.isEmpty {
                    emptyState
                } else {
                    ForEach(store.customScenes) { scene in
                        row(scene)
                    }
                }

                Text("Les scènes personnalisées rejoignent les boutons de scène de leur pièce.")
                    .font(Typo.mono(10))
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .background(Palette.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { newSceneBar }
        .navigationTitle("Scènes personnalisées")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // La liste complète (avec les actions) n'est pas dans /api/state :
            // elle a sa propre route, relue à chaque ouverture de l'écran.
            await store.reloadCustomScenes()
        }
        .sheet(item: $editor) { target in
            SceneEditorView(scene: target.scene, store: store) {
                pendingDelete = nil
                failure = nil
            }
        }
    }

    // MARK: - Barre d'action

    /// La création est l'action de cet écran : elle vit en bas, dans la zone du
    /// pouce, et pas dans la barre de navigation qu'on atteint mal d'une main.
    /// C'est aussi la seule surface floutée de l'écran — le titre est déjà porté
    /// par la barre de navigation du système (budget de flou, ARCHITECTURE.md).
    private var newSceneBar: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                Text(countText)
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                ChipButton(title: "Nouvelle scène", tint: Palette.custom, isProminent: true) {
                    failure = nil
                    editor = EditorTarget(scene: nil)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var countText: String {
        let count = store.customScenes.count
        return switch count {
        case 0: "aucune pour l'instant"
        case 1: "1 scène"
        default: "\(count) scènes"
        }
    }

    // MARK: - Liste

    private func row(_ scene: CustomScene) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(scene.label)
                        .font(Typo.label(18, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Text(actionCount(scene))
                        .font(Typo.mono(10))
                        .foregroundStyle(Palette.custom)
                        .lineLimit(1)
                }

                Text(summary(scene))
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if pendingDelete == scene.id {
                    confirmDelete(scene)
                } else {
                    HStack(spacing: 8) {
                        ChipButton(title: "Modifier", tint: Palette.custom) {
                            failure = nil
                            editor = EditorTarget(scene: scene)
                        }
                        Spacer(minLength: 8)
                        // Pas de vibration supplémentaire : `ChipButton` en émet
                        // déjà une, et deux d'affilée se confondent.
                        ChipButton(title: "Supprimer", tint: Palette.red) {
                            pendingDelete = scene.id
                        }
                    }
                }
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
    }

    private func confirmDelete(_ scene: CustomScene) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Supprimer « \(scene.label) » ? Elle disparaîtra de tous les écrans.")
                .font(Typo.mono(11))
                .foregroundStyle(Palette.redSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ChipButton(title: "Annuler") { pendingDelete = nil }
                Spacer(minLength: 8)
                ChipButton(title: "Confirmer", tint: Palette.red, isProminent: true) {
                    Task { await delete(scene) }
                }
            }
        }
    }

    private var emptyState: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Aucune scène personnalisée")
                    .font(Typo.label(16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text("Exemple : « Match » = son sur la grande TV, veille sur les autres.")
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }

    private func banner(_ text: String) -> some View {
        Text(text)
            .font(Typo.mono(12))
            .foregroundStyle(Palette.redSoft)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.red.opacity(0.12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Palette.red.opacity(0.35), lineWidth: 1)
                    }
            }
            .accessibilityAddTraits(.isStaticText)
    }

    // MARK: - Résumé d'une scène

    private func actionCount(_ scene: CustomScene) -> String {
        scene.actions.count <= 1 ? "\(scene.actions.count) action" : "\(scene.actions.count) actions"
    }

    /// Pièce puis appareils concernés, dans l'ordre d'exécution et sans
    /// doublon : la ligne doit tenir sur un téléphone tout en disant qui bouge.
    private func summary(_ scene: CustomScene) -> String {
        let devices = store.server?.devices ?? []
        var seen = Set<String>()
        let names = scene.actions.compactMap { action -> String? in
            guard seen.insert(action.deviceId).inserted else { return nil }
            return devices.first { $0.id == action.deviceId }?.name ?? "appareil retiré"
        }
        let room = scene.room ?? "toutes les pièces"
        return names.isEmpty ? room : "\(room) · \(names.joined(separator: ", "))"
    }

    // MARK: - Suppression

    private func delete(_ scene: CustomScene) async {
        guard let api = store.api else {
            Haptics.warning()
            failure = "Aucun serveur configuré."
            return
        }
        do {
            try await api.deleteScene(id: scene.id)
            Haptics.success()
            pendingDelete = nil
            failure = nil
            await store.reloadCustomScenes()
            // Les tuiles de scène viennent de /api/state : sans relecture, la
            // scène supprimée resterait tapable jusqu'au prochain sondage.
            await store.refreshNow()
        } catch {
            Haptics.warning()
            pendingDelete = nil
            failure = SceneEditorView.userMessage(error)
        }
    }
}

// MARK: - Cible de l'éditeur

/// `nil` = création. L'identifiant sert de clé de présentation : réutiliser la
/// même feuille pour deux scènes différentes garderait l'état de la première.
private struct EditorTarget: Identifiable {
    let scene: CustomScene?
    var id: String { scene?.id ?? "nouvelle" }

    init(scene: CustomScene?) {
        self.scene = scene
    }
}
