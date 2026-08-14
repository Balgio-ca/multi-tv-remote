import SwiftUI

// Grille de scènes — partagée par la rangée de la pièce courante et par celle
// de « toute la maison ».
//
// Pourquoi une vue à part : les deux rangées ne diffèrent que par leur nombre
// de colonnes, et l'animation de déclenchement doit être RIGOUREUSEMENT la
// même des deux côtés. C'est elle qui dit « c'est parti » pendant la seconde où
// le serveur, lui, parle encore en adb à trois TV.
//
// Le déclenchement est sans confirmation : couper le son de toutes les TV sauf
// celle du match est L'action du produit, la faire passer par une alerte la
// rendrait plus lente que d'attraper la télécommande d'origine. Le prix de ce
// choix est un retour immédiat et non ambigu — puisque rien ne prévient avant,
// tout doit se voir et se sentir après.

struct ScenesGrid: View {

    let scenes: [SceneItem]
    /// 3 colonnes comme la PWA. La rangée « toute la maison » passe à 2.
    var columns: Int
    /// Scène affichée « en cours ». `nil` = aucune tuile allumée : préférable à
    /// une teinte qui mentirait sur l'état réel des TV.
    var liveSceneID: String?
    let fire: (SceneItem) -> Void

    init(
        scenes: [SceneItem],
        columns: Int = 3,
        liveSceneID: String? = nil,
        fire: @escaping (SceneItem) -> Void
    ) {
        self.scenes = scenes
        self.columns = columns
        self.liveSceneID = liveSceneID
        self.fire = fire
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Tuile en cours d'enfoncement, et jeton qui identifie CET enfoncement-là.
    @State private var firing: String?
    @State private var firingToken = UUID()

    private static let gap: CGFloat = 8
    /// Assez long pour être vu quand le doigt part aussitôt, assez court pour ne
    /// pas retarder un second appui (Switch s'enchaîne souvent deux fois).
    private static let sinkDelay: Duration = .milliseconds(220)

    var body: some View {
        LazyVGrid(columns: layout, alignment: .center, spacing: Self.gap) {
            ForEach(scenes) { scene in
                SceneTile(scene: scene, isLive: scene.id == liveSceneID) {
                    trigger(scene)
                }
                // Enfoncement de confirmation : `transform` + `opacity`
                // uniquement, jamais de flou ni de géométrie animée — même
                // budget que la PWA, et c'est ce qui garde le geste fluide
                // quand huit tuiles sont à l'écran.
                .scaleEffect(isSunk(scene) ? 0.94 : 1)
                .opacity(isSunk(scene) ? 0.86 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.62), value: firing)
            }
        }
    }

    private var layout: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: max(1, columns))
    }

    /// Mouvement désactivé = pas d'enfoncement : le retour haptique et le toast
    /// portent déjà l'information, l'animation n'est qu'un confort.
    private func isSunk(_ scene: SceneItem) -> Bool {
        firing == scene.id && !reduceMotion
    }

    /// L'appel réseau part AVANT l'animation : ce sont des millisecondes, mais
    /// elles sont toutes du côté de la TV plutôt que du côté de l'écran.
    ///
    /// Aucun `Haptics` ici : `SceneTile` en émet un au toucher (avant même la
    /// requête) et `AppStore.fire` en émet un second en cas d'échec partiel. Un
    /// troisième rendrait le geste illisible sous le doigt.
    private func trigger(_ scene: SceneItem) {
        fire(scene)
        let token = UUID()
        firingToken = token
        firing = scene.id
        Task {
            try? await Task.sleep(for: Self.sinkDelay)
            // Un nouvel appui pendant l'enfoncement a repris la main : le
            // relâchement d'un appui périmé couperait son animation.
            guard firingToken == token else { return }
            firing = nil
        }
    }
}

#Preview {
    ScenesGrid(
        scenes: [
            SceneItem(id: "solo:dev_a", label: "Shield", sub: "solo audio", kind: "solo", room: "Man Cave", deviceId: "dev_a", custom: nil),
            SceneItem(id: "solo:dev_b", label: "Fire TV", sub: "solo audio", kind: "solo", room: "Man Cave", deviceId: "dev_b", custom: nil),
            SceneItem(id: "switch:Man Cave", label: "Switch", sub: "bascule le solo", kind: "switch", room: "Man Cave", deviceId: nil, custom: nil),
            SceneItem(id: "silence:Man Cave", label: "Silence", sub: "tout muet", kind: "silence", room: "Man Cave", deviceId: nil, custom: nil),
            SceneItem(id: "pause:Man Cave", label: "Pause", sub: "les deux", kind: "pause", room: "Man Cave", deviceId: nil, custom: nil),
            SceneItem(id: "off:Man Cave", label: "Extinction", sub: "veille de la pièce", kind: "off", room: "Man Cave", deviceId: nil, custom: nil),
        ],
        liveSceneID: "solo:dev_a"
    ) { _ in }
    .padding(14)
    .frame(maxHeight: .infinity)
    .background(Palette.bg)
}
