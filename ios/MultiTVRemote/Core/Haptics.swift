// Retour haptique — porte d'entrée unique pour toute l'app.
//
// Les générateurs sont conservés d'un appui à l'autre : en recréer un à chaque
// appel rallume le moteur Taptic à froid et le retour arrive après le doigt.
// On « prépare » juste après chaque déclenchement parce qu'on télécommande une
// TV : l'utilisateur enchaîne volume et pavé directionnel dans la seconde.

import UIKit

enum Haptics {

    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    private static let notice = UINotificationFeedbackGenerator()
    private static let picker = UISelectionFeedbackGenerator()

    /// Action standard : une touche part vers le serveur.
    static func tap() {
        impact.impactOccurred()
        impact.prepare()
    }

    /// Le serveur a confirmé (scène sans erreur, adb connecté, PIN accepté).
    static func success() {
        notice.notificationOccurred(.success)
        notice.prepare()
    }

    /// Refus ou échec partiel : jamais un son, jamais une alerte modale — la
    /// télécommande sert souvent dans le noir, la vibration porte l'information.
    static func warning() {
        notice.notificationOccurred(.warning)
        notice.prepare()
    }

    /// Changement de sélection (pièce, appareil, option d'une liste).
    static func selection() {
        picker.selectionChanged()
        picker.prepare()
    }
}
