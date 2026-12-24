//
//  StikDebugApp.swift
//  StikDebug
//
//  Created by Stephen on 3/26/25.
//

import SwiftUI

@main
struct StikDebugApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var shouldAttemptTunnelReconnect = false
    @State private var backgroundSince: Date?

    init() {
        AppBootstrapper.configure()
        // Répond au VPN WireGuard (remplace LocalDevVPN, retiré de l'App Store) : avant toute connexion à l'iPhone.
        LoopbackServer.start()
    }

    var body: some Scene {
        WindowGroup {
            AccountGateView()
                .task {
                    // À l'ouverture de l'app, la liaison avec l'iPhone démarre toute seule, sans fenêtre d'erreur.
                    // Avant, elle ne démarrait qu'au retour d'arrière-plan : à froid, le bandeau restait sur
                    // « iPhone non connecté » jusqu'à ce que le client touche « Réessayer ».
                    startTunnelInBackground(showErrorUI: false)
                    await downloadMissingDeveloperDiskImageFiles()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    handleScenePhaseChange(newPhase)
                }
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            shouldAttemptTunnelReconnect = true
            backgroundSince = Date()
        case .active:
            // Longtemps en arrière-plan sans rester actif : iOS a pu reprendre la prise du serveur WireGuard.
            if let since = backgroundSince, Date().timeIntervalSince(since) > 300 {
                LoopbackServer.restart()
            } else {
                LoopbackServer.start()
            }
            backgroundSince = nil
            if shouldAttemptTunnelReconnect {
                shouldAttemptTunnelReconnect = false
                startTunnelInBackground(showErrorUI: false)
            }
        default:
            break
        }
    }

    private func downloadMissingDeveloperDiskImageFiles() async {
        do {
            try await DeveloperDiskImageService.shared.downloadMissingFiles()
            MountingProgress.shared.pubMount()
        } catch {
            await MainActor.run {
                showAlert(
                    title: "Téléchargement impossible",
                    message: "Les fichiers nécessaires n'ont pas pu être téléchargés. Connecte-toi à Internet puis rouvre l'app. (\(error.localizedDescription))",
                    showOk: true
                )
            }
        }
    }
}
