//  DirectDiscovery.swift — trouver les TV depuis le téléphone.
//
//  En mode direct, c'est le téléphone qui parlera aux TV : c'est donc lui qui
//  doit les chercher. Un scan mené ailleurs pourrait trouver des appareils
//  qu'il ne peut pas joindre (VLAN, Wi-Fi invité) et produire une configuration
//  morte-née. Ici, trouver = pouvoir atteindre.
//
//  Le balayage est borné : /24 local, deux ports, concurrence limitée et délai
//  court par hôte. iOS exige l'autorisation « réseau local » — sans elle, tout
//  échoue en silence, d'où le message explicite quand rien n'est trouvé.

import Foundation
import Network

/// Verrou minimal : garantit qu'une continuation n'est reprise qu'une fois.
/// NSLock plutôt qu'OSAllocatedUnfairLock — disponible partout, sans import.
nonisolated final class Verrou: @unchecked Sendable {
    private let lock = NSLock()
    private var utilise = false
    func premier() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if utilise { return false }
        utilise = true
        return true
    }
}

nonisolated enum DirectDiscovery {

    private static let PORT_ADB: UInt16 = 5555
    private static let PORT_REMOTE: UInt16 = 6466
    private static let CONCURRENCE = 32
    private static let DELAI_HOTE: Duration = .milliseconds(700)

    struct Trouve: Sendable {
        let host: String
        let port: Int?
        let type: String
        let model: String?
        let ports: [Int]?
    }

    struct Resultat: Sendable {
        let subnets: [String]
        let candidates: [Trouve]
    }

    static func scan() async -> Resultat {
        let bases = sousReseauxLocaux()
        guard !bases.isEmpty else { return Resultat(subnets: [], candidates: []) }

        var hotes: [String] = []
        for base in bases { for i in 1...254 { hotes.append("\(base).\(i)") } }

        // Sonde les deux ports, avec une concurrence bornée pour ne pas saturer
        // la pile réseau du téléphone.
        var ouverts: [String: [Int]] = [:]
        await withTaskGroup(of: (String, Int)?.self) { groupe in
            var lances = 0
            var index = 0
            let taches: [(String, UInt16)] = hotes.flatMap { [($0, PORT_REMOTE), ($0, PORT_ADB)] }

            func lancer() {
                guard index < taches.count else { return }
                let (h, p) = taches[index]; index += 1; lances += 1
                groupe.addTask {
                    await ouvert(h, p) ? (h, Int(p)) : nil
                }
            }
            for _ in 0..<Swift.min(CONCURRENCE, taches.count) { lancer() }
            for await r in groupe {
                if let (h, p) = r { ouverts[h, default: []].append(p) }
                lances -= 1
                lancer()
            }
        }

        let candidats: [Trouve] = ouverts.keys.sorted().compactMap { hote in
            let ports = ouverts[hote]!.sorted()
            // Même déduction que le serveur : 6466 => Android TV ; 5555 seul =>
            // Fire TV probable. Le modèle exact se lit ensuite via ADB, mais il
            // exige une autorisation sur la TV : on ne bloque pas le scan pour ça.
            let type = ports.contains(Int(PORT_REMOTE)) ? "androidtv" : "firetv"
            return Trouve(host: hote,
                          port: ports.contains(Int(PORT_ADB)) ? Int(PORT_ADB) : ports.first,
                          type: type, model: nil, ports: ports)
        }
        return Resultat(subnets: bases, candidates: candidats)
    }

    /// Une simple ouverture TCP suffit : on ne cherche pas à parler, seulement à
    /// savoir si quelqu'un écoute.
    private static func ouvert(_ hote: String, _ port: UInt16) async -> Bool {
        await withCheckedContinuation { suite in
            let params = NWParameters.tcp
            params.prohibitedInterfaceTypes = [.cellular]        // un scan de LAN n'a rien à faire en 5G
            let c = NWConnection(
                host: NWEndpoint.Host(hote),
                port: NWEndpoint.Port(rawValue: port)!,
                using: params)

            // La continuation ne doit être reprise qu'UNE fois : le délai et le
            // gestionnaire d'état peuvent se déclencher quasi simultanément.
            let repondu = Verrou()
            let finir: @Sendable (Bool) -> Void = { v in
                guard repondu.premier() else { return }
                c.cancel()
                suite.resume(returning: v)
            }

            c.stateUpdateHandler = { etat in
                switch etat {
                case .ready: finir(true)
                case .failed, .cancelled: finir(false)
                case .waiting: finir(false)     // refus immédiat = personne n'écoute
                default: break
                }
            }
            c.start(queue: .global(qos: .userInitiated))
            Task {
                try? await Task.sleep(for: DELAI_HOTE)
                finir(false)
            }
        }
    }

    /// Préfixes /24 des interfaces IPv4 locales (Wi-Fi), hors cellulaire.
    private static func sousReseauxLocaux() -> [String] {
        var bases: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let premier = ifap else { return [] }
        defer { freeifaddrs(ifap) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = premier
        while let courant = ptr {
            let f = courant.pointee
            if let addr = f.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let nom = String(cString: f.ifa_name)
                if nom.hasPrefix("en") {          // Wi-Fi / Ethernet, jamais pdp_ip (cellulaire)
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                   &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: host)
                        let parties = ip.split(separator: ".")
                        if parties.count == 4 {
                            let base = parties.prefix(3).joined(separator: ".")
                            if !bases.contains(base) { bases.append(base) }
                        }
                    }
                }
            }
            ptr = f.ifa_next
        }
        return bases
    }
}
