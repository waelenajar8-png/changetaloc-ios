import SwiftUI
import MapKit
import CoreLocation

// MARK: - Manette : se déplacer en direct.

/// Vitesse de déplacement avec la manette.
enum JoystickSpeed: String, CaseIterable, Identifiable {
    case walk, run, bike, car

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Marche"
        case .run: return "Course"
        case .bike: return "Vélo"
        case .car: return "Voiture"
        }
    }

    var kmh: Int {
        switch self {
        case .walk: return 5
        case .run: return 10
        case .bike: return 18
        case .car: return 50
        }
    }

    var metersPerSecond: Double { Double(kmh) / 3.6 }

    var systemImage: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .bike: return "bicycle"
        case .car: return "car.fill"
        }
    }
}

/// Position suivante quand on avance de `meters` dans la direction (est, nord).
func joystickStep(
    from coordinate: CLLocationCoordinate2D,
    east: Double,
    north: Double,
    meters: Double
) -> CLLocationCoordinate2D {
    let length = max((east * east + north * north).squareRoot(), 0.0001)
    let metersNorth = meters * north / length
    let metersEast = meters * east / length
    let latitude = coordinate.latitude + metersNorth / 111_111
    let longitudeScale = max(cos(coordinate.latitude * .pi / 180), 0.01)
    var longitude = coordinate.longitude + metersEast / (111_111 * longitudeScale)
    if longitude > 180 { longitude -= 360 }
    if longitude < -180 { longitude += 360 }
    return CLLocationCoordinate2D(latitude: min(max(latitude, -85), 85), longitude: longitude)
}

/// Manette ronde : on fait glisser le rond central dans la direction voulue.
/// `vector` : x vers l'est, y vers le nord, longueur entre 0 et 1.
struct JoystickPad: View {
    @Binding var vector: CGVector
    var size: CGFloat = 128

    @State private var knobOffset: CGSize = .zero

    private var knobSize: CGFloat { size * 0.38 }
    private var travel: CGFloat { size / 2 - knobSize / 2 }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(0.08))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1.5))

            ForEach(0..<4, id: \.self) { index in
                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .offset(y: -(size / 2 - 12))
                    .rotationEffect(.degrees(Double(index) * 90))
            }

            Circle()
                .fill(Color.accentColor)
                .frame(width: knobSize, height: knobSize)
                .overlay(
                    Image(systemName: "location.north.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .rotationEffect(knobAngle)
                        .opacity(knobOffset == .zero ? 0 : 1)
                )
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .offset(knobOffset)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    var translation = value.translation
                    let length = (translation.width * translation.width + translation.height * translation.height).squareRoot()
                    if length > travel, length > 0 {
                        translation = CGSize(
                            width: translation.width / length * travel,
                            height: translation.height / length * travel
                        )
                    }
                    knobOffset = translation
                    vector = CGVector(dx: translation.width / travel, dy: -translation.height / travel)
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) {
                        knobOffset = .zero
                    }
                    vector = .zero
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: knobOffset == .zero)
        .accessibilityLabel("Manette de déplacement")
    }

    private var knobAngle: Angle {
        .radians(Double(atan2(knobOffset.width, -knobOffset.height)))
    }
}

// MARK: - Circuits tout prêts.

struct TourStop {
    let name: String
    let latitude: Double
    let longitude: Double
}

/// Un parcours prêt à lancer : départ, étapes et arrivée, avec le mode conseillé.
struct TourCircuit: Identifiable {
    let id: String
    let title: String
    let summary: String
    /// Valeur brute du mode de déplacement (« walk », « car »…).
    let mode: String
    let stops: [TourStop]

    var systemImage: String {
        switch mode {
        case "walk": return "figure.walk"
        case "bike": return "bicycle"
        case "moto": return "scooter"
        default: return "car.fill"
        }
    }

    var modeLabel: String {
        switch mode {
        case "walk": return "à pied"
        case "bike": return "à vélo"
        case "moto": return "en moto"
        default: return "en voiture"
        }
    }
}

