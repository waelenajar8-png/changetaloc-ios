import SwiftUI
import UIKit

struct DeviceConnectionStatusView: View {
    @ObservedObject private var tunnel = TunnelManager.shared
    @State private var didCopy = false
    @State private var showWireGuardSetup = false
    @State private var showPairing = false
    var isReadingApps = false
    var hasConfirmedApps = true
    var errorMessage: String?

    private var isWorking: Bool { tunnel.isStarting || isReadingApps }

    private var errorDetail: String? {
        tunnel.lastError.map { "Code \($0.code): \($0.localizedDescription)" } ?? errorMessage
    }

    private var diagnosis: ConnectionDiagnosis? {
        tunnel.lastError == nil ? nil : tunnel.lastDiagnosis
    }

    private var title: String {
        if tunnel.isStarting { return "Connexion à l'iPhone…" }
        if let diagnosis { return diagnosis.title }
        if !tunnel.isConnected { return "iPhone non connecté" }
        if isReadingApps { return "Connexion à l'iPhone…" }
        if errorMessage != nil { return "Erreur de connexion" }
        if !hasConfirmedApps { return "Connexion incomplète" }
        return "iPhone connecté"
    }

    private var diagnosisSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            if !isWorking, let diagnosis {
                Text(diagnosis.message)
                    .font(.subheadline)
            } else if !isWorking, !tunnel.isConnected {
                // Cause encore inconnue : on donne quand même les deux gestes qui règlent presque tout.
                Text(FirstConnection.done
                     ? "Vérifie que le VPN ChangeTaLoc est activé dans WireGuard. En 4G/5G, connecte-toi à un Wi-Fi le temps de la connexion, puis touche Réessayer."
                     : "Vérifie que le VPN ChangeTaLoc est activé dans WireGuard. La première connexion se fait en Wi-Fi.")
                    .font(.subheadline)
            }
            if !isWorking, !tunnel.isConnected || diagnosis != nil {
                Button {
                    TunnelManager.shared.restart()
                } label: {
                    Label("Réessayer", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isWorking {
                ProgressView()
            } else {
                Image(systemName: diagnosis?.systemImage ?? (tunnel.isConnected && errorMessage == nil ? "checkmark.circle" : "exclamationmark.circle"))
                    .foregroundStyle(tunnel.isConnected && errorMessage == nil ? .green : .orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                diagnosisSummary
                // Cause encore inconnue : le texte dit de vérifier le VPN, donc le bouton d'aide WireGuard est là aussi
                // (avant, il n'apparaissait qu'une fois la cause « VPN » trouvée).
                if !isWorking, diagnosis?.canConnectVPN == true || (diagnosis == nil && !tunnel.isConnected) {
                    Button { showWireGuardSetup = true } label: {
                        Text("Activer le VPN (WireGuard)")
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Explique comment activer le VPN WireGuard")
                }
                if #available(iOS 27.0, *), !isWorking, diagnosis?.problem == .pairingFile || diagnosis?.problem == .pairingRejected {
                    Button { showPairing = true } label: {
                        Text("Associer cet iPhone")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                    .buttonStyle(.borderless)
                }
                if !isWorking, tunnel.isConnected, errorMessage == nil, let notice = tunnel.connectionNotice {
                    Text(notice)
                        .font(.subheadline)
                }
                if !isWorking, diagnosis?.hasSimpleError != true, let detail = errorDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if !isWorking, let detail = errorDetail {
                Button {
                    let diagnostics = connectionDiagnosticDetails().components(separatedBy: "\n").joined(separator: ", ")
                    let detected = diagnosis?.detectedSummary.map { "Detected: \($0)\n" } ?? ""
                    UIPasteboard.general.string = "Erreur ChangeTaLoc :\n\(detail)\n\(detected)v\(diagnostics)"
                    didCopy = true
                } label: {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(didCopy ? "Erreur copiée" : "Copier l’erreur")
                .task(id: didCopy) {
                    guard didCopy else { return }
                    try? await Task.sleep(for: .seconds(1.2))
                    guard !Task.isCancelled else { return }
                    didCopy = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            tunnel.refreshDiagnosis()
        }
        .onChange(of: errorDetail) { _, _ in didCopy = false }
        .sheet(isPresented: $showWireGuardSetup) { WireGuardSetupView() }
        .sheet(isPresented: $showPairing, onDismiss: { TunnelManager.shared.restart() }) {
            NavigationStack { OnDevicePairingView(service: OnDevicePairingService.shared) }
        }
    }
}
