# Seulement pour l'essai sur iPhone simulé (jamais dans l'app livrée) : compte ouvert, position simulée acceptée, et un scénario par écran (ESSAI=…).
def ed(f, pairs):
    s = open(f).read()
    for a, b in pairs:
        assert s.count(a) == 1, (f, s.count(a), a[:80]); s = s.replace(a, b)
    open(f, "w").write(s)
ed("StikDebug/Services/AccountStore.swift", [("    func start() {\n", "    func start() {\n        state = .allowed; status = \"active\"; return\n")])
import glob, re
for f in glob.glob("StikDebug/**/*.swift", recursive=True):
    t = open(f).read(); u = re.sub(r"\b\w+\??\.request(Always|WhenInUse)Authorization\(\)", "()", t)
    if u != t: open(f, "w").write(u)
ed("StikDebug/Services/AppExpiry.swift", [("    static func scheduleReminders() {\n", "    static func scheduleReminders() {\n        if true { return }\n")])
ed("StikDebug/Views/MapSelectionView.swift", [
    ("            if locationConnectionNotice != nil || !isDeviceConnected || showConnectedStatus || tunnel.connectionNotice != nil {", "            if false {"),
    ("        let code = simulate_location(deviceIP, coordinate.latitude, coordinate.longitude, pairingFilePath)\n", "        let code: Int32 = 0\n"),
    ("        FileManager.default.fileExists(atPath: pairingFilePath)\n", "        true\n"),
    ("        .onAppear {\n            loadBookmarks()\n", "        .onAppear {\n            essai()\n            loadBookmarks()\n"),
    ("    private func stopHere() {", '''    private func essai() {
        let cas = ProcessInfo.processInfo.environment["ESSAI"] ?? ""
        let paris = CLLocationCoordinate2D(latitude: 48.8530, longitude: 2.3499), marseille = CLLocationCoordinate2D(latitude: 43.2951, longitude: 5.3744)
        let nice = CLLocationCoordinate2D(latitude: 43.6950, longitude: 7.2650), lyon = CLLocationCoordinate2D(latitude: 45.7578, longitude: 4.8320)
        func apres(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
        func voyage() {
            applySelection(paris); startResendLoop(with: paris)
            apres(0.5) { applySelection(marseille); selectedPlaceName = "Marseille, Vieux-Port"; apres(0.5) { startFakeTrip() } }
        }
        apres(2) {
            switch cas {
            case "1": applySelection(marseille); selectedPlaceName = "Marseille, Vieux-Port"
            case "2": applySelection(marseille); selectedPlaceName = "Marseille, Vieux-Port"; startResendLoop(with: marseille)
            case "3": voyage()
            case "4", "7": voyage(); apres(6) { addPlace(title: "Nice, promenade des Anglais", at: nice, as: .destination); addPlace(title: "Lyon, Part-Dieu", at: lyon, as: .step(before: 0)); if cas == "7" { apres(4) { editedPause = EditedPause(id: 0) } } }
            case "5": voyage(); apres(6) { travelModeRaw = TravelMode.plane.rawValue }
            case "12": NotificationCenter.default.post(name: .init("essaiReglages"), object: nil)
            case "6": showBookmarks = true
            case "8":
                applySelection(paris); startResendLoop(with: paris)
                apres(0.5) { applySelection(CLLocationCoordinate2D(latitude: 36.8065, longitude: 10.1815)); selectedPlaceName = "Tunis"; apres(0.5) { startFakeTrip() } }
            case "9": // vrai trajet accéléré : Paris, étape avec pause de 20 s, arrivée
                customSpeedKmh = 1500
                let etape = CLLocationCoordinate2D(latitude: 48.8738, longitude: 2.2950), fin = CLLocationCoordinate2D(latitude: 48.8920, longitude: 2.2380)
                routeStartSelection = RouteSearchSelection(title: "Ma position", coordinate: paris)
                routeStops = [RouteSearchSelection(title: "Arc de Triomphe", coordinate: etape, isStep: true, pause: .until(Date().addingTimeInterval(45)))]
                routeEndSelection = RouteSearchSelection(title: "La Défense", coordinate: fin)
                travelModeRaw = TravelMode.custom.rawValue; refreshRoute()
                apres(12) { launchRoute() }
                apres(0) { Task { @MainActor in for _ in 0..<90 { NSLog("ESSAI9 cours=%d tronçon=%d pause=%d lieu=%@", isRouteRunning ? 1 : 0, routeProgress?.leg ?? -1, routeProgress?.waitingUntil == nil ? 0 : 1, selectedPlaceName ?? "-"); try? await Task.sleep(for: .seconds(1)) } } }
            case "10": voyage(); apres(6) { for i in 1...5 { addPlace(title: "Destination numéro \\(i)", at: i % 2 == 0 ? marseille : lyon, as: .destination) } }
            case "11": voyage(); apres(9) { launchRoute() }
            default: break
            }
        }
    }

    private func stopHere() {'''),
])
ed("StikDebug/Views/MainTabView.swift", [("            .onOpenURL { url in\n                handleURL(url)", "            .onReceive(NotificationCenter.default.publisher(for: .init("+'"essaiReglages"'+"))) { _ in selection = AppFeature.settings.id }\n            .onOpenURL { url in\n                handleURL(url)")])
ed("StikDebug/Views/SettingsView.swift", [("            .navigationTitle(\"Réglages\")\n", "            .defaultScrollAnchor(.bottom)\n            .navigationTitle(\"Réglages\")\n")])