enum TourCatalog {
    static let all: [TourCircuit] = [
        TourCircuit(
            id: "paris-monuments",
            title: "Paris, les monuments",
            summary: "Tour Eiffel, Arc de Triomphe, Concorde, Louvre et Notre-Dame.",
            mode: "car",
            stops: [
                TourStop(name: "Tour Eiffel", latitude: 48.85837, longitude: 2.29448),
                TourStop(name: "Arc de Triomphe", latitude: 48.87380, longitude: 2.29504),
                TourStop(name: "Place de la Concorde", latitude: 48.86563, longitude: 2.32124),
                TourStop(name: "Musée du Louvre", latitude: 48.86099, longitude: 2.33583),
                TourStop(name: "Notre-Dame de Paris", latitude: 48.85297, longitude: 2.34988),
            ]
        ),
        TourCircuit(
            id: "paris-montmartre",
            title: "Montmartre à pied",
            summary: "Du Moulin Rouge au Sacré-Cœur, en passant par la place du Tertre.",
            mode: "walk",
            stops: [
                TourStop(name: "Moulin Rouge", latitude: 48.88409, longitude: 2.33227),
                TourStop(name: "Place du Tertre", latitude: 48.88651, longitude: 2.34072),
                TourStop(name: "Sacré-Cœur", latitude: 48.88671, longitude: 2.34310),
            ]
        ),
        TourCircuit(
            id: "riviera",
            title: "Nice → Monaco par la côte",
            summary: "La Promenade des Anglais, Villefranche, Èze, puis le Casino de Monte-Carlo.",
            mode: "car",
            stops: [
                TourStop(name: "Promenade des Anglais", latitude: 43.69478, longitude: 7.25689),
                TourStop(name: "Port de Nice", latitude: 43.69563, longitude: 7.28474),
                TourStop(name: "Villefranche-sur-Mer", latitude: 43.70396, longitude: 7.31125),
                TourStop(name: "Èze", latitude: 43.72783, longitude: 7.36182),
                TourStop(name: "Casino de Monte-Carlo", latitude: 43.73912, longitude: 7.42743),
            ]
        ),
        TourCircuit(
            id: "cannes-croisette",
            title: "Cannes, la Croisette",
            summary: "Du Palais des Festivals au Martinez, jusqu'au bout de la Croisette.",
            mode: "walk",
            stops: [
                TourStop(name: "Palais des Festivals", latitude: 43.55107, longitude: 7.01760),
                TourStop(name: "Hôtel Martinez", latitude: 43.54850, longitude: 7.03220),
                TourStop(name: "Pointe Croisette", latitude: 43.54380, longitude: 7.04400),
            ]
        ),
        TourCircuit(
            id: "london",
            title: "Londres en voiture",
            summary: "Buckingham Palace, Trafalgar Square, Big Ben et Tower Bridge.",
            mode: "car",
            stops: [
                TourStop(name: "Buckingham Palace", latitude: 51.50136, longitude: -0.14189),
                TourStop(name: "Trafalgar Square", latitude: 51.50803, longitude: -0.12807),
                TourStop(name: "Big Ben", latitude: 51.50073, longitude: -0.12463),
                TourStop(name: "Tower Bridge", latitude: 51.50546, longitude: -0.07536),
            ]
        ),
        TourCircuit(
            id: "new-york",
            title: "Manhattan, New York",
            summary: "Central Park, Times Square, l'Empire State Building et le One World Trade Center.",
            mode: "car",
            stops: [
                TourStop(name: "Central Park (Columbus Circle)", latitude: 40.76808, longitude: -73.98193),
                TourStop(name: "Times Square", latitude: 40.75800, longitude: -73.98552),
                TourStop(name: "Empire State Building", latitude: 40.74844, longitude: -73.98566),
                TourStop(name: "One World Trade Center", latitude: 40.71274, longitude: -74.01338),
            ]
        ),
        TourCircuit(
            id: "las-vegas",
            title: "Le Strip de Las Vegas",
            summary: "Du panneau « Welcome to Las Vegas » aux fontaines du Bellagio, jusqu'à la Strat.",
            mode: "car",
            stops: [
                TourStop(name: "Welcome to Las Vegas", latitude: 36.08209, longitude: -115.17284),
                TourStop(name: "Bellagio", latitude: 36.11255, longitude: -115.17448),
                TourStop(name: "Caesars Palace", latitude: 36.11620, longitude: -115.17450),
                TourStop(name: "The Strat", latitude: 36.14749, longitude: -115.15563),
            ]
        ),
        TourCircuit(
            id: "dubai",
            title: "Dubaï, de la tour à la Marina",
            summary: "Burj Khalifa, Burj Al Arab, l'Atlantis sur la Palm, puis Dubai Marina.",
            mode: "car",
            stops: [
                TourStop(name: "Burj Khalifa", latitude: 25.19720, longitude: 55.27437),
                TourStop(name: "Burj Al Arab", latitude: 25.14115, longitude: 55.18528),
                TourStop(name: "Atlantis The Palm", latitude: 25.13044, longitude: 55.11718),
                TourStop(name: "Dubai Marina", latitude: 25.08050, longitude: 55.14030),
            ]
        ),
        TourCircuit(
            id: "miami",
            title: "Miami Beach",
            summary: "De South Pointe à Ocean Drive, jusqu'à Lincoln Road.",
            mode: "bike",
            stops: [
                TourStop(name: "South Pointe Park", latitude: 25.76540, longitude: -80.13340),
                TourStop(name: "Ocean Drive", latitude: 25.78170, longitude: -80.13010),
                TourStop(name: "Lincoln Road", latitude: 25.79060, longitude: -80.13860),
            ]
        ),
        TourCircuit(
            id: "lyon",
            title: "Lyon, de Terreaux à Fourvière",
            summary: "Place des Terreaux, Bellecour, le Vieux Lyon et la basilique de Fourvière.",
            mode: "walk",
            stops: [
                TourStop(name: "Place des Terreaux", latitude: 45.76750, longitude: 4.83360),
                TourStop(name: "Place Bellecour", latitude: 45.75780, longitude: 4.83200),
                TourStop(name: "Cathédrale Saint-Jean", latitude: 45.76080, longitude: 4.82700),
                TourStop(name: "Basilique de Fourvière", latitude: 45.76230, longitude: 4.82250),
            ]
        ),
        TourCircuit(
            id: "marseille",
            title: "Marseille, du Vieux-Port à la Bonne Mère",
            summary: "Le Vieux-Port, le MuCEM puis Notre-Dame de la Garde.",
            mode: "walk",
            stops: [
                TourStop(name: "Vieux-Port", latitude: 43.29510, longitude: 5.37440),
                TourStop(name: "MuCEM", latitude: 43.29680, longitude: 5.36110),
                TourStop(name: "Notre-Dame de la Garde", latitude: 43.28400, longitude: 5.37130),
            ]
        ),
        TourCircuit(
            id: "bordeaux",
            title: "Bordeaux, le centre historique",
            summary: "Le miroir d'eau, le Grand Théâtre et la cathédrale Saint-André.",
            mode: "walk",
            stops: [
                TourStop(name: "Miroir d'eau", latitude: 44.84150, longitude: -0.56990),
                TourStop(name: "Grand Théâtre", latitude: 44.84270, longitude: -0.57430),
                TourStop(name: "Cathédrale Saint-André", latitude: 44.83790, longitude: -0.57770),
            ]
        ),
        TourCircuit(
            id: "rome",
            title: "Rome antique et baroque",
            summary: "Le Colisée, le Forum, la fontaine de Trevi et le Panthéon.",
            mode: "walk",
            stops: [
                TourStop(name: "Colisée", latitude: 41.89020, longitude: 12.49220),
                TourStop(name: "Forum romain", latitude: 41.89250, longitude: 12.48530),
                TourStop(name: "Fontaine de Trevi", latitude: 41.90090, longitude: 12.48330),
                TourStop(name: "Panthéon", latitude: 41.89860, longitude: 12.47690),
            ]
        ),
        TourCircuit(
            id: "barcelone",
            title: "Barcelone, de la Sagrada Família à la Rambla",
            summary: "Sagrada Família, Casa Batlló, plaça de Catalunya et la Boqueria.",
            mode: "walk",
            stops: [
                TourStop(name: "Sagrada Família", latitude: 41.40360, longitude: 2.17440),
                TourStop(name: "Casa Batlló", latitude: 41.39160, longitude: 2.16500),
                TourStop(name: "Plaça de Catalunya", latitude: 41.38700, longitude: 2.17010),
                TourStop(name: "Marché de la Boqueria", latitude: 41.38200, longitude: 2.17170),
            ]
        ),
        TourCircuit(
            id: "tokyo",
            title: "Tokyo, Shibuya → Shinjuku",
            summary: "Le carrefour de Shibuya, Harajuku puis Shinjuku.",
            mode: "bike",
            stops: [
                TourStop(name: "Carrefour de Shibuya", latitude: 35.65950, longitude: 139.70050),
                TourStop(name: "Takeshita-dōri, Harajuku", latitude: 35.67140, longitude: 139.70500),
                TourStop(name: "Gare de Shinjuku", latitude: 35.69060, longitude: 139.70040),
            ]
        ),
    ]
}

