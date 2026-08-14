//  ADBConnection.swift — une socket ADB vers une TV, et la conversation qui va
//  avec (poignée de main, authentification, multiplexage de flux).
//
//  Un acteur par appareil. C'est le point n°2 des invariants du projet, révisé
//  pour le mode direct : le serveur Node avait un verrou GLOBAL parce que le
//  démon `adb` de la machine hôte était une ressource partagée. Ici nous
//  possédons la socket, donc la sérialisation devient naturellement par
//  appareil — deux TV se pilotent en parallèle, ce que le mode serveur ne
//  savait pas faire.
//
//  Trois choses à ne pas casser dans ce fichier :
//
//  • **Acquitter chaque WRTE.** Le protocole ADB fait du contrôle de flux
//    fenêtre-à-un : tant que l'OKAY n'est pas parti, la TV n'envoie pas la
//    suite. Un acquittement oublié ne provoque pas d'erreur — la sortie de
//    `dumpsys audio` reste simplement tronquée, pour toujours.
//
//  • **local-id non nul et unique.** Zéro signifie « pas de flux ». Réutiliser
//    un identifiant encore vivant fait atterrir les réponses d'un flux dans un
//    autre, et le symptôme (un volume lu à la place d'un modèle) est
//    parfaitement incompréhensible.
//
//  • **Les générations.** Invariant n°3 : on ne fait plus la danse
//    `disconnect`/`connect` du démon adb, on jette la socket et on en ouvre
//    une neuve. En revanche il faut toujours invalider les continuations de la
//    connexion périmée, sinon une réponse tardive vient réveiller un appelant
//    qui parle déjà à une autre socket.
//
//  L'acteur n'est pas sur le MainActor : le réseau ne doit jamais bloquer
//  l'interface.

import Foundation
import Network

// MARK: - Contrat attendu de la couche crypto

/// Les deux seules opérations cryptographiques dont la conversation ADB a
/// besoin. Séparées derrière un protocole pour deux raisons : la connexion
/// reste testable sans trousseau, et ce fichier ne dépend d'ADBCrypto qu'à un
/// seul endroit (`ADBCryptoAuth`, juste dessous).
nonisolated protocol ADBAuthProviding: Sendable {

    /// Signe le jeton de 20 octets reçu dans `AUTH TOKEN`.
    /// PKCS#1 v1.5, le jeton étant traité comme une empreinte SHA-1 déjà
    /// calculée (`SecKeyCreateSignature` / `.rsaSignatureDigestPKCS1v15SHA1`).
    func signToken(_ token: Data) throws -> Data

    /// Clé publique au format Android (structure binaire → base64 →
    /// `" multitv@ios"`), telle qu'attendue dans `AUTH RSAPUBLICKEY`.
    func publicKeyPayload() throws -> Data
}

/// Pont vers `ADBCrypto` (clé RSA persistée dans le trousseau).
nonisolated struct ADBCryptoAuth: ADBAuthProviding {
    init() {}
    func signToken(_ token: Data) throws -> Data { try ADBCrypto.signToken(token) }
    func publicKeyPayload() throws -> Data { try ADBCrypto.publicKeyPayload() }
}

// MARK: - État exposé à l'interface

/// État de la connexion ADB, destiné à être affiché.
///
/// `autorisationAttendue` est le cas important : sur ce canal, la boîte de
/// dialogue « Autoriser le débogage ADB ? » qui s'affiche sur la TV joue
/// exactement le rôle du PIN d'appairage. Si l'interface ne le dit pas,
/// l'utilisateur voit une app figée et conclut à un plantage.
nonisolated enum ADBConnectionStatus: Sendable, Equatable {
    case inactive
    case connexion
    case autorisationAttendue
    case connecte(modele: String?)
    case echec(String)

    /// Texte affichable tel quel, en français.
    var message: String {
        switch self {
        case .inactive:
            "Non connecté"
        case .connexion:
            "Connexion à la TV…"
        case .autorisationAttendue:
            "Regarde ta TV : autorise le débogage ADB pour cette app, et coche « Toujours autoriser »."
        case .connecte(let modele):
            modele.map { "Connecté — \($0)" } ?? "Connecté"
        case .echec(let detail):
            detail
        }
    }

    /// Miroir du champ `adb` de `DeviceState` (device|unauthorized|offline|
    /// inconnu), pour que le mode direct alimente exactement les mêmes vues
    /// que le mode serveur.
    var codeADB: String {
        switch self {
        case .connecte: "device"
        case .autorisationAttendue: "unauthorized"
        case .connexion: "inconnu"
        case .inactive, .echec: "offline"
        }
    }

    var estConnecte: Bool {
        if case .connecte = self { return true }
        return false
    }
}

