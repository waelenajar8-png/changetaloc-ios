import Darwin
import Foundation
import Network

/// Vrai dès que l'iPhone a été préparé une fois (image développeur montée). La toute première
/// préparation demande Internet (téléchargement + signature Apple) : impossible en mode avion,
/// donc la première connexion doit se faire en Wi-Fi.
enum FirstConnection {
    static let key = "ctlDidMountOnce"
    static var done: Bool { UserDefaults.standard.bool(forKey: key) }
    static func markDone() { UserDefaults.standard.set(true, forKey: key) }
}

struct ConnectionDiagnosis: Equatable {
    enum Problem {
        case pairingFile, invalidAddress, pairingRejected, deviceLocked, developerMode
        case developerService, cellular, networkUnavailable, noVPN, vpnUnresponsive, serviceUnreachable, unknown
    }

    let problem: Problem
    let isLocal: Bool

    var title: String {
        switch problem {
        case .pairingFile: return String(localized: "Liaison avec l'iPhone manquante")
        case .invalidAddress: return String(localized: "Adresse invalide")
        case .pairingRejected: return String(localized: "Liaison avec l'iPhone refusée")
        case .deviceLocked: return String(localized: "iPhone verrouillé")
        case .developerMode: return String(localized: "Mode développeur désactivé")
        case .developerService: return String(localized: "Service développeur indisponible")
        case .cellular: return FirstConnection.done ? String(localized: "Connecte-toi à un Wi-Fi") : String(localized: "Première connexion en Wi-Fi")
        case .networkUnavailable: return String(localized: "Désactive le mode avion")
        case .noVPN: return String(localized: "Active le VPN (WireGuard)")
        case .vpnUnresponsive: return String(localized: "Le VPN ne répond pas")
        case .serviceUnreachable: return String(localized: "iPhone injoignable")
        case .unknown: return String(localized: "Connexion impossible")
        }
    }

    var systemImage: String {
        switch problem {
        case .pairingFile, .pairingRejected: return "doc.badge.xmark"
        case .invalidAddress: return "network"
        case .deviceLocked: return "lock.fill"
        case .developerMode: return "hammer.fill"
        case .developerService: return "externaldrive.badge.exclamationmark"
        case .cellular: return "wifi"
        case .networkUnavailable: return "airplane"
        case .noVPN, .vpnUnresponsive: return "shield.slash"
        case .serviceUnreachable: return "antenna.radiowaves.left.and.right.slash"
        case .unknown: return "exclamationmark.triangle"
        }
    }

    var hasSimpleError: Bool { problem != .unknown }

    var canConnectVPN: Bool { isLocal && (problem == .noVPN || problem == .vpnUnresponsive) }

    var detectedSummary: String? {
        switch problem {
        case .cellular: return "Réseau mobile (4G/5G)"
        case .networkUnavailable: return "Ni Wi-Fi ni réseau mobile"
        case .noVPN: return "VPN désactivé"
        case .unknown: return nil
        default: return title
        }
    }

    var message: String {
        switch problem {
        case .pairingFile, .pairingRejected:
            if #available(iOS 27.0, *) {
                return String(localized: "Touche « Associer cet iPhone » ci-dessous : ça se fait sur l'iPhone, sans ordinateur (Wi-Fi et VPN activés).")
            }
            return String(localized: "Rebranche ton iPhone à l'ordinateur et relance l'assistant ChangeTaLoc pour refaire la liaison.")
        case .invalidAddress:
            return String(localized: "Utilise « Réparer la connexion » dans Réglages.")
        case .deviceLocked:
            return String(localized: "Déverrouille l'iPhone et réessaie.")
        case .developerMode:
            return String(localized: "Active le mode développeur dans Réglages > Confidentialité et sécurité, puis redémarre l'iPhone comme demandé.")
        case .developerService:
            return String(localized: "Vérifie que le mode développeur est activé, puis réessaie. Si ça continue, utilise « Réparer la connexion » dans Réglages.")
        case .cellular:
            if !FirstConnection.done {
                return String(localized: "La première connexion doit se faire en Wi-Fi : connecte l'iPhone à un Wi-Fi, laisse le VPN ChangeTaLoc activé dans WireGuard et touche Réessayer.")
            }
            return String(localized: "En 4G ou 5G, la connexion ne passe pas : connecte l'iPhone à un Wi-Fi, laisse « ChangeTaLoc » activé dans WireGuard et touche Réessayer. Une fois ta position changée, elle reste, même en 4G ou 5G.")
        case .networkUnavailable:
            return String(localized: "Désactive le mode avion (glisse depuis le coin en haut à droite), puis reviens ici.")
        case .noVPN:
            return String(localized: "Ouvre WireGuard, active « ChangeTaLoc », puis reviens ici et réessaie. Pas encore installé ? Touche « Activer le VPN ». a-Shell mini est ouvert ? Ferme-le : il se sert du même VPN.")
        case .vpnUnresponsive:
            return String(localized: "Ferme a-Shell mini s'il est ouvert (il se sert du même VPN). Puis, dans WireGuard, désactive et réactive « ChangeTaLoc », reviens ici et réessaie.")
        case .serviceUnreachable:
            return isLocal
                ? String(localized: "L'iPhone ne répond pas. Redémarre-le, réactive le VPN dans WireGuard, rouvre ChangeTaLoc et réessaie.")
                : String(localized: "L'iPhone ne répond pas. Redémarre-le, réactive le VPN dans WireGuard, rouvre ChangeTaLoc et réessaie.")
        case .unknown:
            return String(localized: "Déverrouille l'iPhone et réessaie. Si l'erreur continue, redémarre l'iPhone.")
        }
    }
}