struct CircuitsSheet: View {
    let onSelect: (TourCircuit) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Choisis un parcours : le départ, les étapes et l'arrivée sont déjà placés. Tu peux changer le mode de déplacement, puis lancer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ForEach(TourCatalog.all) { circuit in
                        Button {
                            onSelect(circuit)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: circuit.systemImage)
                                    .font(.title3.weight(.semibold))
                                    .frame(width: 42, height: 42)
                                    .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(circuit.title)
                                        .font(.headline)
                                    Text(circuit.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text("\(circuit.stops.count) lieux · \(circuit.modeLabel)")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Circuits tout prêts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Étapes et départ programmé.

/// Combien de temps on reste à un lieu du trajet avant de repartir.
enum StopPause: Equatable {
    case none
    case minutes(Int)
    /// Repartir à une heure précise (tout de suite si on arrive après).
    case until(Date)

    func leaveDate(arrival: Date) -> Date {
        switch self {
        case .none: return arrival
        case .minutes(let minutes): return arrival.addingTimeInterval(TimeInterval(minutes) * 60)
        case .until(let date): return max(arrival, date)
        }
    }

    static func durationText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
    }

    /// Texte court du bouton : « Sans arrêt », « Reste 30 min », « Repart à 14:00 ».
    var label: String {
        switch self {
        case .none: return "Sans arrêt"
        case .minutes(let minutes): return "Reste \(Self.durationText(minutes))"
        case .until(let date): return "Repart \(tripTimeText(date))"
        }
    }
}

/// « 20:49 », « demain 02:10 » ou « sam. 2 janv. 02:10 ».
func tripTimeText(_ date: Date) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return time }
    if Calendar.current.isDateInTomorrow(date) { return "demain \(time)" }
    return "\(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "fr_FR")))) \(time)"
}

