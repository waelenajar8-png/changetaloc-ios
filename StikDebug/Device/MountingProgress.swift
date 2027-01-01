//
//  MountingProgress.swift
//  StikDebug
//

import Foundation
import idevice

final class MountingProgress: ObservableObject {
    static let shared = MountingProgress()

    @Published private(set) var mountingThread: Thread?
    @Published private(set) var coolisMounted: Bool = false

    private let mountCheckLock = NSLock()
    private var mountCheckInProgress = false
    private let mountLock = NSLock()
    private var mountInProgress = false

    private init() {}

    func checkforMounted() {
        guard TunnelManager.shared.isConnected else { return }

        mountCheckLock.lock()
        guard !mountCheckInProgress else {
            mountCheckLock.unlock()
            return
        }
        mountCheckInProgress = true
        mountCheckLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let status = checkMountStatus()

            self.mountCheckLock.lock()
            self.mountCheckInProgress = false
            self.mountCheckLock.unlock()

            DispatchQueue.main.async {
                if status != .unreachable {
                    self.coolisMounted = status == .mounted
                    if status == .mounted { FirstConnection.markDone() }
                }
            }
        }
    }

    func pubMount() {
        guard TunnelManager.shared.isConnected, DeveloperDiskImageService.filesAreReady else { return }

        mountLock.lock()
        guard !mountInProgress else {
            mountLock.unlock()
            return
        }
        mountInProgress = true
        mountLock.unlock()

        let thread = Thread { [weak self] in
            self?.mount()
        }
        thread.qualityOfService = .background
        thread.name = "mounting"
        DispatchQueue.main.async {
            self.mountingThread = thread
        }
        thread.start()
    }

    private func mount() {
        switch checkMountStatus() {
        case .mounted:
            finishMount {
                self.coolisMounted = true
                FirstConnection.markDone()
            }
            return
        case .unreachable:
            finishMount()
            return
        case .notMounted:
            break
        }

        guard isPairing() else {
            finishMount()
            return
        }

        let mountError = mountDeveloperDiskImage(from: DeveloperDiskImageService.directoryURL.path)
        let mounted = mountError == nil || checkMountStatus() == .mounted
        finishMount {
            if mounted {
                self.coolisMounted = true
                FirstConnection.markDone()
                self.checkforMounted()
            } else if let mountError {
                LogManager.shared.addErrorLog("Failed to mount DDI: \(mountError)")
                // Quand le détail nomme la panne (mode développeur éteint, iPhone verrouillé, liaison refusée), on donne le conseil
                // de CETTE panne. Sinon : la préparation demande Internet (signature Apple), elle échoue en mode avion.
                // Avant la relecture du 30 déc. 2026 : « a besoin d'Internet » pour toutes les pannes, le vrai motif restait en anglais.
                let known = ConnectionDiagnostics.knownProblem(NSError(domain: "StikDebug", code: -1, userInfo: [NSLocalizedDescriptionKey: mountError]))
                let advice = known.map { ConnectionDiagnosis(problem: $0, isLocal: true).message }
                    ?? "Cette étape a besoin d'Internet : connecte l'iPhone à un Wi-Fi (sans mode avion), laisse le VPN activé dans WireGuard, puis touche Réessayer."
                showAlert(title: "Préparation de l'iPhone impossible", message: advice + "\n\nDétail : " + mountError, showOk: true, showTryAgain: true) { shouldTryAgain in
                    if shouldTryAgain {
                        self.pubMount()
                    }
                }
            }
        }
    }

    private func finishMount(_ completion: @escaping () -> Void = {}) {
        DispatchQueue.main.async {
            self.mountingThread = nil
            self.mountLock.lock()
            self.mountInProgress = false
            self.mountLock.unlock()
            completion()
        }
    }
}

func isPairing() -> Bool {
    let pairingPath = PairingFileStore.prepareURL().path
    var pairingFile: RpPairingFileHandle?
    let error = rp_pairing_file_read(pairingPath, &pairingFile)
    if error != nil {
        return false
    }
    rp_pairing_file_free(pairingFile)
    return true
}