enum ConnectionDiagnostics {
    struct NetworkConditions {
        let wifi: Bool
        let cellular: Bool
    }

    enum Stage: String {
        case pairingFile, targetAddress, tunnel
    }

    static func annotate(_ error: NSError, stage: Stage, targetIP: String, port: UInt16? = nil) -> NSError {
        var info = error.userInfo
        info["ConnectionStage"] = stage.rawValue
        info["ConnectionTargetIP"] = targetIP
        if let port { info["ConnectionPort"] = Int(port) }
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }

    static func diagnose(_ error: NSError, targetIP: String) -> ConnectionDiagnosis {
        let target = error.userInfo["ConnectionTargetIP"] as? String ?? targetIP
        let isLocal = target == DeviceConnectionContext.defaultTargetIPAddress
        if let problem = knownProblem(error) {
            return ConnectionDiagnosis(problem: problem, isLocal: isLocal)
        }
        let port = (error.userInfo["ConnectionPort"] as? Int).flatMap(UInt16.init(exactly:))
        let conditions = isLocal ? networkConditions() : nil
        let usesCellular = conditions.map { $0.cellular && !$0.wifi } ?? false
        let interfaces = isLocal ? activeTunnelAddresses() : nil
        let loopback = interfaces.map { !$0.isEmpty && testLoopback(targetIP: target, interfaces: $0) }
        let reachable = port.map { testService(targetIP: target, port: $0) }
        return assessment(isLocal: isLocal, cellular: usesCellular, hasVPN: interfaces.map { !$0.isEmpty }, loopback: loopback, reachable: reachable, networkUnavailable: conditions.map { !$0.wifi && !$0.cellular } ?? false)
    }

    static func knownProblem(_ error: NSError) -> ConnectionDiagnosis.Problem? {
        if error.userInfo["ConnectionStage"] as? String == Stage.pairingFile.rawValue { return .pairingFile }
        if error.userInfo["ConnectionStage"] as? String == Stage.targetAddress.rawValue { return .invalidAddress }
        let detail = error.localizedDescription.lowercased()
        if pairingRejected(in: detail) { return .pairingRejected }
        if detail.contains("devicelocked") || detail.contains("device locked") || detail.contains("passwordprotected") { return .deviceLocked }
        if detail.contains("developermodenotenabled") || detail.contains("developer mode is not enabled") { return .developerMode }
        if detail.contains("servicenotfound") || detail.contains("service not found") || detail.contains("imagenotmounted") || detail.contains("image not mounted") { return .developerService }
        return nil
    }

    /// Texte d'erreur qui veut dire « l'iPhone refuse la liaison » (jumelage à refaire). Sert au bandeau de la carte
    /// et au message d'une téléportation ratée (erreur 4).
    static func pairingRejected(in text: String) -> Bool {
        let detail = text.lowercased()
        return detail.contains("invalidhostid") || detail.contains("invalid host id") || detail.contains("pairverifyfailed")
    }

    static func assessment(isLocal: Bool, cellular: Bool, hasVPN: Bool?, loopback: Bool?, reachable: Bool?, networkUnavailable: Bool = false) -> ConnectionDiagnosis {
        let problem: ConnectionDiagnosis.Problem
        if reachable == true {
            problem = .unknown
        } else if !isLocal {
            problem = reachable == false ? .serviceUnreachable : .unknown
        } else if hasVPN == false {
            problem = networkUnavailable ? .networkUnavailable : .noVPN
        } else if hasVPN == true && loopback == false {
            // VPN allumé mais qui ne répond pas. En 4G/5G sans Wi-Fi, c'est le cas normal depuis WireGuard (constat du
            // 12 déc. 2026) : le bon conseil est « passe en Wi-Fi », pas « ferme a-Shell et rallume le VPN ».
            problem = networkUnavailable ? .networkUnavailable : (cellular ? .cellular : .vpnUnresponsive)
        } else if cellular {
            problem = .cellular
        } else if loopback == true && reachable == false {
            problem = .serviceUnreachable
        } else {
            problem = .unknown
        }
        return ConnectionDiagnosis(problem: problem, isLocal: isLocal)
    }