/// Choix de la pause à un lieu : une durée, ou l'heure à laquelle on repart.
struct StopPauseSheet: View {
    let place: String
    let arrival: Date?
    let canApplyEverywhere: Bool
    let onSave: (StopPause, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pause: StopPause
    @State private var hour: Date
    @State private var everywhere = false

    init(place: String, initial: StopPause, arrival: Date?, canApplyEverywhere: Bool, onSave: @escaping (StopPause, Bool) -> Void) {
        self.place = place
        self.arrival = arrival
        self.canApplyEverywhere = canApplyEverywhere
        self.onSave = onSave
        _pause = State(initialValue: initial)
        if case .until(let date) = initial {
            _hour = State(initialValue: date)
        } else {
            _hour = State(initialValue: (arrival ?? Date()).addingTimeInterval(3600))
        }
    }

    private var isHour: Bool {
        if case .until = pause { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Je ne m'arrête pas", .none)
                    ForEach([15, 30, 60, 120, 240, 480], id: \.self) { minutes in
                        row("Je reste \(StopPause.durationText(minutes))", .minutes(minutes))
                    }
                } header: {
                    if let arrival { Text("Tu arrives vers \(tripTimeText(arrival))") }
                }
                Section {
                    Button { pause = .until(hour) } label: { line("Je repars à une heure précise", selected: isHour) }
                        .buttonStyle(.plain)
                    if isHour {
                        DatePicker("Repartir", selection: $hour, in: Date()...Date().addingTimeInterval(7 * 24 * 3600))
                            .onChange(of: hour) { _, value in pause = .until(value) }
                    }
                } footer: {
                    if isHour, let arrival, hour < arrival {
                        Text("Tu arrives après cette heure : tu repartiras tout de suite.")
                    }
                }
                if canApplyEverywhere && !isHour {
                    Section { Toggle("Pareil à chaque arrêt", isOn: $everywhere) }
                }
            }
            .navigationTitle(place)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Valider") { onSave(pause, everywhere && !isHour) }.fontWeight(.semibold)
                }
            }
        }
    }

    private func row(_ title: String, _ value: StopPause) -> some View {
        Button { pause = value } label: { line(title, selected: pause == value) }
            .buttonStyle(.plain)
    }

    private func line(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
        }
        .contentShape(Rectangle())
    }
}

/// Recherche d'un lieu à ajouter au trajet : une destination de plus, ou une étape en route.
struct StopSearchSheet: View {
    var isStep = false
    let onSelect: (String, CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var completer = LocationSearchCompleter()
    @State private var query = ""
    @State private var isResolving = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Ville, adresse, lieu…", text: $query)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isFocused)
                        .onChange(of: query) { _, newValue in
                            completer.update(query: newValue)
                        }
                        .onSubmit {
                            // « Rechercher » prend la première suggestion.
                            if let first = completer.results.first { resolve(first) }
                        }
                } footer: {
                    Text(isStep ? "Un arrêt en route : un café, une station, chez un pote…" : "Tu iras là ensuite, après ta destination actuelle.")
                }

                if query.isEmpty && !isResolving {
                    let places = SavedPlace.load()
                    if !places.isEmpty {
                        Section("Mes favoris") {
                            ForEach(places) { place in
                                Button { onSelect(place.name, place.coordinate) } label: { Label(place.name, systemImage: place.icon) }
                            }
                        }
                    }
                }

                if isResolving {
                    Section {
                        HStack {
                            ProgressView()
                            Text("Recherche du lieu…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !completer.results.isEmpty {
                    Section {
                        ForEach(completer.results, id: \.self) { result in
                            Button {
                                resolve(result)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.title)
                                        .foregroundStyle(.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isResolving)
                        }
                    }
                }
            }
            .navigationTitle(isStep ? "Ajouter une étape" : "Ajouter une destination")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .onAppear { isFocused = true }
        }
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        isFocused = false
        isResolving = true
        errorMessage = nil
        MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start { response, _ in
            DispatchQueue.main.async {
                isResolving = false
                guard let item = response?.mapItems.first else {
                    errorMessage = "Lieu introuvable. Essaie une autre recherche."
                    return
                }
                let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                onSelect(name.isEmpty ? completion.title : name, item.placemark.coordinate)
            }
        }
    }
}

/// Choix du jour et de l'heure de départ du trajet (jusqu'à 7 jours à l'avance).
struct DepartureTimeSheet: View {
    @State private var time: Date
    let onConfirm: (Date) -> Void
    let onDepartNow: () -> Void

    init(initial: Date, onConfirm: @escaping (Date) -> Void, onDepartNow: @escaping () -> Void) {
        _time = State(initialValue: max(initial, Date().addingTimeInterval(60)))
        self.onConfirm = onConfirm
        self.onDepartNow = onDepartNow
    }

    private var range: ClosedRange<Date> {
        let now = Date()
        var limit = now.addingTimeInterval(7 * 24 * 3600)
        // Pas au-delà de l'expiration de l'app : le trajet ne pourrait pas partir.
        if let expiry = AppExpiry.expirationDate, expiry > now.addingTimeInterval(120) {
            limit = min(limit, expiry.addingTimeInterval(-60))
        }
        return now...limit
    }

    /// Raccourcis : dans 1 h, ce soir 20 h, demain 8 h, demain 12 h.
    private struct Shortcut: Identifiable {
        let title: String
        let date: Date
        var id: String { title }
    }

