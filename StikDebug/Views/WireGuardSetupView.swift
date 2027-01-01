//
//  WireGuardSetupView.swift
//  ChangeTaLoc
//
//  Mise en place du VPN WireGuard en 3 gestes (remplace LocalDevVPN, retiré de l'App Store en décembre 2026).
//

import SwiftUI
import UIKit

struct WireGuardSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var configURL: URL? = LoopbackServer.configFileURL()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, "Installe WireGuard", "L'app VPN officielle, gratuite sur l'App Store.") {
                        Link(destination: LoopbackServer.wireGuardAppStoreURL) {
                            Label("Ouvrir WireGuard dans l'App Store", systemImage: "arrow.down.app")
                        }
                    }
                    step(2, "Ajoute la configuration ChangeTaLoc", "Touche le bouton, puis choisis WireGuard dans la liste. Dans WireGuard, touche « Autoriser » pour ajouter le VPN.") {
                        if let configURL {
                            ShareLink(item: configURL) {
                                Label("Ajouter à WireGuard", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    step(3, "Active « ChangeTaLoc » dans WireGuard", "Allume l'interrupteur à côté de ChangeTaLoc, puis reviens ici.") {
                        EmptyView()
                    }
                } footer: {
                    Text("Le VPN reste sur ton iPhone : il sert juste à ce que ChangeTaLoc se connecte à ton propre iPhone. Laisse ChangeTaLoc ouverte (ou en arrière-plan) pendant que tu changes ta position.")
                }

                Section {
                    Button {
                        openLocalDevVPN()
                    } label: {
                        Label("Ouvrir LocalDevVPN (si tu l'as encore)", systemImage: "network")
                    }
                } footer: {
                    Text("Tu avais LocalDevVPN (ancienne app) ? Tant qu'elle marche chez toi, tu peux la garder. Elle n'est plus sur l'App Store : au moindre souci, passe à WireGuard avec les 3 étapes ci-dessus.")
                }
            }
            .navigationTitle("Activer le VPN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminé") { dismiss() }
                }
            }
            .onAppear {
                LoopbackServer.start()
                if configURL == nil { configURL = LoopbackServer.configFileURL() }
            }
        }
    }

    @ViewBuilder
    private func step<Content: View>(_ number: Int, _ title: String, _ detail: String, @ViewBuilder action: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.yellow))
                    .foregroundStyle(.black)
                Text(title).font(.headline)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            action()
        }
        .padding(.vertical, 4)
    }
}

/// LocalDevVPN, pour ceux qui l'ont encore : ouvre l'app, sinon l'écran WireGuard reste la voie à suivre.
func openLocalDevVPN() {
    let callbackScheme = ProcessInfo.processInfo.environment["LC_HOME_PATH"] != nil ? "livecontainer" : "stikdebug"
    guard let url = URL(string: "localdevvpn://enable?scheme=\(callbackScheme)") else { return }
    UIApplication.shared.open(url, options: [:], completionHandler: nil)
}
