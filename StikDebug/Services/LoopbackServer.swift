//
//  LoopbackServer.swift
//  ChangeTaLoc
//
//  L'app répond elle-même au VPN WireGuard, pour que l'iPhone puisse se parler à lui-même (10.7.0.1).
//  LocalDevVPN faisait ça tout seul, mais il a été retiré de l'App Store (décembre 2026). WireGuard ne sait pas
//  renvoyer les paquets vers l'iPhone : c'est l'app qui joue le serveur WireGuard sur 127.0.0.1:51820 et renvoie
//  chaque paquet avec l'expéditeur et le destinataire inversés (em_proxy de SideStore, AGPL-3.0, même licence que l'app).
//  Les clés sont celles d'em_proxy, publiques exprès : le tunnel ne transporte que les paquets de cet iPhone vers lui-même.
//  LocalDevVPN, là où il est encore installé, continue de marcher : le serveur ne le gêne pas.
//

import Foundation

@_silgen_name("start_emotional_damage")
private func em_proxy_start(_ bindAddress: UnsafePointer<CChar>) -> Int32

@_silgen_name("stop_emotional_damage")
private func em_proxy_stop() -> Int32

enum LoopbackServer {
    static let bindAddress = "127.0.0.1:51820"
    private static let lock = NSLock()
    private static var running = false

    /// Fichier à importer dans WireGuard (tunnel « ChangeTaLoc »). Même tunnel que SideStore.conf, sans
    /// PersistentKeepalive : quand l'app est fermée, WireGuard n'insiste pas toutes les 25 secondes.
    static let configFileName = "ChangeTaLoc.conf"
    static let config = """
    [Interface]
    PrivateKey = AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=
    Address = 10.7.0.10/24

    [Peer]
    PublicKey = kHDoekeYhBvfW9a9UQ+UCmpbG423eejTjcjW+DT+JF0=
    AllowedIPs = 10.7.0.1/32
    Endpoint = 127.0.0.1:51820

    """

    static let wireGuardAppStoreURL = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!

    /// Démarre le serveur (sans effet s'il tourne déjà).
    static func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        let result = bindAddress.withCString { em_proxy_start($0) }
        running = result == 0
        if result != 0 {
            NSLog("[loopback] démarrage impossible (\(result)) : un autre app écoute peut-être déjà sur \(bindAddress)")
        }
    }

    /// Relance le serveur : après un long passage en arrière-plan, iOS peut avoir repris sa prise réseau.
    static func restart() {
        lock.lock()
        if running {
            _ = em_proxy_stop()
            running = false
        }
        lock.unlock()
        start()
    }

    /// Le fichier de configuration, écrit dans les fichiers temporaires pour le partager vers WireGuard.
    static func configFileURL() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(configFileName)
        do {
            try config.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            NSLog("[loopback] fichier WireGuard non écrit : \(error.localizedDescription)")
            return nil
        }
    }
}
