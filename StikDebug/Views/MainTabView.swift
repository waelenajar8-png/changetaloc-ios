//
//  MainTabView.swift
//  StikDebug
//
//  Created by Stephen on 3/27/25.
//

import SwiftUI
import Foundation
import CoreLocation

private enum ExternalLocationAction: Identifiable {
    case simulate(URL, Double, Double)
    case clear

    var id: String {
        switch self {
        case .simulate(let url, _, _):
            return "simulate-\(url.absoluteString)"
        case .clear:
            return "clear-location"
        }
    }

    var title: String {
        switch self {
        case .simulate:
            return "Changer la position ?"
        case .clear:
            return "Revenir à la vraie position ?"
        }
    }

    var message: String {
        switch self {
        case .simulate(_, let latitude, let longitude):
            return String(format: "Un lien veut placer ta position sur %.6f, %.6f.", latitude, longitude)
        case .clear:
            return "Un lien veut te ramener à ta vraie position."
        }
    }

    var confirmationTitle: String {
        switch self {
        case .simulate:
            return "Changer la position"
        case .clear:
            return "Retour à ma vraie position"
        }
    }
}

// MARK: - Annonce de mise à jour

enum AppRelease {
    /// Numéro de cette version de l'app. Pour annoncer une mise à jour aux clients :
    /// augmenter ce numéro de 1, publier l'app, puis mettre le même numéro dans
    /// LATEST_RELEASE sur le site (app/api/app/version). Les anciennes versions affichent alors le bandeau.
    static let current = 16
}

/// Demande au site s'il existe une version plus récente de l'app.
/// L'app ne peut pas se mettre à jour seule : on explique comment (siboot sur l'iPhone, ou l'assistant).
@MainActor
final class UpdateNotice: ObservableObject {
    static let shared = UpdateNotice()

    @Published private(set) var latest = 0
    private var lastCheck: Date?

    func refresh() {
        // Une vérification par heure suffit.
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 3600 { return }
        lastCheck = Date()
        Task {
            var request = URLRequest(url: URL(string: "https://changetaloc.com/api/app/version")!)
            request.timeoutInterval = 10
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let value = object["latest"] as? Int else {
                // Pas de réseau ou site injoignable : on réessaiera à la prochaine ouverture.
                lastCheck = nil
                return
            }
            latest = value
        }
    }
}

/// Bandeau « Nouvelle version disponible », affiché sur la carte sous la barre du haut
/// (un safeAreaInset sur la TabView recouvrait la barre Favoris / Trajet / Circuits).
struct UpdateBanner: View {
    @AppStorage("dismissedRelease") private var dismissedRelease = 0
    @ObservedObject private var updateNotice = UpdateNotice.shared

    private var isVisible: Bool {
        updateNotice.latest > AppRelease.current && dismissedRelease < updateNotice.latest
    }

