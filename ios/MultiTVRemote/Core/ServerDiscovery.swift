// Découverte du serveur sur le réseau local.
//
// Deux chemins volontairement redondants :
//   1. Bonjour (mDNS) — instantané quand il passe ;
//   2. un balayage du /24 local — lent, mais insensible aux routeurs qui
//      filtrent le multicast, aux réseaux « invités » et aux points d'accès
//      maillés qui ne relaient pas le mDNS entre bandes.
// L'app est inutilisable sans serveur : mieux vaut deux mécanismes qu'un écran
// vide et un utilisateur qui doit taper une IP de mémoire.

import Foundation
import Network
import Observation
// libSystem, pas une dépendance : getifaddrs() est le seul moyen fiable de
// connaître l'adresse Wi-Fi du téléphone, donc le /24 à balayer.
import Darwin

/// `nonisolated` : cette valeur est fabriquée hors du MainActor, dans les
/// sondes réseau, avant d'être remontée à l'interface.
nonisolated struct FoundServer: Identifiable, Hashable, Sendable {
    let name: String
    let url: URL
    var id: URL { url }
}

/// Service Bonjour réduit à des valeurs simples : le gestionnaire de NWBrowser
/// s'exécute hors du MainActor, seul du Sendable le traverse.
private nonisolated struct BonjourService: Hashable, Sendable {
    let name: String
    let type: String
    let domain: String

    /// Notre propre type de service : pas besoin de prouver que c'est bien nous.
    var isOurs: Bool { type.hasPrefix("_multitv.") }
}

/// Reprend une continuation une seule fois : NWConnection peut encore signaler
/// un état après avoir été annulée, et le délai de garde court en parallèle.
private actor ResolveOnce {
    private var continuation: CheckedContinuation<URL?, Never>?

    init(_ continuation: CheckedContinuation<URL?, Never>) {
        self.continuation = continuation
    }

    func finish(_ url: URL?) {
        guard let pending = continuation else { return }
        continuation = nil
        pending.resume(returning: url)
    }
}

@Observable
final class ServerDiscovery {

    private(set) var found: [FoundServer] = []
    private(set) var isScanning = false

    @ObservationIgnored private var browsers: [String: NWBrowser] = [:]
    @ObservationIgnored private var resolvedByService: [BonjourService: URL] = [:]
    @ObservationIgnored private var resolving: Set<BonjourService> = []
    @ObservationIgnored private var scanned: Set<URL> = []
    @ObservationIgnored private lazy var bonjourSession = Self.probeSession(timeout: 2)

    /// Port par défaut du serveur (server/src/config.js).
    private static let defaultPort = 8099
    /// Ports de repli, essayés seulement si le port par défaut ne donne rien.
    private static let fallbackPorts = [8080, 80, 3000]
    /// Le service annoncé par le serveur, puis le service générique : beaucoup
    /// de NAS n'annoncent que `_http._tcp`, une sonde /healthz suffit alors à
    /// écarter les imprimantes et les box.
    private static let serviceTypes = ["_multitv._tcp", "_http._tcp"]

    init() {}

    // MARK: - Bonjour

    func startBonjour() {
        for serviceType in Self.serviceTypes where browsers[serviceType] == nil {
            let browser = NWBrowser(
                for: .bonjour(type: serviceType, domain: nil),
                using: NWParameters()
            )
            browser.browseResultsChangedHandler = { @Sendable [weak self] results, _ in
                // Extraction faite ici, sur la file du navigateur : seules des
                // valeurs simples repassent la frontière d'isolation.
                let services: [BonjourService] = results.compactMap { result in
                    guard case .service(let name, let type, let domain, _) = result.endpoint else {
                        return nil
                    }
                    return BonjourService(name: name, type: type, domain: domain)
                }
                Task { @MainActor in self?.merge(services, ofType: serviceType) }
            }
            browser.stateUpdateHandler = { @Sendable [weak self] state in
                // Un navigateur en échec (permission « réseau local » refusée,
                // mDNS indisponible) ne se répare pas tout seul : on le retire
                // et le balayage du sous-réseau prend le relais.
                guard case .failed = state else { return }
                Task { @MainActor in self?.drop(browserOfType: serviceType) }
            }
            browser.start(queue: .main)
            browsers[serviceType] = browser
        }
    }

