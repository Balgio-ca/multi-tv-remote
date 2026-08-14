//  MultiTVRemoteApp.swift — point d'entrée.
//
//  Le sondage de /api/state est branché sur le cycle de vie de l'app, pas sur
//  l'apparition d'un écran : un téléphone posé écran éteint réveillerait sinon
//  la radio Wi-Fi toutes les 2,5 s pour un état que personne ne regarde. Le
//  serveur, lui, ne se soucie pas de savoir qui l'interroge — c'est donc bien
//  au client de se taire.

import SwiftUI

@main
struct MultiTVRemoteApp: App {

    @Environment(\.scenePhase) private var scenePhase

    // Instance unique du contrat : les écrans montés hors de RootView
    // (feuilles, aperçus) la retrouvent par `AppStore.shared`, et l'injection
    // dans l'environnement évite à ceux qui la déclarent en `@Environment` de
    // dépendre de l'ordre de construction.
    @State private var store = AppStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                // L'identité est sombre par construction (un rack de salon se
                // regarde dans le noir) : il n'y a pas de variante claire à
                // maintenir, et les feuilles système doivent suivre.
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .active:
                        store.start()
                    default:
                        // `.inactive` compte autant que `.background` : centre
                        // de contrôle ouvert, appel entrant, sélecteur d'apps —
                        // l'écran n'est plus lisible, la sonde n'a plus de
                        // destinataire. `start()` est idempotent, le retour au
                        // premier plan reprend la cadence normale.
                        store.stop()
                    }
                }
        }
    }
}