    static func connectedNotice(targetIP: String, conditions: NetworkConditions?) -> String? {
        guard targetIP == DeviceConnectionContext.defaultTargetIPAddress,
              let conditions, !conditions.wifi, !conditions.cellular else { return nil }
        return String(localized: "Connecté en mode avion. Tu peux maintenant désactiver le mode avion : ChangeTaLoc reste connecté.")
    }

    static func networkConditions() -> NetworkConditions? {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "com.stik.connectionNetworkCheck")
        let completion = DispatchSemaphore(value: 0)
        var conditions: NetworkConditions?
        monitor.pathUpdateHandler = { path in
            conditions = NetworkConditions(wifi: path.usesInterfaceType(.wifi), cellular: path.usesInterfaceType(.cellular))
            completion.signal()
        }
        monitor.start(queue: queue)
        _ = completion.wait(timeout: .now() + 0.5)
        monitor.cancel()
        return queue.sync { conditions }
    }

    private static func activeTunnelAddresses() -> Set<in_addr_t>? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var addresses: Set<in_addr_t> = []
        var current = first
        while let interface = current {
            defer { current = interface.pointee.ifa_next }
            guard String(cString: interface.pointee.ifa_name).hasPrefix("utun"),
                  interface.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = interface.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            addresses.insert(UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr)
        }
        return addresses
    }

    private static func testLoopback(targetIP: String, interfaces: Set<in_addr_t>) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = UInt8(AF_INET)
        let bindResult = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return false }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let portResult = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard portResult == 0 else { return false }
        var peer = sockaddr_in()
        peer.sin_len = local.sin_len
        peer.sin_family = local.sin_family
        peer.sin_port = local.sin_port
        guard targetIP.withCString({ inet_pton(AF_INET, $0, &peer.sin_addr) }) == 1 else { return false }
        let connectResult = withUnsafePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard connectResult == 0 else { return false }
        let addressResult = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard addressResult == 0, interfaces.contains(local.sin_addr.s_addr) else { return false }
        // LocalDevVPN swaps IP addresses without swapping ports; equal ports return the packet to this socket.
        let nonce = Data(UUID().uuidString.utf8)
        guard nonce.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }) == nonce.count else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 1000) > 0, descriptor.revents & Int16(POLLIN) != 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: 128)
        let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        guard count == nonce.count else { return false }
        return Data(buffer.prefix(count)) == nonce
    }

    private static func testService(targetIP: String, port: UInt16) -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let queue = DispatchQueue(label: "com.stik.connectionServiceCheck")
        let completion = DispatchSemaphore(value: 0)
        let connection = NWConnection(host: NWEndpoint.Host(targetIP), port: endpointPort, using: .tcp)
        var reachable = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                reachable = true
                completion.signal()
            case .failed:
                completion.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        _ = completion.wait(timeout: .now() + 1.5)
        connection.cancel()
        return queue.sync { reachable }
    }
}

/// Message affiché quand un changement de position échoue : ce qui se passe et quoi faire, selon le numéro d'erreur.
/// Les numéros sont ceux de `LocationSimulationStatus` (IdeviceFFIBridge.swift) : 2 = fichier de jumelage illisible,
/// 3 = iPhone injoignable par le VPN, 4 = liaison refusée par l'iPhone, 9 et 10 = service de position pas encore prêt,
/// 11 = position refusée.
/// Avant (audit du 24 déc. 2026) : le même message pour toutes les erreurs, « vérifie que le VPN est activé ».
enum LocationFailureMessage {
    static func text(code: Int32) -> String {
        switch code {
        case 2:
            return "ChangeTaLoc ne retrouve pas la liaison avec ton iPhone (erreur 2). En iOS 27 : Réglages › « Associer cet iPhone ». Sinon : rebranche l'iPhone à l'ordinateur et relance l'assistant ChangeTaLoc."
        case 3:
            return "ChangeTaLoc n'arrive pas à joindre ton iPhone (erreur 3). 1) Reste en Wi-Fi, pas en 4G. 2) Dans WireGuard, éteins puis rallume « ChangeTaLoc ». 3) Ferme a-Shell mini s'il est ouvert. Puis réessaie."
        case 4:
            return "Ton iPhone refuse la liaison avec ChangeTaLoc (erreur 4) : elle est à refaire. En iOS 27 : Réglages › « Associer cet iPhone ». Sinon : rebranche l'iPhone à l'ordinateur et relance l'assistant ChangeTaLoc."
        case 9, 10:
            return "La connexion à ton iPhone n'est pas encore prête (erreur \(code)). Reste en Wi-Fi, déverrouille l'iPhone, attends 30 secondes, puis réessaie. Si ça continue : Réglages › « Réparer la connexion »."
        case 11:
            return "La position n'a pas pu être envoyée (erreur 11). Réessaie. Si ça continue, redémarre l'iPhone."
        default:
            return "Impossible de changer la position (erreur \(code)). Vérifie que « ChangeTaLoc » est activé dans WireGuard, puis utilise « Réparer la connexion » dans Réglages."
        }
    }
}