    private var shortcuts: [Shortcut] {
        let cal = Calendar.current
        let now = Date()
        var list = [Shortcut(title: "Dans 1 h", date: now.addingTimeInterval(3600))]
        if let tonight = cal.date(bySettingHour: 20, minute: 0, second: 0, of: now), tonight > now.addingTimeInterval(600) {
            list.append(Shortcut(title: "Ce soir 20 h", date: tonight))
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now) {
            if let t8 = cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) { list.append(Shortcut(title: "Demain 8 h", date: t8)) }
            if let t12 = cal.date(bySettingHour: 12, minute: 0, second: 0, of: tomorrow) { list.append(Shortcut(title: "Demain 12 h", date: t12)) }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text("Tu es placé au point de départ tout de suite, et le trajet démarre tout seul au moment choisi. Tu peux aller dormir 😴")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if let expiry = AppExpiry.expirationText {
                        Text("Ta signature Apple expire le \(expiry) (1 min pour la renouveler) : choisis un départ avant cette date.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(shortcuts) { item in
                                Button {
                                    time = item.date
                                } label: {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .frame(minHeight: 38)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    DatePicker("Départ", selection: $time, in: range, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                        .environment(\.locale, Locale(identifier: "fr_FR"))

                    Button {
                        onConfirm(max(time, Date().addingTimeInterval(30)))
                    } label: {
                        Text("Partir \(departureDayText(time))")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Button("Partir maintenant", action: onDepartNow)
                        .font(.subheadline.weight(.semibold))
                }
                .padding()
            }
            .navigationTitle("Programmer le départ")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// « aujourd'hui à 14:30 », « demain à 12:00 », « jeu. 20 nov. à 08:00 ».
func departureDayText(_ date: Date) -> String {
    let cal = Calendar.current
    let time = date.formatted(date: .omitted, time: .shortened)
    if cal.isDateInToday(date) { return "aujourd'hui à \(time)" }
    if cal.isDateInTomorrow(date) { return "demain à \(time)" }
    let day = date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "fr_FR")))
    return "\(day) à \(time)"
}

/// « 1 h 05 min », « 12 min 30 s » ou « 45 s ».
func departureCountdownText(until date: Date, now: Date) -> String {
    let seconds = max(0, Int(date.timeIntervalSince(now)))
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    let rest = seconds % 60
    if hours >= 24 { return "\(hours / 24) j \(hours % 24) h" }
    if hours > 0 { return "\(hours) h \(String(format: "%02d", minutes)) min" }
    if minutes > 0 { return "\(minutes) min \(String(format: "%02d", rest)) s" }
    return "\(rest) s"
}


// MARK: - Événements en direct (Trimestriel et plus)

/// Événements à buzz des 7 prochains jours, lus sur changetaloc.com/api/events.
struct LiveEvent: Decodable, Identifiable {
    let id: String
    let title: String
    let kind: String
    let venue: String
    let city: String
    let lat: Double
    let lon: Double
    let start: String
    let end: String
    let approx: Bool?
    let live: Bool?

    var whenText: String {
        if live == true { return "En ce moment" }
        let iso = ISO8601DateFormatter()
        guard let date = iso.date(from: start) else { return "" }
        let day = DateFormatter()
        day.locale = Locale(identifier: "fr_FR")
        day.dateFormat = approx == true ? "EEE d MMM' · soirée'" : "EEE d MMM' · 'HH'h'mm"
        return day.string(from: date)
    }

    var systemImage: String {
        switch kind {
        case "match": return "soccerball"
        case "sport": return "figure.run"
        case "festival": return "party.popper.fill"
        case "show": return "sparkles"
        case "esport": return "gamecontroller.fill"
        case "salon": return "building.2.fill"
        case "cinema": return "film.fill"
        case "fete": return "fireworks"
        case "influence": return "video.fill"
        default: return "music.mic"
        }
    }

    var startDate: Date? { ISO8601DateFormatter().date(from: start) }

    /// Filtre de la liste.
    var group: EventGroup {
        switch kind {
        case "match", "sport": return .sport
        case "concert", "festival": return .music
        case "esport", "influence": return .gaming
        default: return .outings
        }
    }
}

enum EventGroup: String, CaseIterable, Identifiable {
    case all = "Tout"
    case sport = "Sport"
    case music = "Musique"
    case outings = "Sorties"
    case gaming = "Gaming & web"
    var id: String { rawValue }
}

struct EventsSheet: View {
    let onSelect: (String, CLLocationCoordinate2D) -> Void
    /// Aller-retour : trajet jusqu'à l'événement, on reste pendant l'événement, puis retour à la maison.
    var onTrip: ((LiveEvent) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var events: [LiveEvent]?
    @State private var failed = false
    @State private var group = EventGroup.all

    private var filtered: [LiveEvent] {
        (events ?? []).filter { group == .all || $0.group == group }
    }

    /// Regroupe par jour : En ce moment, Aujourd'hui, Demain, puis « samedi 12 déc. ».
    private struct EventDay: Identifiable { let title: String; let events: [LiveEvent]; var id: String { title } }

    private var days: [EventDay] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "EEEE d MMM"
        var order: [String] = []
        var buckets: [String: [LiveEvent]] = [:]
        for event in filtered {
            let title: String
            if event.live == true {
                title = "🔴 En ce moment"
            } else if let date = event.startDate {
                if calendar.isDateInToday(date) { title = "Aujourd'hui" }
                else if calendar.isDateInTomorrow(date) { title = "Demain" }
                else { title = formatter.string(from: date).capitalized }
            } else {
                title = "Bientôt"
            }
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(event)
        }
        return order.map { EventDay(title: $0, events: buckets[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Ce qui fait parler sur les 7 prochains jours : matchs, concerts, sorties, gaming. Touche un événement pour t'y téléporter, ou « Y aller » : trajet depuis chez toi, tu restes pendant l'événement, puis tu rentres tout seul.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(EventGroup.allCases) { item in
                                Button {
                                    group = item
                                } label: {
                                    Text(item.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .foregroundStyle(group == item ? Color.black : Color.primary)
                                        .background(group == item ? Color.accentColor : Color.secondary.opacity(0.18), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                }
                if events != nil {
                    if filtered.isEmpty {
                        Text(group == .all ? "Pas d'événement pour l'instant : la liste est mise à jour tous les jours." : "Rien dans cette catégorie pour les 7 prochains jours.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(days) { day in
                        Section(day.title) {
                            ForEach(day.events) { event in
                                row(event)
                            }
                        }
                    }
                } else if failed {
                    Text("Impossible de charger les événements. Vérifie ta connexion et réessaie.")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Événements en direct")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func row(_ event: LiveEvent) -> some View {
        HStack(spacing: 8) {
            Button {
                onSelect("\(event.title) — \(event.venue)", CLLocationCoordinate2D(latitude: event.lat, longitude: event.lon))
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: event.systemImage)
                        .font(.title3)
                        .frame(width: 32)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).font(.headline)
                        Text("\(event.venue), \(event.city) · \(event.whenText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            if let onTrip {
                Button {
                    onTrip(event)
                } label: {
                    VStack(spacing: 1) {
                        Image(systemName: "car.fill")
                        Text("Y aller").font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Y aller en aller-retour")
            }
        }
    }

    private struct Payload: Decodable { let events: [LiveEvent] }

    private func load() async {
        guard let url = URL(string: "https://changetaloc.com/api/events") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            events = try JSONDecoder().decode(Payload.self, from: data).events
            failed = false
        } catch {
            if events == nil { failed = true }
        }
    }
}


// MARK: - Planning de la journée (Illimité).

/// Une étape du planning : à cette heure-là, la position part vers ce lieu.
struct PlanStep: Codable, Identifiable, Equatable {
    var id: String { time }
    let time: String  // « HH:mm »
    let title: String
    let lat: Double
    let lon: Double

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    static func load(_ raw: String) -> [PlanStep] {
        (try? JSONDecoder().decode([PlanStep].self, from: Data(raw.utf8))) ?? []
    }

    static func save(_ steps: [PlanStep]) -> String {
        (try? String(data: JSONEncoder().encode(steps), encoding: .utf8) ?? "[]") ?? "[]"
    }

    /// Prochaine date (aujourd'hui) de cette étape, ou nil si l'heure est déjà passée.
    var nextDate: Date? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2,
              let date = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date()),
              date.timeIntervalSinceNow > -60 else { return nil }
        return date
    }
}

struct PlanningSheet: View {
    @Binding var steps: [PlanStep]
    /// Le lieu choisi sur la carte, à ajouter au planning.
    let placeTitle: String?
    let placeCoordinate: CLLocationCoordinate2D?
    let isRunning: Bool
    let onStart: () -> Void
    let onStop: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var time = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date()) ?? Date()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Prépare ta journée : à chaque heure, ta position change toute seule pour le lieu prévu. Laisse l'app ouverte (ou en arrière-plan) avec le VPN activé.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Section("Étapes") {
                    if steps.isEmpty {
                        Text("Aucune étape pour l'instant.").foregroundStyle(.secondary)
                    }
                    ForEach(steps) { step in
                        HStack {
                            Text(step.time).font(.headline.monospacedDigit()).foregroundStyle(Color.accentColor)
                            Text(step.title).lineLimit(1)
                        }
                    }
                    .onDelete { offsets in
                        guard !isRunning else { return }
                        steps.remove(atOffsets: offsets)
                    }
                }
                if !isRunning {
                    Section("Ajouter le lieu choisi") {
                        if let placeTitle, let placeCoordinate {
                            DatePicker("Heure", selection: $time, displayedComponents: .hourAndMinute)
                            Button {
                                let key = Self.formatter.string(from: time)
                                var next = steps.filter { $0.time != key }
                                next.append(PlanStep(time: key, title: placeTitle, lat: placeCoordinate.latitude, lon: placeCoordinate.longitude))
                                steps = Array(next.sorted { $0.time < $1.time }.prefix(12))
                                time = time.addingTimeInterval(2 * 3600)
                            } label: {
                                Label("Ajouter « \(placeTitle) »", systemImage: "plus.circle.fill")
                            }
                        } else {
                            Text("Ferme cette fenêtre, choisis un lieu sur la carte, puis reviens ici pour l'ajouter.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    if isRunning {
                        Button(role: .destructive) { onStop() } label: { Label("Arrêter le planning", systemImage: "stop.fill") }
                    } else {
                        Button { onStart() } label: { Label("Lancer le planning", systemImage: "play.fill") }
                            .disabled(steps.isEmpty)
                    }
                }
            }
            .navigationTitle("Planning de la journée")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Mode duo : un pote suit ta position en direct.

@MainActor
final class DuoStore: ObservableObject {
    static let shared = DuoStore()

    enum Role { case leader, follower }

    @Published private(set) var role: Role?
    @Published private(set) var code: String?
    @Published var errorText: String?
    @Published private(set) var busy = false

    /// Côté suiveur : appelé quand la position du meneur change (déjà décalée de quelques mètres).
    var onFollow: ((CLLocationCoordinate2D) -> Void)?
    /// Côté suiveur : appelé quand le meneur a arrêté le duo.
    var onEnded: (() -> Void)?

    private var lastPush = Date.distantPast
    private var lastFollowed: CLLocationCoordinate2D?
    private var pollTask: Task<Void, Never>?

    func create() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            let json = try await AccountStore.shared.duo(["action": "create"])
            guard let newCode = json["code"] as? String else { throw AccountStore.DuoError(message: "Réessaie dans un instant.", ended: false) }
            stopPolling()
            role = .leader
            code = newCode
            lastPush = .distantPast
        } catch let error as AccountStore.DuoError {
            errorText = error.message
        } catch {
            errorText = "Réessaie dans un instant."
        }
    }

    func join(_ raw: String) async -> Bool {
        let cleaned = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count == 6 else {
            errorText = "Le code fait 6 caractères."
            return false
        }
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            let json = try await AccountStore.shared.duo(["action": "join", "code": cleaned])
            role = .follower
            code = cleaned
            lastFollowed = nil
            follow(json)
            startPolling(cleaned)
            return true
        } catch let error as AccountStore.DuoError {
            errorText = error.message
        } catch {
            errorText = "Réessaie dans un instant."
        }
        return false
    }

    func stop() {
        stopPolling()
        let previous = role
        role = nil
        code = nil
        if let previous {
            let roleName = previous == .leader ? "leader" : "follower"
            Task { _ = try? await AccountStore.shared.duo(["action": "stop", "role": roleName]) }
        }
    }

    /// Côté meneur : partage la nouvelle position (au plus toutes les 3 secondes).
    nonisolated func leaderMoved(_ coordinate: CLLocationCoordinate2D) {
        Task { @MainActor in
            guard self.role == .leader, Date().timeIntervalSince(self.lastPush) > 3 else { return }
            self.lastPush = Date()
            _ = try? await AccountStore.shared.duo(["action": "push", "lat": coordinate.latitude, "lon": coordinate.longitude])
        }
    }

    private func follow(_ json: [String: Any]) {
        guard let lat = json["lat"] as? Double, let lon = json["lon"] as? Double else { return }
        // Quelques mètres d'écart : vous êtes ensemble, pas l'un sur l'autre.
        let target = CLLocationCoordinate2D(latitude: lat + 0.00004, longitude: lon + 0.00006)
        if let last = lastFollowed, abs(last.latitude - target.latitude) < 1e-7, abs(last.longitude - target.longitude) < 1e-7 { return }
        lastFollowed = target
        onFollow?(target)
    }

    private func startPolling(_ code: String) {
        stopPolling()
        pollTask = Task { @MainActor in
            while !Task.isCancelled, self.role == .follower {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled, self.role == .follower else { return }
                do {
                    let json = try await AccountStore.shared.duo(["action": "pull", "code": code])
                    self.follow(json)
                } catch let error as AccountStore.DuoError where error.ended {
                    self.role = nil
                    self.code = nil
                    self.onEnded?()
                    return
                } catch {
                    // Réseau : on réessaie au prochain tour.
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}

struct DuoSheet: View {
    @ObservedObject var duo = DuoStore.shared
    let canCreate: Bool
    let canJoin: Bool
    let onLocked: () -> Void
    let onJoinLocked: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        NavigationStack {
            List {
                switch duo.role {
                case .some(.leader):
                    Section {
                        VStack(spacing: 12) {
                            Text("Ton code duo").font(.subheadline).foregroundStyle(.secondary)
                            Text(duo.code ?? "")
                                .font(.system(size: 40, weight: .heavy, design: .rounded).monospacedDigit())
                                .tracking(6)
                                .foregroundStyle(Color.accentColor)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = duo.code
                            } label: {
                                Label("Copier le code", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        Text("Envoie ce code à ton pote (il lui faut un abonnement ChangeTaLoc), ou tape-le sur ton 2e iPhone. Il le tape dans son app ou son assistant ChangeTaLoc (Duo → Rejoindre). Partout où tu vas, il te suit en direct, à quelques mètres de toi. Le code marche 12 h.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button("Arrêter le duo", role: .destructive) { duo.stop() }
                    }
                case .some(.follower):
                    Section {
                        Label("Tu suis ton pote (code \(duo.code ?? ""))", systemImage: "person.2.fill")
                        Text("Ta position suit la sienne toutes les 4 secondes. Garde l'app ouverte (ou en arrière-plan) avec le VPN activé.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button("Quitter le duo", role: .destructive) { duo.stop() }
                    }
                case .none:
                    Section {
                        Text("Toi et ton pote apparaissez au même endroit sur Snap, et vous bougez ensemble : quand tu changes de position, la sienne suit.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button {
                            guard canCreate else { return onLocked() }
                            Task { await duo.create() }
                        } label: {
                            Label(canCreate ? "Créer un duo" : "Créer un duo 🔒", systemImage: "person.2.badge.plus")
                        }
                        .disabled(duo.busy)
                    } footer: {
                        Text("Créer un duo : inclus dans les formules actuelles (Mensuel, Annuel). Rejoindre : tout abonnement suffit.")
                    }
                    Section("Rejoindre un duo") {
                        TextField("Code de ton pote", text: $input)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                        Button("Rejoindre") {
                            guard canJoin else { return onJoinLocked() }
                            Task {
                                if await duo.join(input) { dismiss() }
                            }
                        }
                        .disabled(duo.busy || input.count < 6)
                    }
                }
                if let error = duo.errorText {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Mode duo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Mes adresses (comme sur Waze) : maison + adresses nommées (chez un pote, le lycée, un resto…).

enum PlaceIcon: String, CaseIterable, Identifiable {
    case friend = "person.2.fill"
    case school = "graduationcap.fill"
    case food = "fork.knife"
    case work = "briefcase.fill"
    case sport = "dumbbell.fill"
    case shop = "bag.fill"
    case love = "heart.fill"
    case other = "star.fill"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .friend: return "Pote"
        case .school: return "Lycée"
        case .food: return "Resto"
        case .work: return "Travail"
        case .sport: return "Sport"
        case .shop: return "Shopping"
        case .love: return "Cœur"
        case .other: return "Autre"
        }
    }
}

/// Adresses enregistrées, lues par la recherche de trajet (raccourcis Départ / Arrivée).
struct SavedPlace: Identifiable {
    let id: String
    let name: String
    let icon: String
    let coordinate: CLLocationCoordinate2D

    static func load() -> [SavedPlace] {
        var places: [SavedPlace] = []
        let defaults = UserDefaults.standard
        let lat = defaults.double(forKey: "homeLatitude")
        let lon = defaults.double(forKey: "homeLongitude")
        if lat != 0 || lon != 0 {
            places.append(SavedPlace(id: "home", name: "Maison", icon: "house.fill", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
        }
        if let data = defaults.data(forKey: "locationBookmarks"),
           let bookmarks = try? JSONDecoder().decode([LocationBookmark].self, from: data) {
            for bookmark in bookmarks {
                places.append(SavedPlace(id: bookmark.id.uuidString, name: bookmark.name, icon: bookmark.icon ?? "star.fill", coordinate: bookmark.coordinate))
            }
        }
        return places
    }
}

/// Ajouter ou modifier une adresse : on la cherche comme dans un GPS, on lui donne un nom et une icône.
struct AddPlaceSheet: View {
    let title: String
    let askName: Bool
    let onSave: (_ name: String, _ icon: String, _ address: String, _ coordinate: CLLocationCoordinate2D) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var completer = LocationSearchCompleter()
    @State private var name: String
    @State private var icon: String
    @State private var query = ""
    @State private var pickedAddress: String?
    @State private var pickedCoordinate: CLLocationCoordinate2D?
    @State private var isResolving = false
    @State private var errorMessage: String?
    @FocusState private var addressFocused: Bool

    init(title: String = "Nouvelle adresse", askName: Bool = true, initialName: String = "", initialIcon: String = PlaceIcon.friend.rawValue,
         onSave: @escaping (_ name: String, _ icon: String, _ address: String, _ coordinate: CLLocationCoordinate2D) -> Void) {
        self.title = title
        self.askName = askName
        self.onSave = onSave
        _name = State(initialValue: initialName)
        _icon = State(initialValue: initialIcon)
    }

    private var canSave: Bool {
        pickedCoordinate != nil && (!askName || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                if askName {
                    Section {
                        TextField("Ex. Chez Yanis, Mon lycée, Le kebab", text: $name)
                            .textInputAutocapitalization(.sentences)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(PlaceIcon.allCases) { item in
                                    Button {
                                        icon = item.rawValue
                                    } label: {
                                        VStack(spacing: 4) {
                                            Image(systemName: item.rawValue)
                                                .font(.headline)
                                                .frame(width: 44, height: 44)
                                                .foregroundStyle(icon == item.rawValue ? Color.black : Color.primary)
                                                .background(icon == item.rawValue ? Color.accentColor : Color.secondary.opacity(0.18), in: Circle())
                                            Text(item.label).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text("Nom")
                    }
                }

                Section {
                    if let pickedAddress {
                        HStack(spacing: 10) {
                            Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                            Text(pickedAddress).font(.subheadline)
                            Spacer(minLength: 0)
                            Button("Changer") {
                                self.pickedAddress = nil
                                pickedCoordinate = nil
                                addressFocused = true
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    } else {
                        TextField("Adresse, ville, lieu…", text: $query)
                            .autocorrectionDisabled()
                            .focused($addressFocused)
                            .submitLabel(.search)
                            .onChange(of: query) { _, newValue in completer.update(query: newValue) }
                            .onSubmit { if let first = completer.results.first { resolve(first) } }
                        if isResolving {
                            HStack { ProgressView(); Text("Recherche…").foregroundStyle(.secondary) }
                        }
                        ForEach(completer.results.prefix(8), id: \.self) { result in
                            Button {
                                resolve(result)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.title).foregroundStyle(.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isResolving)
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("Adresse")
                } footer: {
                    Text("Elle reste sur ton iPhone. Tu la retrouves dans Destinations › Mes favoris, et dans les trajets.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        guard let coordinate = pickedCoordinate else { return }
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(cleanName, icon, pickedAddress ?? "", coordinate)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear { if !askName { addressFocused = true } }
        }
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        addressFocused = false
        isResolving = true
        errorMessage = nil
        MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start { response, _ in
            DispatchQueue.main.async {
                isResolving = false
                guard let item = response?.mapItems.first else {
                    errorMessage = "Adresse introuvable. Essaie une autre recherche."
                    return
                }
                let parts = [completion.title, completion.subtitle].filter { !$0.isEmpty }
                pickedAddress = parts.joined(separator: ", ")
                pickedCoordinate = item.placemark.coordinate
            }
        }
    }
}