    var body: some View {
        if isVisible {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color(red: 1.0, green: 0.9, blue: 0.0))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nouvelle version disponible")
                        .font(.subheadline.weight(.semibold))
                    Text("\(RenewHelp.updateIphone) \(RenewHelp.computer) Tes réglages et favoris sont gardés.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        dismissedRelease = updateNotice.latest
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .accessibilityLabel("Masquer")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct MainTabView: View {
    @AppStorage("primaryTabSelection") private var selection: String = AppFeature.location.id
    @ObservedObject private var updateNotice = UpdateNotice.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var detachedFeature: AppFeature?
    @AppStorage("didShowWelcomeGuide") private var didShowWelcomeGuide = false
    @State private var didSetInitialHome = false
    @State private var pendingLocationAction: ExternalLocationAction?
    @State private var keyboardShown = false

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()

            // Barre du bas faite maison (13 déc. 2026) : avec la TabView d'iOS 26/27, les onglets Trajets / Événements /
            // Favoris (simples raccourcis vers les feuilles de la carte) restaient sur un écran noir tant qu'on ne
            // retouchait pas « Carte ». Ici, rien ne change d'écran : ces boutons ouvrent directement la feuille sur la carte.
            // 1er janv. 2027 : un safeAreaInset ici n'atteint pas le contenu des NavigationStack (vu sur iOS 27 : le bas du
            // panneau de la carte passait derrière la barre). La place est réservée dans chaque pile : CTLTabBar.reservedHeight.
            ZStack(alignment: .bottom) {
                // La carte reste chargée (position, feuilles, recherche) même quand Réglages est affiché par-dessus.
                AppFeature.location.destination
                    .opacity(selection == AppFeature.settings.id ? 0 : 1)
                    .allowsHitTesting(selection != AppFeature.settings.id)
                    .accessibilityHidden(selection == AppFeature.settings.id)
                if selection == AppFeature.settings.id {
                    AppFeature.settings.destination
                        .background(Color(.systemBackground).ignoresSafeArea())
                }
                if !keyboardShown {
                    CTLTabBar(selection: selection, onSelect: select)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
            }
            .onAppear {
                ensureSelectionIsValid()
                if !didSetInitialHome {
                    selection = AppFeature.location.id
                    didSetInitialHome = true
                }
            }
            .onOpenURL { url in
                handleURL(url)
            }
            .task {
                updateNotice.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    updateNotice.refresh()
                }
            }
            .confirmationDialog(
                pendingLocationAction?.title ?? "Demande de position",
                isPresented: Binding(
                    get: { pendingLocationAction != nil },
                    set: { isPresented in
                        if !isPresented {
                            pendingLocationAction = nil
                        }
                    }
                ),
                titleVisibility: .visible,
                presenting: pendingLocationAction
            ) { action in
                Button(action.confirmationTitle, role: .destructive) {
                    performLocationAction(action)
                    pendingLocationAction = nil
                }
                Button("Annuler", role: .cancel) {
                    pendingLocationAction = nil
                }
            } message: { action in
                Text(action.message)
            }
            .fullScreenCover(isPresented: Binding(
                get: { !didShowWelcomeGuide },
                set: { isPresented in
                    if !isPresented { didShowWelcomeGuide = true }
                }
            )) {
                WelcomeGuideView {
                    didShowWelcomeGuide = true
                }
            }
            .sheet(item: $detachedFeature) { feature in
                NavigationStack {
                    feature.destination
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Fermer") {
                                    detachedFeature = nil
                                }
                            }
                        }
                }
            }
        }
    }

    /// Bouton de la barre du bas touché. Trajets / Événements / Favoris ne changent pas d'écran : ils ramènent
    /// sur la carte (si Réglages était affiché) et y ouvrent la feuille correspondante.
    private func select(_ id: String) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if let shortcut = MapPanelShortcut.allCases.first(where: { $0.tabID == id }) {
            let wasOnMap = selection == AppFeature.location.id
            selection = AppFeature.location.id
            DispatchQueue.main.asyncAfter(deadline: .now() + (wasOnMap ? 0 : 0.15)) {
                NotificationCenter.default.post(name: .ctlOpenMapPanel, object: shortcut.rawValue)
            }
        } else {
            selection = id
        }
    }

    private func ensureSelectionIsValid() {
        let ids = AppFeature.mainTabs.map { $0.id }
        if ids.contains(selection) {
            return
        }
        selection = AppFeature.location.id
    }

    private func handleURL(_ url: URL) {
        guard let host = url.host()?.lowercased() else { return }

        switch host {
        case "simulate-location", "set-location":
            confirmSimulatedLocation(from: url)
        case "location", "location-simulation":
            if coordinate(from: url) == nil {
                openFeature(id: AppFeature.location.id)
            } else {
                confirmSimulatedLocation(from: url)
            }
        case "clear-location", "stop-location":
            pendingLocationAction = .clear
        default:
            break
        }
    }

    private func openFeature(id: String) {
        guard let feature = AppFeature(rawValue: id) else {
            return
        }

        if AppFeature.mainTabs.contains(feature) {
            selection = feature.id
        } else {
            detachedFeature = feature
        }
    }

    private func confirmSimulatedLocation(from url: URL) {
        guard let coordinate = coordinate(from: url) else {
            showAlert(
                title: "Lien invalide",
                message: "Ce lien n'est pas valide.",
                showOk: true
            )
            return
        }

        guard coordinateIsValid(latitude: coordinate.latitude, longitude: coordinate.longitude) else {
            showAlert(
                title: "Coordonnées invalides",
                message: "La latitude va de -90 à 90 et la longitude de -180 à 180.",
                showOk: true
            )
            return
        }

        pendingLocationAction = .simulate(url, coordinate.latitude, coordinate.longitude)
    }

    private func performLocationAction(_ action: ExternalLocationAction) {
        switch action {
        case .simulate(let url, _, _):
            simulateLocation(from: url)
        case .clear:
            clearSimulatedLocation()
        }
    }

    private func simulateLocation(from url: URL) {
        guard let coordinate = coordinate(from: url) else {
            showAlert(
                title: "Lien invalide",
                message: "Ce lien n'est pas valide.",
                showOk: true
            )
            return
        }

        guard coordinateIsValid(latitude: coordinate.latitude, longitude: coordinate.longitude) else {
            showAlert(
                title: "Coordonnées invalides",
                message: "La latitude va de -90 à 90 et la longitude de -180 à 180.",
                showOk: true
            )
            return
        }

        let pairingFile = PairingFileStore.prepareURL()
        guard FileManager.default.fileExists(atPath: pairingFile.path) else {
            showAlert(
                title: "Liaison avec l'iPhone manquante",
                message: "Ouvre ChangeTaLoc et touche « Associer cet iPhone » (iOS 27), ou relance l'assistant sur ton ordinateur, avant d'utiliser ce lien.",
                showOk: true
            )
            return
        }

        LocationSimulationCommandQueue.shared.async {
            let code = simulate_location(
                DeviceConnectionContext.targetIPAddress,
                coordinate.latitude,
                coordinate.longitude,
                pairingFile.path
            )

            DispatchQueue.main.async {
                if code == 0 {
                    LocationSimulationSession.shared.clearRoute()
                    LocationSimulationSession.shared.startResending(
                        at: CLLocationCoordinate2D(
                            latitude: coordinate.latitude,
                            longitude: coordinate.longitude
                        )
                    ) {
                        LocationSimulationCommandQueue.shared.async {
                            _ = simulate_location(
                                DeviceConnectionContext.targetIPAddress,
                                coordinate.latitude,
                                coordinate.longitude,
                                pairingFile.path
                            )
                        }
                    }
                    LogManager.shared.addInfoLog(
                        String(format: "Simulated location from URL: %.6f, %.6f", coordinate.latitude, coordinate.longitude)
                    )
                } else {
                    showAlert(
                        title: "Changement impossible",
                        message: LocationFailureMessage.text(code: code),
                        showOk: true
                    )
                }
            }
        }
    }

    private func clearSimulatedLocation() {
        LocationSimulationCommandQueue.shared.async {
            let code = clear_simulated_location()
            DispatchQueue.main.async {
                if code == 0 {
                    LocationSimulationSession.shared.stop()
                    LogManager.shared.addInfoLog("Cleared simulated location from URL")
                } else {
                    showAlert(
                        title: "Retour impossible",
                        message: "Impossible de revenir à la vraie position (erreur \(code)).",
                        showOk: true
                    )
                }
            }
        }
    }

    private func coordinate(from url: URL) -> (latitude: Double, longitude: Double)? {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []

        func queryValue(_ names: [String]) -> String? {
            for name in names {
                if let value = queryItems.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value {
                    return value
                }
            }
            return nil
        }

        if let latitudeText = queryValue(["lat", "latitude"]),
           let longitudeText = queryValue(["lon", "lng", "long", "longitude"]),
           let latitude = Double(latitudeText.trimmingCharacters(in: .whitespacesAndNewlines)),
           let longitude = Double(longitudeText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return (latitude, longitude)
        }

        let coordinateText = queryValue(["coordinate", "coordinates", "coords", "q", "ll"])
            ?? components?.path
            ?? ""
        let values = numbers(in: coordinateText)
        guard values.count >= 2 else { return nil }
        return (values[0], values[1])
    }

    private func coordinateIsValid(latitude: Double, longitude: Double) -> Bool {
        (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude)
    }

    private func numbers(in text: String) -> [Double] {
        let pattern = #"[-+]?(?:\d+(?:\.\d*)?|\.\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return Double(text[matchRange])
        }
    }
}