    func stopBonjour() {
        for browser in browsers.values { browser.cancel() }
        browsers.removeAll()
        resolving.removeAll()
        // On oublie les résolutions pour les refaire au prochain démarrage (une
        // IP change), mais on garde `found` : l'utilisateur est peut-être en
        // train de choisir dans la liste au moment où l'écran se referme.
        resolvedByService.removeAll()
    }

    private func drop(browserOfType type: String) {
        browsers[type]?.cancel()
        browsers[type] = nil
    }

    private func merge(_ services: [BonjourService], ofType type: String) {
        let current = Set(services)
        // Retrait de ce qui a disparu — mais seulement pour le type concerné :
        // chaque navigateur ne voit que ses propres services.
        for (service, url) in resolvedByService where service.type == type && !current.contains(service) {
            resolvedByService[service] = nil
            if !scanned.contains(url) {
                found.removeAll { $0.url == url }
            }
        }
        for service in current where resolvedByService[service] == nil && !resolving.contains(service) {
            resolving.insert(service)
            Task { await self.resolveAndAdd(service) }
        }
    }

    private func resolveAndAdd(_ service: BonjourService) async {
        defer { resolving.remove(service) }
        guard let url = await Self.resolve(service) else { return }
        let identified = await Self.probe(url, session: bonjourSession)
        // Un service générique doit prouver qu'il est bien notre serveur.
        guard let server = identified ?? (service.isOurs ? FoundServer(name: service.name, url: url) : nil) else {
            return
        }
        resolvedByService[service] = url
        insert(server)
    }

    // MARK: - Balayage du sous-réseau

    func scanSubnet() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        // Pas d'adresse privée = pas de Wi-Fi (ou données cellulaires seules) :
        // il n'y a rien à balayer, et l'écran d'accueil de la découverte dit
        // déjà quoi faire. On sort sans bruit plutôt que d'inventer une erreur.
        let prefixes = Self.localPrefixes()
        guard !prefixes.isEmpty else { return }

        // 1,2 s : sur un LAN, un hôte qui n'a pas répondu dans ce délai n'est
        // pas là (l'ARP a déjà échoué). Plus long multiplierait la durée totale.
        let session = Self.probeSession(timeout: 1.2)
        defer { session.finishTasksAndInvalidate() }