// MARK: - Erreurs

/// Erreurs remontées à l'utilisateur final. Elles sont rédigées pour lui :
/// « Autorise le débogage ADB sur la TV », jamais « AUTH rejected ».
nonisolated enum ADBError: LocalizedError, Sendable, Equatable {
    case injoignable(hote: String, port: UInt16, detail: String)
    case autorisationRequise
    case autorisationRefusee
    case deconnecte
    case delaiDepasse(String)
    case protocoleInattendu(String)
    case fluxRefuse(service: String)
    case cleIndisponible(String)
    case sortieTropVolumineuse(commande: String)

    var errorDescription: String? {
        switch self {
        case .injoignable(let hote, let port, let detail):
            let fin = detail.isEmpty ? "" : " (\(detail))"
            return "TV injoignable sur \(hote):\(port)\(fin). Vérifie qu'elle est allumée, "
                + "sur le même Wi-Fi, et que « Débogage réseau » est activé "
                + "(Paramètres → Préférences appareil → À propos → appuie 7 fois sur Build "
                + "→ Options développeur)."
        case .autorisationRequise:
            return "Autorise le débogage ADB sur la TV : une fenêtre s'affiche à l'écran, "
                + "coche « Toujours autoriser » puis valide."
        case .autorisationRefusee:
            return "La TV a refusé la clé de cette app. Sur la TV : Options développeur → "
                + "« Révoquer les autorisations de débogage USB », puis réessaie."
        case .deconnecte:
            return "Connexion à la TV perdue."
        case .delaiDepasse(let quoi):
            return "La TV ne répond plus (\(quoi)). Elle s'est peut-être mise en veille."
        case .protocoleInattendu(let detail):
            return "Réponse inattendue de la TV (\(detail))."
        case .fluxRefuse(let service):
            return "La TV a refusé la commande « \(service) »."
        case .cleIndisponible(let detail):
            return "Clé de débogage indisponible — \(detail)"
        case .sortieTropVolumineuse(let commande):
            return "Réponse anormalement longue à « \(commande) » — commande interrompue."
        }
    }

    /// Jamais nil : `errorDescription` couvre tous les cas.
    var texte: String { errorDescription ?? "Erreur ADB." }
}

// MARK: - La connexion