struct MainTabView_Previews: PreviewProvider {
    static var previews: some View {
        MainTabView()
    }
}

/// Onglets du bas qui ouvrent une feuille de la carte au lieu d'un écran à part.
/// Barre du bas : Carte, Destinations (favoris compris), Trajets, Événements, Réglages, flottante comme celle d'iOS.
struct CTLTabBar: View {
    let selection: String
    let onSelect: (String) -> Void
    /// Place prise par la barre au-dessus du bord bas : 50 de bouton + 2 × 4 + 2.
    static let reservedHeight: CGFloat = 60

    private let accent = Color(red: 1.0, green: 0.9, blue: 0.0)

    private struct Item: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let systemImage: String
    }

    private var items: [Item] {
        [Item(id: AppFeature.location.id, title: AppFeature.location.title, systemImage: AppFeature.location.systemImage)]
            + MapPanelShortcut.allCases.map { Item(id: $0.tabID, title: $0.title, systemImage: $0.systemImage) }
            + [Item(id: AppFeature.settings.id, title: AppFeature.settings.title, systemImage: AppFeature.settings.systemImage)]
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let isOn = item.id == selection
                Button {
                    onSelect(item.id)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.systemImage)
                            .font(.system(size: 19, weight: .semibold))
                            .frame(height: 22)
                        Text(item.title)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(isOn ? accent : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .modifier(CTLTabBarBackground())
        .padding(.horizontal, 14)
        .padding(.bottom, 2)
    }
}

private struct CTLTabBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

enum MapPanelShortcut: String, CaseIterable, Identifiable {
    // Les circuits s'ouvrent depuis Trajets ; leur onglet laisse la place aux Événements en direct (5 déc. 2026).
    // « Destinations » juste après la carte, avec les favoris dedans (Wael, 1er janv. 2027).
    case destinations, routes, events

    var id: String { rawValue }
    var tabID: String { "ctl-panel-" + rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .routes: return "Trajets"
        case .events: return "Événements"
        case .destinations: return "Destinations"
        }
    }

    var systemImage: String {
        switch self {
        case .routes: return "point.topleft.down.curvedto.point.bottomright.up"
        case .events: return "ticket.fill"
        case .destinations: return "mappin.and.ellipse"
        }
    }
}
