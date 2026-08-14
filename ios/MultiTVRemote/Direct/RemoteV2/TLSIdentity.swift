// Fabrique de l'identité TLS cliente du mode direct.
//
// Un seul certificat pour toutes les TV : c'est la clé publique qu'elles
// mémorisent au moment de l'appairage. Le premier appel le crée, tous les
// suivants relisent celui du trousseau — y compris après une réinstallation
// depuis une sauvegarde, puisque le trousseau survit à l'app.
//
// Acteur, et non simple enum de fonctions statiques : la génération d'une clé
// RSA-2048 coûte quelques centaines de millisecondes. Sur le MainActor elle
// figerait l'interface pendant l'appairage — exactement le moment où
// l'utilisateur lit un code à l'écran de sa TV. L'acteur garantit aussi qu'un
// appui répété ne lance pas deux générations concurrentes qui se disputeraient
// le trousseau.
//
// Aucun import d'interface : ce fichier reste compilable seul.

import Foundation
import Security

actor TLSIdentity {

    /// `nonisolated` : l'instance partagée s'atteint depuis n'importe quel
    /// contexte, ce sont ses méthodes qui sérialisent les accès.
    nonisolated static let shared = TLSIdentity()

    /// Libellé du trousseau. **Ne jamais le changer.** Il sert de clé de
    /// recherche : le modifier reviendrait à égarer le certificat existant et
    /// obligerait à ré-appairer toutes les TV, sans aucun message d'erreur —
    /// l'app croirait simplement n'avoir jamais été appairée.
    nonisolated static let keychainLabel = "ca.balgio.multitvremote.remotev2.identity"

    /// Étiquette applicative de la clé privée. Même règle : figée à vie.
    nonisolated static let keyTag = "ca.balgio.multitvremote.remotev2.key"

    /// Nom commun inscrit dans le certificat. Certaines TV l'affichent dans
    /// leur liste d'appareils appairés : il doit rester reconnaissable.
    nonisolated static let commonName = "Multi TV Remote"

    /// Le trousseau est la source de vérité ; ce cache évite seulement de le
    /// réinterroger à chaque connexion, une scène en ouvrant plusieurs d'affilée.
    private var cached: ClientCertificate?

    private init() {}

    /// Identité à présenter à la TV, créée au premier appel puis réutilisée.
    ///
    /// Synchrone à l'intérieur de l'acteur : la génération de clé s'exécute sur
    /// l'exécuteur de l'acteur, jamais sur le MainActor, et les appels
    /// concurrents attendent le premier au lieu de créer un second certificat.
    func current() throws -> ClientCertificate {
        if let cached { return cached }
        if let existante = try X509.existingIdentity(label: Self.keychainLabel) {
            cached = existante
            return existante
        }
        let creee = try X509.generateIdentity(commonName: Self.commonName,
                                              label: Self.keychainLabel,
                                              keyTag: Self.keyTag)
        cached = creee
        return creee
    }

    /// Modulo et exposant du certificat client, ingrédients du secret
    /// d'appairage. Raccourci de confort : c'est `current().publicKey`.
    func publicKeyMaterial() throws -> RSAPublicKeyMaterial {
        try current().publicKey
    }

    /// Détruit l'identité et la recrée au prochain appel.
    ///
    /// **Destructeur** : les TV continuent d'attendre l'ancienne clé, il faudra
    /// donc refaire l'appairage de chacune. À ne déclencher que sur une action
    /// explicite de l'utilisateur (réinitialisation), jamais en réaction à une
    /// erreur de connexion — une TV injoignable n'est pas un certificat perdu.
    func forget() throws {
        cached = nil
        try X509.forgetIdentity(label: Self.keychainLabel, keyTag: Self.keyTag)
    }
}