actor ADBConnection {

    // MARK: Identité

    let hote: String
    let port: UInt16

    private let auth: ADBAuthProviding
    private let delaiConnexion: Duration
    private let delaiAutorisation: Duration
    private let queue: DispatchQueue

    /// - Parameters:
    ///   - delaiAutorisation: généreux (l'utilisateur doit se lever et prendre
    ///     la télécommande de la TV), mais borné : sans borne, un appareil
    ///     jamais autorisé garderait une socket ouverte indéfiniment.
    init(hote: String,
         port: UInt16 = 5555,
         auth: ADBAuthProviding = ADBCryptoAuth(),
         delaiConnexion: Duration = .seconds(6),
         delaiAutorisation: Duration = .seconds(60)) {
        self.hote = hote
        self.port = port
        self.auth = auth
        self.delaiConnexion = delaiConnexion
        self.delaiAutorisation = delaiAutorisation
        self.queue = DispatchQueue(label: "adb.\(hote).\(port)", qos: .userInitiated)
    }

    // MARK: État interne

    private var connexion: NWConnection?
    private var statut: ADBConnectionStatus = .inactive
    private var observateur: (@Sendable (ADBConnectionStatus) -> Void)?

    /// Génération courante. Incrémentée à CHAQUE démontage : tout ce qui a été
    /// armé sur l'ancienne socket devient caduc d'un seul test d'égalité.
    private var generation: UInt64 = 0

    private var tampon = Data()
    private var banniere: ADBBanner?
    private var chargeUtileMax = ADBMessage.maxPayload
    private var dernierMotifReseau: String?

    private var flux: [UInt32: EtatFlux] = [:]
    private var dernierLocalID: UInt32 = 0
    private var dernierTicket: UInt64 = 0

    private var attentePret: CheckedContinuation<Void, Error>?
    private var attenteSession: CheckedContinuation<ADBMessage, Error>?
    private var ticketSession: UInt64 = 0

    private var connexionEnCours: (jeton: UInt64, tache: Task<Void, Error>)?
    private var jetonConnexion: UInt64 = 0

    /// Une continuation en attente, étiquetée : le chien de garde doit pouvoir
    /// faire échouer EXACTEMENT l'attente qu'il surveille, et pas celle qui
    /// l'a remplacée entre-temps.
    private struct Attente<T: Sendable> {
        let ticket: UInt64
        let cont: CheckedContinuation<T, Error>
    }

    private struct EtatFlux {
        let service: String
        var remoteID: UInt32 = 0
        var ouverture: CheckedContinuation<Void, Error>?
        var morceaux: [Data] = []
        var lecteurs: [Attente<Data?>] = []
        var acquittements: [Attente<Void>] = []
        var termine = false
    }

    // MARK: - Interface publique

    var etat: ADBConnectionStatus { statut }
    var modele: String? { banniere?.model }
    var fonctionnalites: Set<String> { banniere?.features ?? [] }
    var supporteShellV2: Bool { banniere?.supporteShellV2 ?? false }

    /// L'observateur est appelé hors du MainActor : à lui de sauter dessus.
    func observer(_ observateur: (@Sendable (ADBConnectionStatus) -> Void)?) {
        self.observateur = observateur
    }

    /// Idempotent, et sûr en appels concurrents : les appelants simultanés
    /// attendent la MÊME poignée de main au lieu d'ouvrir deux sockets.
    func connect() async throws {
        if statut.estConnecte, connexion != nil { return }
        if let enCours = connexionEnCours {
            try await enCours.tache.value
            return
        }
        jetonConnexion &+= 1
        let jeton = jetonConnexion
        let tache = Task { try await self.etablis() }
        connexionEnCours = (jeton, tache)
        defer { if connexionEnCours?.jeton == jeton { connexionEnCours = nil } }
        try await tache.value
    }

    /// Récupération, version mode direct : on jette la socket et on en ouvre
    /// une neuve. Plus de `disconnect` puis `connect` comme avec le démon adb,
    /// où un simple `connect` sur une session « offline » était un no-op.
    func reconnect() async throws {
        connexionEnCours?.tache.cancel()
        connexionEnCours = nil
        demonte(motif: .deconnecte)
        publie(.inactive)
        try await connect()
    }

    func disconnect() {
        connexionEnCours?.tache.cancel()
        connexionEnCours = nil
        demonte(motif: .deconnecte)
        publie(.inactive)
    }

    // MARK: - Flux

    /// Ouvre un flux vers un service (« shell:… »). Renvoie le local-id, qui
    /// sert de poignée aux lectures/écritures/fermeture.
    func open(service: String, delai: Duration = .seconds(6)) async throws -> UInt32 {
        try await connect()
        let gen = generation
        let id = alloueLocalID()
        flux[id] = EtatFlux(service: service)

        // Aucun `await` entre l'envoi et la pose de la continuation : l'acteur
        // ne peut donc pas traiter la réponse avant qu'on soit prêt à la
        // recevoir.
        envoie(ADBMessage.open(localID: id, service: service), gen: gen)
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                flux[id]?.ouverture = cont
                surveilleOuverture(id, gen: gen, delai: delai)
            }
        } catch {
            flux[id] = nil
            throw error
        }
        return id
    }

    /// Prochain morceau du flux, ou `nil` quand la TV a envoyé son CLSE.
    func read(stream id: UInt32, delai: Duration = .seconds(6)) async throws -> Data? {
        guard var etatFlux = flux[id] else { throw ADBError.deconnecte }
        if !etatFlux.morceaux.isEmpty {
            let morceau = etatFlux.morceaux.removeFirst()
            flux[id] = etatFlux
            return morceau
        }
        if etatFlux.termine { return nil }

        let gen = generation
        let ticket = prochainTicket()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            flux[id]?.lecteurs.append(Attente(ticket: ticket, cont: cont))
            surveilleLecture(id, ticket: ticket, gen: gen, delai: delai)
        }
    }

    /// Écrit sur le flux, en attendant l'OKAY de chaque morceau : le protocole
    /// ne tolère qu'un WRTE en vol à la fois.
    func write(stream id: UInt32, payload: Data, delai: Duration = .seconds(6)) async throws {
        // Une charge vide n'est pas un envoi vide : sur le shell historique
        // certains démons la lisent comme une fin d'entrée standard.
        guard !payload.isEmpty else { return }
        var reste = payload
        repeat {
            guard let etatFlux = flux[id], !etatFlux.termine else { throw ADBError.deconnecte }
            let gen = generation
            let taille = min(reste.count, chargeUtileMax)
            let morceau = Data(reste.prefix(taille))
            reste = Data(reste.dropFirst(taille))
            let ticket = prochainTicket()

            envoie(ADBMessage.write(localID: id, remoteID: etatFlux.remoteID, payload: morceau),
                   gen: gen)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                flux[id]?.acquittements.append(Attente(ticket: ticket, cont: cont))
                surveilleAcquittement(id, ticket: ticket, gen: gen, delai: delai)
            }
        } while !reste.isEmpty
    }

    /// Fermeture propre. Ne lève jamais : on ferme aussi sur chemin d'erreur.
    func close(stream id: UInt32) {
        guard let etatFlux = flux.removeValue(forKey: id) else { return }
        if !etatFlux.termine, etatFlux.remoteID != 0 {
            envoie(ADBMessage.close(localID: id, remoteID: etatFlux.remoteID), gen: generation)
        }
        etatFlux.ouverture?.resume(throwing: ADBError.deconnecte)
        for lecteur in etatFlux.lecteurs { lecteur.cont.resume(returning: nil) }
        for ack in etatFlux.acquittements { ack.cont.resume(throwing: ADBError.deconnecte) }
    }

    // MARK: - Établissement

    private func etablis() async throws {
        demonte(motif: nil)
        let gen = generation
        publie(.connexion)

        let conn = fabriqueSocket()
        connexion = conn
        do {
            try await attendsPret(conn, gen: gen)
            programmeReception(conn, gen: gen)
            try await poigneeDeMain(gen: gen)
        } catch {
            let erreur = (error as? ADBError)
                ?? .injoignable(hote: hote, port: port, detail: dernierMotifReseau ?? "")
            demonte(motif: erreur)
            // Une autorisation manquante n'est pas une panne : on garde
            // l'état « regarde ta TV », c'est ce que l'utilisateur doit lire.
            publie(erreur == .autorisationRequise ? .autorisationAttendue : .echec(erreur.texte))
            throw erreur
        }
    }

    private func fabriqueSocket() -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        // Les trames ADB sont minuscules et s'enchaînent : Nagle ajouterait un
        // délai visible au doigt sur chaque touche.
        tcp.noDelay = true
        // Une TV en veille profonde n'a plus de pile réseau : mieux vaut
        // échouer vite et le dire que faire tourner un indicateur.
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10

        let parametres = NWParameters(tls: nil, tcp: tcp)
        parametres.serviceClass = .responsiveData
        // Une cible ADB est toujours sur le réseau local. Autoriser la donnée
        // cellulaire ne ferait qu'ajouter de longues attentes inutiles quand
        // le Wi-Fi est coupé.
        parametres.prohibitedInterfaceTypes = [.cellular]

        let point = NWEndpoint.hostPort(host: NWEndpoint.Host(hote),
                                        port: NWEndpoint.Port(rawValue: port) ?? 5555)
        return NWConnection(to: point, using: parametres)
    }

    private func attendsPret(_ conn: NWConnection, gen: UInt64) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            attentePret = cont
            conn.stateUpdateHandler = { [weak self] etat in
                guard let self else { return }
                Task { await self.changementEtat(etat, gen: gen) }
            }
            conn.start(queue: queue)
            surveillePret(gen: gen)
        }
    }

    private func changementEtat(_ etat: NWConnection.State, gen: UInt64) {
        guard gen == generation else { return }
        switch etat {
        case .ready:
            if let cont = attentePret {
                attentePret = nil
                cont.resume()
            }
        case .failed(let erreur):
            echecReseau(erreur, gen: gen)
        case .waiting(let erreur):
            // `waiting` n'est PAS un échec : Network.framework l'utilise aussi
            // le temps que l'interface Wi-Fi remonte, et échouer là-dessus
            // produirait de fausses pannes au retour d'arrière-plan. On mémorise
            // seulement le motif pour enrichir le message si le délai expire.
            dernierMotifReseau = Self.texte(erreur)
        case .cancelled:
            break   // c'est nous qui avons annulé
        default:
            break
        }
    }

    // MARK: - Poignée de main et authentification

    private func poigneeDeMain(gen: UInt64) async throws {
        envoie(ADBMessage.connect(), gen: gen)

        var signatureEnvoyee = false
        var cleEnvoyee = false

        while true {
            // Après l'envoi de la clé publique, l'attente n'est plus réseau
            // mais humaine : quelqu'un doit valider une fenêtre sur la TV.
            let delai = cleEnvoyee ? delaiAutorisation : delaiConnexion
            let motif: ADBError = cleEnvoyee ? .autorisationRequise
                                             : .delaiDepasse("poignée de main ADB")
            let message = try await prochainMessageDeSession(delai: delai, gen: gen, motif: motif)

            switch message.command {
            case .connect:
                let b = ADBBanner(payload: message.payload)
                banniere = b
                // La TV annonce SA taille maximale de charge utile : dépasser
                // la sienne fait fermer le flux sans explication.
                if message.arg1 > 0 {
                    chargeUtileMax = min(ADBMessage.maxPayload, Int(message.arg1))
                }
                publie(.connecte(modele: b.model))
                return

            case .auth:
                guard message.arg0 == ADBAuthType.token.rawValue else {
                    throw ADBError.protocoleInattendu("trame AUTH de type \(message.arg0)")
                }
                if !signatureEnvoyee {
                    signatureEnvoyee = true
                    let signature: Data
                    do {
                        signature = try auth.signToken(message.payload)
                    } catch {
                        throw ADBError.cleIndisponible(error.localizedDescription)
                    }
                    envoie(ADBMessage.auth(.signature, payload: signature), gen: gen)

                } else if !cleEnvoyee {
                    // Un deuxième TOKEN signifie que notre clé est inconnue de
                    // cette TV. Envoyer la clé publique déclenche la fenêtre
                    // « Autoriser le débogage ADB ? » : c'est le PIN de ce canal.
                    cleEnvoyee = true
                    let cle: Data
                    do {
                        cle = try auth.publicKeyPayload()
                    } catch {
                        throw ADBError.cleIndisponible(error.localizedDescription)
                    }
                    publie(.autorisationAttendue)
                    envoie(ADBMessage.auth(.publicKey, payload: Self.terminee(cle)), gen: gen)

                } else {
                    // Troisième TOKEN : la TV a bien reçu la clé et la refuse.
                    throw ADBError.autorisationRefusee
                }

            default:
                throw ADBError.protocoleInattendu(
                    "trame \(message.command.sigle) pendant la poignée de main")
            }
        }
    }

    /// Le démon lit la clé publique comme une chaîne C. Si `ADBCrypto` renvoie
    /// déjà l'octet nul on ne le double pas ; s'il l'oublie, l'authentification
    /// échouerait sans le moindre message.
    private static func terminee(_ cle: Data) -> Data {
        cle.last == 0 ? cle : cle + Data([0])
    }

    private func prochainMessageDeSession(delai: Duration, gen: UInt64,
                                          motif: ADBError) async throws -> ADBMessage {
        ticketSession &+= 1
        let ticket = ticketSession
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ADBMessage, Error>) in
            attenteSession = cont
            Task {
                try? await Task.sleep(for: delai)
                self.expireSession(ticket: ticket, gen: gen, motif: motif)
            }
        }
    }

    // MARK: - Réception

    private func programmeReception(_ conn: NWConnection, gen: UInt64) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] contenu, _, complet, erreur in
            guard let self else { return }
            Task { await self.recu(contenu, complet: complet, erreur: erreur, gen: gen) }
        }
    }

    /// Une seule lecture est en vol à la fois : c'est ce qui garantit que les
    /// morceaux arrivent ici dans l'ordre du fil TCP, malgré le passage par
    /// des `Task` successives.
    private func recu(_ contenu: Data?, complet: Bool, erreur: NWError?, gen: UInt64) {
        guard gen == generation, let conn = connexion else { return }
        if let erreur {
            echecReseau(erreur, gen: gen)
            return
        }
        if let contenu, !contenu.isEmpty {
            tampon.append(contenu)
            do {
                try draine()
            } catch {
                // Flux désynchronisé : impossible de rattraper au milieu d'un
                // message, la seule issue saine est de rouvrir une socket.
                rupture(.protocoleInattendu("flux ADB désynchronisé"), gen: gen)
                return
            }
        }
        if complet {
            rupture(.deconnecte, gen: gen)
            return
        }
        programmeReception(conn, gen: gen)
    }

    /// Extrait tous les messages complets du tampon. Le décodage par décalage
    /// évite de recopier le reste du tampon à chaque message : un `dumpsys
    /// audio` en produit des centaines.
    private func draine() throws {
        var offset = 0
        while let (message, consomme) = try ADBMessage.decode(tampon, from: offset) {
            offset += consomme
            distribue(message)
        }
        if offset > 0 { tampon.removeFirst(offset) }
    }

    private func distribue(_ message: ADBMessage) {
        switch message.command {
        case .connect, .auth:
            // Hors poignée de main, un CNXN signifie que le démon a redémarré :
            // personne n'attend, la socket sera reconstruite au prochain appel.
            if let cont = attenteSession {
                attenteSession = nil
                cont.resume(returning: message)
            }

        case .okay:
            traiteOkay(remote: message.arg0, local: message.arg1)

        case .write:
            traiteWrite(remote: message.arg0, local: message.arg1, charge: message.payload)

        case .close:
            traiteClose(remote: message.arg0, local: message.arg1)

        case .open:
            // La TV n'ouvre jamais de flux vers nous ; on refuse poliment.
            envoie(ADBMessage.close(localID: 0, remoteID: message.arg0), gen: generation)
        }
    }

    private func traiteOkay(remote: UInt32, local: UInt32) {
        guard var etatFlux = flux[local] else { return }
        // Le premier OKAY est la réponse à l'OPEN : il PORTE le remote-id, sans
        // lequel aucune écriture ni fermeture ne peut être adressée.
        if let ouverture = etatFlux.ouverture {
            etatFlux.remoteID = remote
            etatFlux.ouverture = nil
            flux[local] = etatFlux
            ouverture.resume()
            return
        }
        guard !etatFlux.acquittements.isEmpty else { return }
        let ack = etatFlux.acquittements.removeFirst()
        flux[local] = etatFlux
        ack.cont.resume()
    }

    private func traiteWrite(remote: UInt32, local: UInt32, charge: Data) {
        guard var etatFlux = flux[local] else {
            // Flux inconnu (fermé de notre côté juste avant) : il faut le dire,
            // sinon la TV continue d'émettre dans le vide.
            envoie(ADBMessage.close(localID: 0, remoteID: remote), gen: generation)
            return
        }
        // ACQUITTEMENT SYSTÉMATIQUE, avant même de traiter la donnée : sans ce
        // OKAY la TV n'enverra pas le morceau suivant, et la sortie restera
        // tronquée sans qu'aucune erreur ne soit levée.
        envoie(ADBMessage.okay(localID: local, remoteID: remote), gen: generation)

        if etatFlux.remoteID == 0 { etatFlux.remoteID = remote }
        if etatFlux.lecteurs.isEmpty {
            etatFlux.morceaux.append(charge)
            flux[local] = etatFlux
        } else {
            let lecteur = etatFlux.lecteurs.removeFirst()
            flux[local] = etatFlux
            lecteur.cont.resume(returning: charge)
        }
    }

    private func traiteClose(remote: UInt32, local: UInt32) {
        guard var etatFlux = flux[local] else { return }
        etatFlux.termine = true
        let ouverture = etatFlux.ouverture
        let lecteurs = etatFlux.lecteurs
        let acquittements = etatFlux.acquittements
        etatFlux.ouverture = nil
        etatFlux.lecteurs = []
        etatFlux.acquittements = []
        if etatFlux.remoteID == 0 { etatFlux.remoteID = remote }
        flux[local] = etatFlux

        // Fermeture propre : on rend son CLSE, sinon la TV garde le flux
        // ouvert de son côté et finit par plafonner.
        if etatFlux.remoteID != 0 {
            envoie(ADBMessage.close(localID: local, remoteID: etatFlux.remoteID), gen: generation)
        }

        // Un CLSE en réponse à un OPEN (remote-id nul) = service refusé.
        ouverture?.resume(throwing: ADBError.fluxRefuse(service: etatFlux.service))
        // Pour les lecteurs, la fin de flux est une valeur, pas une erreur.
        for lecteur in lecteurs { lecteur.cont.resume(returning: nil) }
        for ack in acquittements { ack.cont.resume(throwing: ADBError.deconnecte) }
    }

    // MARK: - Émission

    private func envoie(_ message: ADBMessage, gen: UInt64) {
        guard gen == generation, let conn = connexion else { return }
        conn.send(content: message.encoded, completion: .contentProcessed { [weak self] erreur in
            guard let erreur, let self else { return }
            Task { await self.echecReseau(erreur, gen: gen) }
        })
    }

    // MARK: - Démontage et générations

    private func echecReseau(_ erreur: NWError, gen: UInt64) {
        let detail = Self.texte(erreur)
        dernierMotifReseau = detail
        rupture(.injoignable(hote: hote, port: port, detail: detail), gen: gen)
    }

    private func rupture(_ erreur: ADBError, gen: UInt64) {
        guard gen == generation else { return }
        demonte(motif: erreur)
        publie(.echec(erreur.texte))
    }

    /// Ferme la socket et invalide TOUT ce qui dépendait d'elle.
    ///
    /// L'incrément de génération est la première instruction : à partir de là,
    /// les rappels de l'ancienne socket, les chiens de garde déjà armés et les
    /// envois en cours se reconnaissent périmés sur un simple test d'égalité.
    private func demonte(motif: ADBError?) {
        generation &+= 1

        connexion?.stateUpdateHandler = nil
        connexion?.cancel()
        connexion = nil
        tampon.removeAll(keepingCapacity: false)
        banniere = nil
        chargeUtileMax = ADBMessage.maxPayload

        let raison = motif ?? .deconnecte
        if let cont = attentePret {
            attentePret = nil
            cont.resume(throwing: raison)
        }
        if let cont = attenteSession {
            attenteSession = nil
            cont.resume(throwing: raison)
        }
        let anciens = flux
        flux = [:]
        for (_, etatFlux) in anciens {
            etatFlux.ouverture?.resume(throwing: raison)
            for lecteur in etatFlux.lecteurs { lecteur.cont.resume(throwing: raison) }
            for ack in etatFlux.acquittements { ack.cont.resume(throwing: raison) }
        }
    }

    private func publie(_ nouveau: ADBConnectionStatus) {
        guard nouveau != statut else { return }
        statut = nouveau
        observateur?(nouveau)
    }

    // MARK: - Chiens de garde
    //
    // Chaque attente est bornée. Sans cela, une TV qui s'endort au mauvais
    // moment laisserait une scène suspendue pour toujours — et une scène,
    // c'est justement ce qu'on déclenche depuis un widget sans regarder l'app.

    private func surveillePret(gen: UInt64) {
        Task {
            try? await Task.sleep(for: delaiConnexion)
            self.expirePret(gen: gen)
        }
    }

    private func expirePret(gen: UInt64) {
        guard gen == generation, let cont = attentePret else { return }
        attentePret = nil
        cont.resume(throwing: ADBError.injoignable(hote: hote, port: port,
                                                   detail: dernierMotifReseau ?? ""))
    }

    private func expireSession(ticket: UInt64, gen: UInt64, motif: ADBError) {
        guard gen == generation, ticket == ticketSession, let cont = attenteSession else { return }
        attenteSession = nil
        cont.resume(throwing: motif)
    }

    private func surveilleOuverture(_ id: UInt32, gen: UInt64, delai: Duration) {
        Task {
            try? await Task.sleep(for: delai)
            self.expireOuverture(id, gen: gen)
        }
    }

    private func expireOuverture(_ id: UInt32, gen: UInt64) {
        guard gen == generation, var etatFlux = flux[id], let cont = etatFlux.ouverture else { return }
        etatFlux.ouverture = nil
        flux[id] = etatFlux
        cont.resume(throwing: ADBError.delaiDepasse("ouverture de « \(etatFlux.service) »"))
    }

    private func surveilleLecture(_ id: UInt32, ticket: UInt64, gen: UInt64, delai: Duration) {
        Task {
            try? await Task.sleep(for: delai)
            self.expireLecture(id, ticket: ticket, gen: gen)
        }
    }

    private func expireLecture(_ id: UInt32, ticket: UInt64, gen: UInt64) {
        guard gen == generation, var etatFlux = flux[id],
              let index = etatFlux.lecteurs.firstIndex(where: { $0.ticket == ticket })
        else { return }
        let attente = etatFlux.lecteurs.remove(at: index)
        flux[id] = etatFlux
        attente.cont.resume(throwing: ADBError.delaiDepasse("réponse de « \(etatFlux.service) »"))
    }

    private func surveilleAcquittement(_ id: UInt32, ticket: UInt64, gen: UInt64, delai: Duration) {
        Task {
            try? await Task.sleep(for: delai)
            self.expireAcquittement(id, ticket: ticket, gen: gen)
        }
    }

    private func expireAcquittement(_ id: UInt32, ticket: UInt64, gen: UInt64) {
        guard gen == generation, var etatFlux = flux[id],
              let index = etatFlux.acquittements.firstIndex(where: { $0.ticket == ticket })
        else { return }
        let attente = etatFlux.acquittements.remove(at: index)
        flux[id] = etatFlux
        attente.cont.resume(throwing: ADBError.delaiDepasse("envoi vers « \(etatFlux.service) »"))
    }

    // MARK: - Petits utilitaires

    /// Identifiant de flux non nul et non réutilisé : zéro veut dire « pas de
    /// flux », et un identifiant recyclé trop tôt mélangerait deux réponses.
    private func alloueLocalID() -> UInt32 {
        repeat {
            dernierLocalID &+= 1
            if dernierLocalID == 0 { dernierLocalID = 1 }
        } while flux[dernierLocalID] != nil
        return dernierLocalID
    }

    private func prochainTicket() -> UInt64 {
        dernierTicket &+= 1
        return dernierTicket
    }

    private static func texte(_ erreur: NWError) -> String {
        switch erreur {
        case .posix(let code):
            return String(cString: strerror(code.rawValue))
        default:
            return erreur.localizedDescription
        }
    }
}
