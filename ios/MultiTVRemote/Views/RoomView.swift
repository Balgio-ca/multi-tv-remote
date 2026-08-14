import SwiftUI

// Écran principal : une pièce, ses scènes, ses appareils.
//
// L'ordre de lecture est délibéré — scènes d'abord, bandeaux ensuite. Le geste
// courant (« tout muet sauf la TV du match ») est une scène ; les bandeaux ne
// servent qu'aux réglages fins, une fois la bonne TV au son. La grille reste
// donc en haut, atteignable sans défiler, et les bandeaux glissent dessous.
//
// Rien n'est décidé localement : la tuile allumée, les contrôles présents et
// les erreurs affichées viennent tous de /api/state et des réponses de scène.
// Le serveur est la vérité (mute en boucle fermée, cf. server/CLAUDE.md).

struct RoomView: View {

    /// Pièce imposée par l'appelant. `nil` (cas courant) = on suit la pièce
    /// active du magasin, celle que choisit la barre de pièces.
    private let pinnedRoom: RoomState?
    private let store = AppStore.shared

    init() {
        pinnedRoom = nil
    }

    init(room: RoomState) {
        pinnedRoom = room
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 14)
                .padding(.top, 4)
                // La barre de pièces et le toast FLOTTENT au-dessus du contenu :
                // sans cette réserve, le dernier bandeau finit sous le verre et
                // devient intappable.
                .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        // `start()` est idempotent : le rappeler ici garantit que la pièce
        // affichée est sondée, même si l'écran est présenté hors du chemin
        // habituel (retour d'une feuille, restauration d'état).
        .onAppear { store.start() }
    }

    // MARK: - Composition

    @ViewBuilder
    private var content: some View {
        if let room = room, !room.devices.isEmpty {
            VStack(alignment: .leading, spacing: 22) {
                sceneSection(for: room)
                if !globalScenes.isEmpty { houseSection }
                stripSection(for: room)
            }
            // Changer de pièce doit repartir du haut : conserver le défilement
            // d'une autre pièce cacherait ses scènes, c'est-à-dire l'essentiel.
            .id(room.name)
        } else {
            emptyRoom
        }
    }

    private func sceneSection(for room: RoomState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: sceneHeading(for: room))
            ScenesGrid(
                scenes: scenes(for: room),
                liveSceneID: liveSceneID(in: room),
                fire: fire
            )
        }
    }

    private var houseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Toute la maison")
            // Deux colonnes : ces scènes frappent toutes les pièces d'un coup.
            // Une tuile plus large les sépare visuellement des scènes locales —
            // on ne coupe pas le son de la maison entière par erreur de doigt.
            ScenesGrid(scenes: globalScenes, columns: 2, fire: fire)
        }
    }

    private func stripSection(for room: RoomState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Canaux")
            // Le bandeau se pilote par les capacités déclarées du pilote : c'est
            // lui qui décide quels contrôles existent, jamais cet écran.
            ForEach(room.devices) { device in
                DeviceStripView(device: device)
            }
        }
    }

    private var emptyRoom: some View {
        VStack(spacing: 10) {
            Text("Aucun appareil")
                .font(Typo.label(19, weight: .semibold))
                .tracking(Typo.tracking(19, em: 0.06))
                .textCase(.uppercase)
                .foregroundStyle(Palette.text)

            Text("Ajoute tes TV pour commencer.\nLe scan réseau les trouve automatiquement.")
                .font(Typo.mono(12))
                .foregroundStyle(Palette.dim)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Pièce affichée

    private var rooms: [RoomState] {
        store.server?.rooms ?? []
    }

    /// La pièce active peut être en retard d'un sondage (registre modifié dans
    /// les réglages) : on retombe sur la première plutôt que de vider l'écran.
    private var room: RoomState? {
        if let pinnedRoom { return pinnedRoom }
        if let name = store.activeRoom, let match = rooms.first(where: { $0.name == name }) {
            return match
        }
        return rooms.first
    }

    /// Le nom de la pièce n'est rappelé que s'il y en a plusieurs : sur une
    /// installation mono-pièce, il n'apporte rien et vole de la hauteur.
    private func sceneHeading(for room: RoomState) -> String {
        rooms.count > 1 ? "Scènes · \(room.name)" : "Scènes"
    }

    // MARK: - Répartition des scènes

    private var allScenes: [SceneItem] {
        store.server?.scenes ?? []
    }

    /// Scènes de la pièce, dans l'ordre du serveur.
    ///
    /// PIÈGE (régression déjà corrigée côté web, à ne pas réintroduire) : avec
    /// une seule pièce, la rangée « toute la maison » n'existe pas. Les scènes
    /// sans pièce — typiquement les scènes personnalisées enregistrées sans
    /// pièce — n'auraient alors AUCUN endroit où s'afficher. On les rapatrie
    /// ici, ce qui est aussi la seule lecture sensée : une seule pièce, donc
    /// « partout » et « ici » désignent la même chose.
    private func scenes(for room: RoomState) -> [SceneItem] {
        let single = rooms.count <= 1
        return allScenes.filter { $0.room == room.name || (single && $0.room == nil) }
    }

    private var globalScenes: [SceneItem] {
        guard rooms.count > 1 else { return [] }
        return allScenes.filter { $0.room == nil }
    }

    /// Tuile solo « en cours » = un seul appareil non muet dans la pièce, ce que
    /// produit exactement une scène solo. À deux appareils au son (ou zéro),
    /// rien ne s'allume : mieux vaut n'affirmer aucun état qu'en afficher un
    /// faux, surtout sur l'écran qui sert à vérifier qui parle.
    private func liveSceneID(in room: RoomState) -> String? {
        let sounding = room.devices.filter { !$0.muted }
        guard sounding.count == 1, let only = sounding.first else { return nil }
        return "solo:\(only.id)"
    }

    // MARK: - Déclenchement

    /// Aucune confirmation, aucune attente : la scène part au toucher.
    ///
    /// L'exécution est best-effort côté serveur (200 + `errors[]`) — une TV
    /// hors ligne n'annule jamais les autres. `AppStore.fire` remonte ces
    /// erreurs appareil par appareil dans le toast, avec le message du pilote
    /// tel quel : il est déjà rédigé en français pour l'utilisateur final.
    private func fire(_ scene: SceneItem) {
        Task { await store.fire(scene) }
    }
}
