//  ADBShell.swift — exécution d'une commande shell sur la TV.
//
//  Le service `shell:` d'ADB existe en deux dialectes, et il faut savoir
//  parler les deux :
//
//  • **shell v1 (historique).** La sortie arrive en octets bruts, stdout et
//    stderr mélangés, sans code de sortie. Pire : le démon alloue souvent un
//    pseudo-terminal, qui convertit chaque `\n` en `\r\n`. Le retour chariot
//    parasite ne se voit pas dans un journal, mais il colle à la fin de la
//    valeur lue par `getprop` et fait échouer toute comparaison exacte.
//
//  • **shell v2**, annoncé par la TV dans sa bannière CNXN. La sortie est
//    encadrée : un octet d'identifiant, une longueur 32 bits little-endian,
//    puis la charge. stdout et stderr sont séparés et le code de sortie est
//    transporté — c'est ce qui permet de distinguer « la commande n'existe pas
//    sur ce build » de « la commande a répondu quelque chose d'inattendu »,
//    distinction dont dépend le repli `cmd media_session` → `media`.
//
//  Ne dépend que de Foundation : ce fichier est de l'encodage, il doit rester
//  vérifiable hors simulateur.

import Foundation

/// Sortie complète d'une commande.
nonisolated struct ADBShellResult: Sendable, Equatable {
    let stdout: String
    let stderr: String
    /// `nil` en shell v1 : le dialecte historique ne transporte pas le code.
    let exitCode: Int32?

    /// Les parseurs portés du serveur (`parseVolumeGet`, `parseMuteFromDumpsys`)
    /// travaillent sur la sortie mélangée, comme le faisait `execFile`.
    var sortie: String {
        stderr.isEmpty ? stdout : (stdout.isEmpty ? stderr : stdout + "\n" + stderr)
    }

    /// En v1 on ne peut rien affirmer : on considère la commande réussie et on
    /// laisse l'appelant juger sur le contenu. Ne jamais inverser ce défaut —
    /// un faux « échec » ferait retomber le mute absolu sur un repli inférieur.
    var reussi: Bool { (exitCode ?? 0) == 0 }
}

nonisolated struct ADBShell: Sendable {

    let connexion: ADBConnection

    /// Garde-fou mémoire : `dumpsys audio` pèse quelques dizaines de kilo-octets,
    /// jamais des mégaoctets. Au-delà, c'est que le flux part en vrille.
    static let sortieMax = 4 * 1024 * 1024

    init(connexion: ADBConnection) {
        self.connexion = connexion
    }

    // MARK: - API

    /// Exécute une commande et collecte sa sortie complète.
    ///
    /// - Parameter delai: budget total, ouverture du flux comprise. Les
    ///   commandes du projet répondent en quelques centaines de millisecondes ;
    ///   au-delà, c'est que la TV s'endort, et il vaut mieux le dire que faire
    ///   attendre.
    func run(_ commande: String, delai: Duration = .seconds(6)) async throws -> ADBShellResult {
        try await connexion.connect()
        let v2 = await connexion.supporteShellV2
        // `raw` = pas de pseudo-terminal, donc pas de conversion de fin de ligne.
        let service = v2 ? "shell,v2,raw:\(commande)" : "shell:\(commande)"

        let echeance = ContinuousClock.now.advanced(by: delai)
        let id = try await connexion.open(service: service, delai: delai)

        do {
            let brut = try await collecte(flux: id, commande: commande,
                                          v2: v2, echeance: echeance)
            await connexion.close(stream: id)
            return v2 ? Self.decodeV2(brut) : Self.decodeV1(brut)
        } catch {
            await connexion.close(stream: id)
            throw error
        }
    }

    /// Raccourci pour les parseurs : la sortie, sans le reste.
    func sortie(_ commande: String, delai: Duration = .seconds(6)) async throws -> String {
        try await run(commande, delai: delai).sortie
    }

    // MARK: - Collecte

    private func collecte(flux id: UInt32, commande: String,
                          v2: Bool, echeance: ContinuousClock.Instant) async throws -> Data {
        if v2 {
            // Ce que fait le client `adb` dès que son entrée standard est
            // épuisée. Aucune de nos commandes ne lit stdin, donc un échec ici
            // n'est pas une raison d'abandonner la commande : la boucle de
            // lecture révélera de toute façon une vraie coupure.
            try? await connexion.write(stream: id,
                                       payload: Self.trameV2(.closeStdin, Data()),
                                       delai: .milliseconds(500))
        }

        var brut = Data()
        while true {
            let restant = ContinuousClock.now.duration(to: echeance)
            guard restant > .zero else {
                throw ADBError.delaiDepasse("commande « \(commande) »")
            }
            guard let morceau = try await connexion.read(stream: id, delai: restant) else {
                return brut   // CLSE : la commande est terminée
            }
            brut.append(morceau)
            guard brut.count <= Self.sortieMax else {
                throw ADBError.sortieTropVolumineuse(commande: commande)
            }
        }
    }

    // MARK: - Dialecte v1

    private static func decodeV1(_ brut: Data) -> ADBShellResult {
        var texte = String(decoding: brut, as: UTF8.self)
        // Le pseudo-terminal du shell historique convertit les fins de ligne.
        // Sans cette normalisation, `getprop ro.product.model` renvoie
        // « AFTKA\r » et toute comparaison exacte échoue.
        if texte.contains("\r\n") {
            texte = texte.replacingOccurrences(of: "\r\n", with: "\n")
        }
        return ADBShellResult(stdout: texte, stderr: "", exitCode: nil)
    }

    // MARK: - Dialecte v2

    /// Identifiants de paquet du shell v2 (`shell_protocol.h`).
    private enum PaquetV2: UInt8 {
        case stdin = 0
        case stdout = 1
        case stderr = 2
        case exit = 3
        case closeStdin = 4
    }

    /// Un paquet v2 : identifiant sur un octet, longueur sur 32 bits
    /// little-endian, puis la charge. Aucun alignement, aucun remplissage.
    private static func trameV2(_ id: PaquetV2, _ charge: Data) -> Data {
        var out = Data(capacity: 5 + charge.count)
        out.append(id.rawValue)
        ADBWire.append(UInt32(charge.count), to: &out)
        out.append(charge)
        return out
    }

    private static func decodeV2(_ brut: Data) -> ADBShellResult {
        var stdout = Data()
        var stderr = Data()
        var code: Int32?
        var offset = 0

        while brut.count - offset >= 5 {
            let base = brut.startIndex + offset
            let identifiant = brut[base]
            let longueur = Int(ADBWire.uint32(brut, offset + 1))
            // Paquet incomplet : il ne peut y avoir de suite, la TV a fermé le
            // flux au milieu. On garde ce qui a été décodé plutôt que de tout
            // perdre.
            guard longueur >= 0, brut.count - offset - 5 >= longueur else { break }

            let debut = base + 5
            let charge = brut[debut ..< debut + longueur]
            switch PaquetV2(rawValue: identifiant) {
            case .stdout: stdout.append(charge)
            case .stderr: stderr.append(charge)
            case .exit:   code = charge.first.map { Int32($0) }
            default:      break   // stdin, closeStdin, redimensionnement : sans objet ici
            }
            offset += 5 + longueur
        }

        return ADBShellResult(stdout: String(decoding: stdout, as: UTF8.self),
                              stderr: String(decoding: stderr, as: UTF8.self),
                              exitCode: code)
    }
}