        // Deux passes : la quasi-totalité des installations tourne sur 8099, on
        // ne paie les autres ports que si la première passe ne trouve rien.
        await sweep(prefixes: prefixes, ports: [Self.defaultPort], session: session)
        if found.isEmpty && !Task.isCancelled {
            await sweep(prefixes: prefixes, ports: Self.fallbackPorts, session: session)
        }
    }

    private func sweep(prefixes: [String], ports: [Int], session: URLSession) async {
        var targets: [URL] = []
        for port in ports {
            for prefix in prefixes {
                for host in 1...254 {
                    if let url = URL(string: "http://\(prefix).\(host):\(port)") {
                        targets.append(url)
                    }
                }
            }
        }
        guard !targets.isEmpty else { return }

        // Concurrence bornée : lancer 254 requêtes d'un coup sature la pile
        // réseau du téléphone et fait expirer des hôtes qui auraient répondu.
        let width = 32
        await withTaskGroup(of: FoundServer?.self) { group in
            var next = 0
            while next < min(width, targets.count) {
                let target = targets[next]
                next += 1
                group.addTask { await Self.probe(target, session: session) }
            }
            while let outcome = await group.next() {
                if let server = outcome {
                    scanned.insert(server.url)
                    insert(server)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                if next < targets.count {
                    let target = targets[next]
                    next += 1
                    group.addTask { await Self.probe(target, session: session) }
                }
            }
        }
    }

    private func insert(_ server: FoundServer) {
        guard !found.contains(where: { $0.url == server.url }) else { return }
        found.append(server)
    }

    // MARK: - Sondes (hors MainActor)

    /// Un serveur répond `{"ok":true}` sur /healthz. On lit ensuite la marque
    /// dans /api/state pour afficher un nom parlant plutôt qu'une IP nue.
    nonisolated private static func probe(_ base: URL, session: URLSession) async -> FoundServer? {
        guard await ping(base.appending(path: "healthz"), session: session) else { return nil }
        let brand = await brandName(base.appending(path: "api/state"), session: session)
        return FoundServer(name: brand ?? label(for: base), url: base)
    }

    nonisolated private static func ping(_ url: URL, session: URLSession) async -> Bool {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200
        else { return false }
        // Deux champs à lire : un modèle Codable serait plus de cérémonie que
        // de code, et n'importe quel serveur peut répondre 200 sur /healthz.
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let payload = json as? [String: Any] else { return false }
        return payload["ok"] as? Bool == true
    }

    nonisolated private static func brandName(_ url: URL, session: URLSession) async -> String? {
        guard let (data, _) = try? await session.data(from: url) else { return nil }
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let payload = json as? [String: Any],
              let brand = payload["brand"] as? [String: Any],
              let name = (brand["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        return name
    }

    nonisolated private static func label(for url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }

    nonisolated private static func probeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        // Le serveur est sur le LAN : laisser une requête partir en cellulaire
        // enverrait un balayage d'adresses privées chez l'opérateur, pour rien.
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }

    // MARK: - Résolution Bonjour (hors MainActor)

    /// Bonjour rend un point de terminaison symbolique ; il faut ouvrir une
    /// connexion pour obtenir l'adresse et le port réels, puis en faire une URL.
    nonisolated private static func resolve(_ service: BonjourService, timeout: TimeInterval = 4) async -> URL? {
        let endpoint = NWEndpoint.service(
            name: service.name,
            type: service.type,
            domain: service.domain,
            interface: nil
        )
        let queue = DispatchQueue(label: "multitv.bonjour.resolve")
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            let once = ResolveOnce(continuation)
            let connection = NWConnection(to: endpoint, using: .tcp)
            connection.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    let url = httpURL(from: connection.currentPath?.remoteEndpoint)
                    connection.cancel()
                    Task { await once.finish(url) }
                case .failed, .cancelled:
                    Task { await once.finish(nil) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            // Garde-fou : un service annoncé puis disparu ne fait jamais
            // basculer la connexion, elle resterait « preparing » à vie.
            queue.asyncAfter(deadline: .now() + timeout) {
                connection.cancel()
                Task { await once.finish(nil) }
            }
        }
    }

    nonisolated private static func httpURL(from endpoint: NWEndpoint?) -> URL? {
        guard let endpoint, case .hostPort(let host, let port) = endpoint else { return nil }
        let number = Int(port.rawValue)
        switch host {
        case .ipv4(let address):
            // La description porte parfois un suffixe %interface.
            let text = "\(address)".split(separator: "%").first.map(String.init) ?? ""
            return URL(string: "http://\(text):\(number)")
        case .name(let name, _):
            var text = name
            while text.hasSuffix(".") { text.removeLast() }
            return URL(string: "http://\(text):\(number)")
        case .ipv6:
            // Les adresses de lien-local traînent un identifiant de zone que
            // les URL ne savent pas porter, et le serveur écoute en IPv4.
            return nil
        @unknown default:
            return nil
        }
    }

    // MARK: - Adresses locales

    /// Préfixe /24 de chaque interface Wi-Fi / Ethernet active.
    ///
    /// On se limite aux plages privées : sonder 254 adresses publiques depuis
    /// un téléphone n'a aucun sens et ressemble à un scan de ports. On ignore
    /// aussi le cellulaire (`pdp_ip*`) et les VPN (`utun*`) — il n'y a pas de
    /// serveur au bout, seulement de la latence.
    nonisolated private static func localPrefixes() -> [String] {
        var prefixes: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard interface.ifa_flags & UInt32(IFF_UP) != 0,
                  interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: interface.ifa_name).hasPrefix("en")
            else { continue }

            let raw = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            let host = UInt32(bigEndian: raw)
            let octets = [(host >> 24) & 255, (host >> 16) & 255, (host >> 8) & 255]
            guard isPrivate(octets) else { continue }

            let prefix = octets.map { String($0) }.joined(separator: ".")
            if !prefixes.contains(prefix) { prefixes.append(prefix) }
        }
        return prefixes
    }

    nonisolated private static func isPrivate(_ octets: [UInt32]) -> Bool {
        switch (octets[0], octets[1]) {
        case (10, _): return true
        case (192, 168): return true
        case (172, 16...31): return true
        default: return false
        }
    }
}
