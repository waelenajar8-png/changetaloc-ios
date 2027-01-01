//
//  MapSelectionView.swift
//  StikDebug
//
//  Created by Stephen on 11/3/25.
//

import SwiftUI
import MapKit
import UIKit
import UniformTypeIdentifiers

private struct CoordinateSnapshot: Equatable {
    let latitude: Double
    let longitude: Double

    init(_ coordinate: CLLocationCoordinate2D) {
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private struct RouteSearchSelection {
    let title: String
    let coordinate: CLLocationCoordinate2D
    /// Étape : un arrêt en route, avant une destination. Sinon c'est une destination.
    var isStep = false
    /// Combien de temps on reste là avant de repartir (sans effet sur la dernière destination).
    var pause = StopPause.none
}

/// Ce qu'on est en train d'ajouter au trajet.
private enum StopAddition: Identifiable {
    case destination
    /// Avant le lieu placé à cet endroit de la liste.
    case step(before: Int)

    var id: String {
        switch self {
        case .destination: return "destination"
        case .step(let index): return "step-\(index)"
        }
    }
}

/// Où en est le trajet lancé : tronçon en cours, temps déjà passé dessus, pause éventuelle.
private struct RouteProgress {
    var leg = 0
    var elapsed: TimeInterval = 0
    var waitingUntil: Date?
}

private enum RouteSearchField {
    case start
    case end
}

private struct RouteSimulationPlan {
    let displayCoordinates: [CLLocationCoordinate2D]
    let distance: CLLocationDistance
    let expectedTravelTime: TimeInterval
}

private enum RouteSimulationDefaults {
    static let pathSamplingDistance: CLLocationDistance = 10
    static let playbackTickInterval: TimeInterval = 0.5
    static let minimumSpeedMetersPerSecond: CLLocationSpeed = 1.0
    static let importedRouteFallbackSpeedMetersPerSecond: CLLocationSpeed = 13.4
    /// Au-delà, on ne charge plus les limitations rue par rue : la zone à couvrir serait trop grande
    /// et le trajet resterait bloqué sur « Chargement des vitesses ».
    static let speedLimitLookupMaxDistance: CLLocationDistance = 20_000
    /// Nombre de points visé pour dessiner un long trajet sans alourdir la carte.
    static let maximumDisplayPointCount: Double = 4_000
    static let customSpeedRangeKmh: ClosedRange<Double> = 1...2_000
    static let customSpeedSliderMaxKmh: Double = 300
}

/// Façon de se déplacer le long d'un trajet. Fixe la vitesse et le type d'itinéraire.
private enum TravelMode: String, CaseIterable, Identifiable {
    case walk, bike, moto, car, train, custom, boat, plane

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "À pied"
        case .bike: return "Vélo"
        case .moto: return "Moto"
        case .car: return "Voiture"
        case .train: return "Train"
        case .custom: return "Vitesse libre"
        case .boat: return "Bateau"
        case .plane: return "Avion"
        }
    }

    var systemImage: String {
        switch self {
        case .walk: return "figure.walk"
        case .bike: return "bicycle"
        case .moto: return "scooter"
        case .car: return "car.fill"
        case .train: return "tram.fill"
        case .custom: return "speedometer"
        case .boat: return "ferry.fill"
        case .plane: return "airplane"
        }
    }

    /// Le bateau et l'avion vont en ligne droite ; les autres suivent les grands axes terrestres
    /// (le train suit l'itinéraire terrestre, qui longe le plus souvent les voies ferrées).
    var followsRoads: Bool {
        self != .boat && self != .plane
    }

    var transportType: MKDirectionsTransportType {
        (self == .walk || self == .bike) ? .walking : .automobile
    }

    /// Train, avion et bateau partent d'une gare, d'un aéroport ou d'un port.
    var hubKind: TransportHubKind? {
        switch self {
        case .train: return .station
        case .plane: return .airport
        case .boat: return .port
        default: return nil
        }
    }

    /// Vitesse moyenne affichée sous les modes, pour que le client sache à quoi s'attendre.
    func speedHint(customKmh: Double) -> String {
        switch self {
        case .walk: return "5 km/h"
        case .bike: return "18 km/h"
        case .moto, .car: return "Vitesse des routes"
        case .train: return "200 km/h"
        case .custom: return "\(Int(customKmh)) km/h"
        case .boat: return "40 km/h"
        case .plane: return "850 km/h"
        }
    }

    /// Vitesse imposée en mètres par seconde. `nil` : on suit la limitation de chaque route.
    func fixedSpeed(customKmh: Double) -> CLLocationSpeed? {
        switch self {
        case .walk: return 5.0 / 3.6
        case .bike: return 18.0 / 3.6
        case .moto: return nil
        case .car: return nil
        case .train: return 200.0 / 3.6
        case .custom: return min(max(customKmh, 1.0), RouteSimulationDefaults.customSpeedRangeKmh.upperBound) / 3.6
        case .boat: return 40.0 / 3.6
        case .plane: return 850.0 / 3.6
        }
    }
}

private struct RoutePlaybackSample: Sendable {
    let coordinate: CLLocationCoordinate2D
    let delayFromPrevious: TimeInterval
    /// Arrivée au lieu intermédiaire n : la pause choisie est lue à ce moment-là.
    var stopIndex: Int? = nil
}

// MARK: - Trajet complet : rejoindre la gare, l'aéroport ou le port, voyager, puis finir le trajet.

/// Moyen utilisé pour rejoindre la gare (ou l'aéroport, le port) et pour en repartir.
private enum AccessMode: String, CaseIterable, Identifiable {
    case walk, bike, car

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "À pied"
        case .bike: return "Vélo"
        case .car: return "Voiture"
        }
    }

    var systemImage: String {
        switch self {
        case .walk: return "figure.walk"
        case .bike: return "bicycle"
        case .car: return "car.fill"
        }
    }

    var transportType: MKDirectionsTransportType {
        self == .car ? .automobile : .walking
    }

    /// `nil` : la voiture roule à la vitesse moyenne de l'itinéraire calculé par Plans.
    var fixedSpeed: CLLocationSpeed? {
        switch self {
        case .walk: return 5.0 / 3.6
        case .bike: return 18.0 / 3.6
        case .car: return nil
        }
    }
}

private enum TransportHubKind {
    case station, airport, port

    /// « Passer par la gare », « Rejoindre l'aéroport »…
    var article: String {
        switch self {
        case .station: return "la gare"
        case .airport: return "l'aéroport"
        case .port: return "le port"
        }
    }

    var noun: String {
        switch self {
        case .station: return "gare"
        case .airport: return "aéroport"
        case .port: return "port"
        }
    }

    var notFound: String {
        switch self {
        case .station: return "Aucune gare trouvée"
        case .airport: return "Aucun aéroport trouvé"
        case .port: return "Aucun port trouvé"
        }
    }

    var nearSame: String {
        switch self {
        case .station: return "de la même gare"
        case .airport: return "du même aéroport"
        case .port: return "du même port"
        }
    }

    var systemImage: String {
        switch self {
        case .station: return "tram.fill"
        case .airport: return "airplane"
        case .port: return "ferry.fill"
        }
    }

    var queries: [String] {
        switch self {
        case .station: return ["gare", "train station"]
        case .airport: return ["aéroport", "airport"]
        case .port: return ["gare maritime", "ferry terminal", "port"]
        }
    }

    var categories: [MKPointOfInterestCategory]? {
        switch self {
        case .airport: return [.airport]
        default: return nil
        }
    }

    /// Distance maximale à laquelle on cherche le point de passage autour du départ ou de l'arrivée.
    var searchRadius: CLLocationDistance {
        switch self {
        case .station: return 60_000
        case .airport: return 250_000
        case .port: return 150_000
        }
    }

    /// Écarte les résultats qui ne conviennent pas (gare routière, aérodrome de loisirs…).
    func accepts(_ name: String) -> Bool {
        let lowered = name.lowercased()
        let rejected: [String]
        switch self {
        case .station: rejected = ["routière", "bus", "parking", "police", "service", "péage", "essence"]
        case .airport: rejected = ["aérodrome", "aerodrome", "airfield", "héliport", "heliport", "aéroclub", "aeroclub", "parking", "hôtel", "hotel"]
        case .port: rejected = ["parking", "hôtel", "hotel"]
        }
        return !rejected.contains { lowered.contains($0) }
    }

    /// En dessous de cette distance, on considère que le point est déjà sur place.
    static let alreadyThereDistance: CLLocationDistance = 400
}

private struct TransportHub: Sendable {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let systemImage: String
}

private struct JourneyLeg: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let systemImage: String
    let duration: TimeInterval
}

private struct JourneyPlan: Sendable {
    let displayCoordinates: [CLLocationCoordinate2D]
    let samples: [RoutePlaybackSample]
    let distance: CLLocationDistance
    let duration: TimeInterval
    let legs: [JourneyLeg]
    let hubs: [TransportHub]
    let notes: [String]
    /// Temps pour rejoindre la gare (ou l'aéroport, le port) et pour en repartir.
    let accessDuration: TimeInterval
}

private func straightDistance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
    CLLocation(latitude: a.latitude, longitude: a.longitude)
        .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

/// Cherche la gare, l'aéroport ou le port le plus proche d'un point.
private func findNearestHub(_ kind: TransportHubKind, near coordinate: CLLocationCoordinate2D) async -> TransportHub? {
    var best: (hub: TransportHub, distance: CLLocationDistance)?
    for query in kind.queries {
        if Task.isCancelled { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: kind.searchRadius * 2,
            longitudinalMeters: kind.searchRadius * 2
        )
        request.resultTypes = .pointOfInterest
        if let categories = kind.categories {
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: categories)
        }
        guard let response = try? await MKLocalSearch(request: request).start() else { continue }
        for item in response.mapItems {
            let hubCoordinate = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(hubCoordinate) else { continue }
            let name = item.name ?? kind.noun.capitalized
            guard kind.accepts(name) else { continue }
            let distance = straightDistance(coordinate, hubCoordinate)
            guard distance <= kind.searchRadius else { continue }
            if best == nil || distance < best!.distance {
                best = (TransportHub(name: name, coordinate: hubCoordinate, systemImage: kind.systemImage), distance)
            }
        }
    }
    return best?.hub
}

/// Une étape du trajet : ses points, sa distance et sa vitesse.
private struct JourneySegment: Sendable {
    let coordinates: [CLLocationCoordinate2D]
    let distance: CLLocationDistance
    let speed: CLLocationSpeed
}

/// Étape sur route (à pied, à vélo ou en voiture), calculée par Plans.
private func roadSegment(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    transportType: MKDirectionsTransportType,
    fixedSpeed: CLLocationSpeed?
) async throws -> JourneySegment {
    func request(_ type: MKDirectionsTransportType) -> MKDirections.Request {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.requestsAlternateRoutes = false
        request.transportType = type
        return request
    }

    let response: MKDirections.Response
    do {
        response = try await MKDirections(request: request(transportType)).calculate()
    } catch {
        // Plans ne donne pas toujours d'itinéraire piéton sur une longue distance : on suit alors la route.
        guard transportType == .walking, !Task.isCancelled else { throw error }
        response = try await MKDirections(request: request(.automobile)).calculate()
    }
    guard let route = response.routes.first else {
        throw NSError(domain: "RouteSimulation", code: -1, userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé."])
    }
    let coordinates = sampledRouteCoordinates(
        from: route.polyline.coordinateArray,
        targetDistance: max(
            RouteSimulationDefaults.pathSamplingDistance,
            route.distance / RouteSimulationDefaults.maximumDisplayPointCount
        )
    )
    let averageSpeed = route.expectedTravelTime > 0 ? route.distance / route.expectedTravelTime : 13.4
    return JourneySegment(coordinates: coordinates, distance: route.distance, speed: fixedSpeed ?? averageSpeed)
}

/// Étape en ligne droite (bateau) ou en arc de grand cercle (avion).
private func directSegment(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    greatCircle: Bool,
    speed: CLLocationSpeed
) -> JourneySegment {
    let distance = straightDistance(start, end)
    let spacing = max(RouteSimulationDefaults.pathSamplingDistance, distance / 2000)
    let coordinates = greatCircle
        ? greatCircleCoordinates(from: start, to: end, pointCount: Int(ceil(distance / spacing)))
        : sampledRouteCoordinates(from: [start, end], targetDistance: spacing)
    return JourneySegment(coordinates: coordinates, distance: distance, speed: speed)
}

/// Assemble les étapes en un seul trajet, chacune à sa propre vitesse.
private func assembleJourney(
    segments: [(leg: (title: String, image: String), segment: JourneySegment, isAccess: Bool)],
    hubs: [TransportHub],
    notes: [String]
) -> JourneyPlan? {
    var displayCoordinates: [CLLocationCoordinate2D] = []
    var samples: [RoutePlaybackSample] = []
    var legs: [JourneyLeg] = []
    var totalDistance: CLLocationDistance = 0
    var totalDuration: TimeInterval = 0
    var accessDuration: TimeInterval = 0
    for (leg, segment, isAccess) in segments {
        guard !segment.coordinates.isEmpty else { continue }
        // On relie chaque étape à la fin de la précédente pour éviter tout saut de position.
        let path = (displayCoordinates.last.map { [$0] } ?? []) + segment.coordinates
        let legSamples = buildPlaybackSamples(from: path, speedWays: [], fallbackSpeedMetersPerSecond: segment.speed)
        samples.append(contentsOf: samples.isEmpty ? legSamples : Array(legSamples.dropFirst()))
        displayCoordinates.append(contentsOf: segment.coordinates)
        let duration = segment.distance / max(segment.speed, RouteSimulationDefaults.minimumSpeedMetersPerSecond)
        legs.append(JourneyLeg(title: leg.title, systemImage: leg.image, duration: duration))
        totalDistance += segment.distance
        totalDuration += duration
        if isAccess { accessDuration += duration }
    }
    guard displayCoordinates.count > 1 else { return nil }
    return JourneyPlan(
        displayCoordinates: displayCoordinates,
        samples: samples,
        distance: totalDistance,
        duration: totalDuration,
        legs: legs,
        hubs: hubs,
        notes: notes,
        accessDuration: accessDuration
    )
}

/// Trajet complet : départ → gare (à pied, à vélo ou en voiture) → train → gare d'arrivée → destination.
/// Même principe avec l'aéroport pour l'avion et le port pour le bateau.
/// Les trois façons de rejoindre la gare sont calculées d'un coup : le client voit le temps de chacune
/// et passe de l'une à l'autre sans attendre.
private func buildJourneyPlans(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    mainMode: TravelMode,
    kind: TransportHubKind
) async throws -> [AccessMode: JourneyPlan] {
    async let startHubSearch = findNearestHub(kind, near: start)
    async let endHubSearch = findNearestHub(kind, near: end)
    let startHub = await startHubSearch
    let endHub = await endHubSearch
    try Task.checkCancellation()

    var plans: [AccessMode: JourneyPlan] = [:]

    // Départ et arrivée autour de la même gare : le train n'a pas de sens, on y va directement.
    if let startHub, let endHub, straightDistance(startHub.coordinate, endHub.coordinate) < 2_000 {
        let note = "Le départ et l'arrivée sont proches \(kind.nearSame) : trajet direct."
        await withTaskGroup(of: (AccessMode, JourneyPlan?).self) { group in
            for access in AccessMode.allCases {
                group.addTask {
                    guard let segment = try? await roadSegment(from: start, to: end, transportType: access.transportType, fixedSpeed: access.fixedSpeed) else {
                        return (access, nil)
                    }
                    let plan = assembleJourney(
                        segments: [(leg: (title: access.title, image: access.systemImage), segment: segment, isAccess: true)],
                        hubs: [],
                        notes: [note]
                    )
                    return (access, plan)
                }
            }
            for await (access, plan) in group {
                if let plan { plans[access] = plan }
            }
        }
    } else {
        let mainStart = startHub?.coordinate ?? start
        let mainEnd = endHub?.coordinate ?? end
        var notes: [String] = []
        if startHub == nil {
            notes.append("\(kind.notFound) près du départ : le trajet part directement de ton point de départ.")
        }
        if endHub == nil {
            notes.append("\(kind.notFound) près de l'arrivée : le trajet arrive directement à destination.")
        }
        if kind == .station {
            notes.append("Entre les deux gares, ta position suit les grands axes, au plus près des voies ferrées, à la vitesse d'un train.")
        }
        let hubs = [startHub, endHub].compactMap { $0 }
        let finalNotes = notes
        let needsAccess = startHub.map { straightDistance(start, $0.coordinate) > TransportHubKind.alreadyThereDistance } ?? false
        let needsEgress = endHub.map { straightDistance($0.coordinate, end) > TransportHubKind.alreadyThereDistance } ?? false

        // Le voyage principal ne dépend pas de la façon de rejoindre la gare : on le calcule une seule fois.
        let mainSpeed = mainMode.fixedSpeed(customKmh: 50) ?? 13.4
        let mainSegment: JourneySegment
        switch kind {
        case .station:
            // Le train suit les grands axes terrestres, qui longent le plus souvent les voies ferrées.
            if let segment = try? await roadSegment(from: mainStart, to: mainEnd, transportType: .automobile, fixedSpeed: mainSpeed) {
                mainSegment = segment
            } else {
                mainSegment = directSegment(from: mainStart, to: mainEnd, greatCircle: false, speed: mainSpeed)
            }
        case .airport:
            mainSegment = directSegment(from: mainStart, to: mainEnd, greatCircle: true, speed: mainSpeed)
        case .port:
            mainSegment = directSegment(from: mainStart, to: mainEnd, greatCircle: false, speed: mainSpeed)
        }
        try Task.checkCancellation()

        await withTaskGroup(of: (AccessMode, JourneyPlan?).self) { group in
            for access in AccessMode.allCases {
                group.addTask {
                    let accessLeg = (title: access.title, image: access.systemImage)
                    var segments: [(leg: (title: String, image: String), segment: JourneySegment, isAccess: Bool)] = []
                    if needsAccess, let startHub {
                        guard let segment = try? await roadSegment(from: start, to: startHub.coordinate, transportType: access.transportType, fixedSpeed: access.fixedSpeed) else {
                            return (access, nil)
                        }
                        segments.append((leg: accessLeg, segment: segment, isAccess: true))
                    }
                    segments.append((leg: (title: mainMode.title, image: mainMode.systemImage), segment: mainSegment, isAccess: false))
                    if needsEgress, let endHub {
                        guard let segment = try? await roadSegment(from: endHub.coordinate, to: end, transportType: access.transportType, fixedSpeed: access.fixedSpeed) else {
                            return (access, nil)
                        }
                        segments.append((leg: accessLeg, segment: segment, isAccess: true))
                    }
                    return (access, assembleJourney(segments: segments, hubs: hubs, notes: finalNotes))
                }
            }
            for await (access, plan) in group {
                if let plan { plans[access] = plan }
            }
        }
    }

    try Task.checkCancellation()
    guard !plans.isEmpty else {
        throw NSError(domain: "RouteSimulation", code: -1, userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé."])
    }
    return plans
}

/// Trajet avec plusieurs lieux : chaque tronçon suit le mode choisi. Les pauses ne sont pas dans le tracé :
/// elles sont lues à l'arrivée à chaque lieu, donc on peut les changer sans tout recalculer.
private func buildStopsPlan(
    points: [CLLocationCoordinate2D],
    mode: TravelMode,
    customKmh: Double
) async throws -> (plan: RouteSimulationPlan, samples: [RoutePlaybackSample], legs: [TimeInterval]) {
    let fixedSpeed = mode.fixedSpeed(customKmh: customKmh)
    var displayCoordinates: [CLLocationCoordinate2D] = []
    var samples: [RoutePlaybackSample] = []
    var totalDistance: CLLocationDistance = 0
    var legs: [TimeInterval] = []
    let legCount = points.count - 1
    guard legCount > 0 else {
        throw NSError(domain: "RouteSimulation", code: -1, userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé."])
    }

    for index in 0..<legCount {
        try Task.checkCancellation()
        let from = points[index]
        let to = points[index + 1]
        let segment: JourneySegment
        if mode.followsRoads {
            segment = try await roadSegment(from: from, to: to, transportType: mode.transportType, fixedSpeed: fixedSpeed)
        } else {
            segment = directSegment(from: from, to: to, greatCircle: mode == .plane, speed: fixedSpeed ?? 13.4)
        }
        guard !segment.coordinates.isEmpty else {
            throw NSError(domain: "RouteSimulation", code: -1, userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé."])
        }

        // On relie chaque tronçon à la fin du précédent pour éviter tout saut de position.
        let path = (displayCoordinates.last.map { [$0] } ?? []) + segment.coordinates
        let legSamples = buildPlaybackSamples(from: path, speedWays: [], fallbackSpeedMetersPerSecond: segment.speed)
        samples.append(contentsOf: samples.isEmpty ? legSamples : Array(legSamples.dropFirst()))
        displayCoordinates.append(contentsOf: segment.coordinates)
        totalDistance += segment.distance
        legs.append(segment.distance / max(segment.speed, RouteSimulationDefaults.minimumSpeedMetersPerSecond))

        // Lieu intermédiaire atteint : la pause choisie se fait ici (pas à l'arrivée finale).
        if index < legCount - 1, let stop = displayCoordinates.last {
            samples.append(RoutePlaybackSample(coordinate: stop, delayFromPrevious: 0, stopIndex: index))
        }
    }

    guard displayCoordinates.count > 1 else {
        throw NSError(domain: "RouteSimulation", code: -1, userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé."])
    }
    return (
        RouteSimulationPlan(displayCoordinates: displayCoordinates, distance: totalDistance, expectedTravelTime: legs.reduce(0, +)),
        samples,
        legs
    )
}

private struct OpenStreetMapWay {
    let geometry: [CLLocationCoordinate2D]
    let speedLimitMetersPerSecond: CLLocationSpeed
}

private enum OpenStreetMapSpeedLimitService {
    static let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    static let copyrightURL = URL(string: "https://www.openstreetmap.org/copyright")!
    static let boundingBoxPaddingDegrees = 0.0015
    static let nearestWayThreshold: CLLocationDistance = 40
}

private struct OverpassResponse: Decodable {
    let elements: [Element]

    struct Element: Decodable {
        let tags: [String: String]?
        let geometry: [Coordinate]?
    }

    struct Coordinate: Decodable {
        let lat: Double
        let lon: Double
    }
}

private extension MKPolyline {
    var coordinateArray: [CLLocationCoordinate2D] {
        var coordinates = [CLLocationCoordinate2D](
            repeating: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            count: pointCount
        )
        getCoordinates(&coordinates, range: NSRange(location: 0, length: pointCount))
        return coordinates
    }
}

private func interpolateCoordinate(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    fraction: Double
) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(
        latitude: start.latitude + ((end.latitude - start.latitude) * fraction),
        longitude: start.longitude + ((end.longitude - start.longitude) * fraction)
    )
}

private func sampledRouteCoordinates(
    from coordinates: [CLLocationCoordinate2D],
    targetDistance: CLLocationDistance
) -> [CLLocationCoordinate2D] {
    guard coordinates.count > 1 else { return coordinates }

    var sampled = [coordinates[0]]
    for (start, end) in zip(coordinates, coordinates.dropFirst()) {
        let distance = CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
        let segmentCount = max(1, Int(ceil(distance / targetDistance)))
        for index in 1...segmentCount {
            let point = interpolateCoordinate(
                from: start,
                to: end,
                fraction: Double(index) / Double(segmentCount)
            )
            if sampled.last.map(CoordinateSnapshot.init) != CoordinateSnapshot(point) {
                sampled.append(point)
            }
        }
    }

    return sampled
}

/// Trajet d'avion : suit l'arc de grand cercle, comme une vraie route aérienne,
/// au lieu d'une ligne droite sur la carte.
private func greatCircleCoordinates(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    pointCount: Int
) -> [CLLocationCoordinate2D] {
    let lat1 = start.latitude * .pi / 180
    let lon1 = start.longitude * .pi / 180
    let lat2 = end.latitude * .pi / 180
    let lon2 = end.longitude * .pi / 180

    let haversine = pow(sin((lat2 - lat1) / 2), 2) + cos(lat1) * cos(lat2) * pow(sin((lon2 - lon1) / 2), 2)
    let angle = 2 * asin(min(1, sqrt(haversine)))
    let steps = max(1, pointCount)
    // Points confondus ou diamétralement opposés : l'arc n'est pas défini, on garde la ligne droite.
    guard angle > 1e-9, sin(angle) > 1e-9 else { return [start, end] }

    var coordinates: [CLLocationCoordinate2D] = []
    coordinates.reserveCapacity(steps + 1)
    for index in 0...steps {
        let fraction = Double(index) / Double(steps)
        let a = sin((1 - fraction) * angle) / sin(angle)
        let b = sin(fraction * angle) / sin(angle)
        let x = a * cos(lat1) * cos(lon1) + b * cos(lat2) * cos(lon2)
        let y = a * cos(lat1) * sin(lon1) + b * cos(lat2) * sin(lon2)
        let z = a * sin(lat1) + b * sin(lat2)
        coordinates.append(
            CLLocationCoordinate2D(
                latitude: atan2(z, sqrt(x * x + y * y)) * 180 / .pi,
                longitude: atan2(y, x) * 180 / .pi
            )
        )
    }
    return coordinates
}

private func midpointCoordinate(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D
) -> CLLocationCoordinate2D {
    interpolateCoordinate(from: start, to: end, fraction: 0.5)
}

private func distanceAlong(_ coordinates: [CLLocationCoordinate2D]) -> CLLocationDistance {
    zip(coordinates, coordinates.dropFirst()).reduce(0) { total, pair in
        total + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
            .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
    }
}

private func distanceFromPoint(
    _ point: MKMapPoint,
    toSegmentFrom start: MKMapPoint,
    to end: MKMapPoint
) -> CLLocationDistance {
    let dx = end.x - start.x
    let dy = end.y - start.y

    guard dx != 0 || dy != 0 else {
        return point.distance(to: start)
    }

    let projection = max(0, min(1, ((point.x - start.x) * dx + (point.y - start.y) * dy) / ((dx * dx) + (dy * dy))))
    let projectedPoint = MKMapPoint(
        x: start.x + (dx * projection),
        y: start.y + (dy * projection)
    )
    return point.distance(to: projectedPoint)
}

private func parseSpeedLimitMetersPerSecond(from rawValue: String) -> CLLocationSpeed? {
    let normalized = rawValue
        .lowercased()
        .split(separator: ";")
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    guard !normalized.isEmpty else { return nil }
    guard normalized != "none",
          normalized != "signals",
          normalized != "implicit",
          normalized != "walk" else {
        return nil
    }

    let scanner = Scanner(string: normalized)
    guard let numericValue = scanner.scanDouble() else { return nil }

    if normalized.contains("mph") {
        return numericValue * 0.44704
    }
    if normalized.contains("knot") {
        return numericValue * 0.514444
    }

    return numericValue / 3.6
}

private func speedLimitMetersPerSecond(from tags: [String: String]) -> CLLocationSpeed? {
    if let maxspeed = tags["maxspeed"],
       let parsed = parseSpeedLimitMetersPerSecond(from: maxspeed) {
        return parsed
    }

    let directionalValues = [
        tags["maxspeed:forward"],
        tags["maxspeed:backward"]
    ]
        .compactMap { $0 }
        .compactMap(parseSpeedLimitMetersPerSecond(from:))

    guard !directionalValues.isEmpty else { return nil }
    return directionalValues.min()
}

private func overpassQuery(for coordinates: [CLLocationCoordinate2D]) -> String? {
    guard let first = coordinates.first else { return nil }

    var minLatitude = first.latitude
    var maxLatitude = first.latitude
    var minLongitude = first.longitude
    var maxLongitude = first.longitude

    for coordinate in coordinates.dropFirst() {
        minLatitude = min(minLatitude, coordinate.latitude)
        maxLatitude = max(maxLatitude, coordinate.latitude)
        minLongitude = min(minLongitude, coordinate.longitude)
        maxLongitude = max(maxLongitude, coordinate.longitude)
    }

    let padding = OpenStreetMapSpeedLimitService.boundingBoxPaddingDegrees
    let south = minLatitude - padding
    let west = minLongitude - padding
    let north = maxLatitude + padding
    let east = maxLongitude + padding

    let bbox = String(format: "%.6f,%.6f,%.6f,%.6f", south, west, north, east)

    return """
    [out:json][timeout:20];
    (
      way(\(bbox))[highway][maxspeed];
      way(\(bbox))[highway]["maxspeed:forward"];
      way(\(bbox))[highway]["maxspeed:backward"];
    );
    out tags geom;
    """
}

private func fetchOpenStreetMapWays(for coordinates: [CLLocationCoordinate2D]) async throws -> [OpenStreetMapWay] {
    guard let query = overpassQuery(for: coordinates) else { return [] }

    var components = URLComponents(url: OpenStreetMapSpeedLimitService.endpoint, resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "data", value: query)]
    guard let url = components?.url else { return [] }

    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    let (data, response) = try await URLSession.shared.data(for: request)

    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
        throw NSError(
            domain: "OpenStreetMapSpeedLimits",
            code: httpResponse.statusCode,
            userInfo: [NSLocalizedDescriptionKey: "Overpass returned HTTP \(httpResponse.statusCode)."]
        )
    }

    let decoded = try JSONDecoder().decode(OverpassResponse.self, from: data)
    return decoded.elements.compactMap { element in
        guard let tags = element.tags,
              let speedLimit = speedLimitMetersPerSecond(from: tags),
              let geometry = element.geometry?.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }),
              geometry.count > 1 else {
            return nil
        }

        return OpenStreetMapWay(
            geometry: geometry,
            speedLimitMetersPerSecond: speedLimit
        )
    }
}

private func nearestSpeedLimit(
    forSegmentFrom start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    using ways: [OpenStreetMapWay]
) -> CLLocationSpeed? {
    let midpoint = MKMapPoint(midpointCoordinate(from: start, to: end))
    var bestMatch: (speed: CLLocationSpeed, distance: CLLocationDistance)?

    for way in ways {
        for (wayStart, wayEnd) in zip(way.geometry, way.geometry.dropFirst()) {
            let candidateDistance = distanceFromPoint(
                midpoint,
                toSegmentFrom: MKMapPoint(wayStart),
                to: MKMapPoint(wayEnd)
            )

            if bestMatch == nil || candidateDistance < bestMatch!.distance {
                bestMatch = (way.speedLimitMetersPerSecond, candidateDistance)
            }
        }
    }

    guard let bestMatch,
          bestMatch.distance <= OpenStreetMapSpeedLimitService.nearestWayThreshold else {
        return nil
    }

    return bestMatch.speed
}

private func buildPlaybackSamples(
    from displayCoordinates: [CLLocationCoordinate2D],
    speedWays: [OpenStreetMapWay],
    fallbackSpeedMetersPerSecond: CLLocationSpeed
) -> [RoutePlaybackSample] {
    guard let firstCoordinate = displayCoordinates.first else { return [] }

    var samples = [RoutePlaybackSample(coordinate: firstCoordinate, delayFromPrevious: 0)]

    for (start, end) in zip(displayCoordinates, displayCoordinates.dropFirst()) {
        let segmentDistance = CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
        guard segmentDistance > 0 else { continue }

        let speedLimit = nearestSpeedLimit(forSegmentFrom: start, to: end, using: speedWays) ?? fallbackSpeedMetersPerSecond
        let clampedSpeed = max(speedLimit, RouteSimulationDefaults.minimumSpeedMetersPerSecond)
        let segmentTravelTime = segmentDistance / clampedSpeed
        let segmentStepCount = max(1, Int(ceil(segmentTravelTime / RouteSimulationDefaults.playbackTickInterval)))
        let stepDelay = segmentTravelTime / Double(segmentStepCount)

        for index in 1...segmentStepCount {
            let coordinate = interpolateCoordinate(
                from: start,
                to: end,
                fraction: Double(index) / Double(segmentStepCount)
            )
            if samples.last.map({ CoordinateSnapshot($0.coordinate) }) != CoordinateSnapshot(coordinate) {
                samples.append(RoutePlaybackSample(coordinate: coordinate, delayFromPrevious: stepDelay))
            }
        }
    }

    return samples
}

private func fixedSpeedPlaybackSamples(
    displayCoordinates: [CLLocationCoordinate2D],
    speedMetersPerSecond: CLLocationSpeed
) async -> [RoutePlaybackSample] {
    buildPlaybackSamples(
        from: displayCoordinates,
        speedWays: [],
        fallbackSpeedMetersPerSecond: speedMetersPerSecond
    )
}

private func prefetchRoutePlaybackSamples(
    displayCoordinates: [CLLocationCoordinate2D],
    fallbackSpeedMetersPerSecond: CLLocationSpeed
) async -> [RoutePlaybackSample] {
    // Sur un long trajet, la vitesse moyenne de l'itinéraire suffit et évite une attente interminable.
    let isShortRoute = distanceAlong(displayCoordinates) <= RouteSimulationDefaults.speedLimitLookupMaxDistance
    let speedWays = isShortRoute ? ((try? await fetchOpenStreetMapWays(for: displayCoordinates)) ?? []) : []
    return buildPlaybackSamples(
        from: displayCoordinates,
        speedWays: speedWays,
        fallbackSpeedMetersPerSecond: fallbackSpeedMetersPerSecond
    )
}

private enum CoordinateImportError: LocalizedError {
    case emptyFile
    case noCoordinates

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "Le fichier choisi est vide."
        case .noCoordinates:
            return "Aucune coordonnée valide trouvée. Utilise un fichier GPX, GeoJSON, JSON, CSV ou texte avec latitudes et longitudes."
        }
    }
}

private enum CoordinateImportParser {
    static let supportedContentTypes: [UTType] = [
        .plainText,
        .commaSeparatedText,
        .json,
        .xml,
        UTType(filenameExtension: "gpx", conformingTo: .xml) ?? .xml,
        UTType(filenameExtension: "kml", conformingTo: .xml) ?? .xml,
        UTType(filenameExtension: "geojson", conformingTo: .json) ?? .json
    ]

    private enum CoordinateOrder {
        case latitudeLongitude
        case longitudeLatitude
    }

    static func parse(url: URL) throws -> [CLLocationCoordinate2D] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw CoordinateImportError.emptyFile }

        let fileExtension = url.pathExtension.lowercased()
        if fileExtension == "json" || fileExtension == "geojson" {
            if let coordinates = try? parseJSONCoordinates(from: data),
               !coordinates.isEmpty {
                return coordinates
            }
        }

        if fileExtension == "gpx" || fileExtension == "kml" || fileExtension == "xml" {
            let coordinates = parseXMLCoordinates(from: data)
            if !coordinates.isEmpty {
                return coordinates
            }
        }

        if let text = decodedText(from: data) {
            let coordinates = parseInline(text)
            if !coordinates.isEmpty {
                return coordinates
            }
        }

        if let coordinates = try? parseJSONCoordinates(from: data),
           !coordinates.isEmpty {
            return coordinates
        }

        let coordinates = parseXMLCoordinates(from: data)
        if !coordinates.isEmpty {
            return coordinates
        }

        throw CoordinateImportError.noCoordinates
    }

    static func parseInline(_ text: String) -> [CLLocationCoordinate2D] {
        sanitized(parseTextCoordinates(from: text))
    }

    private static func decodedText(from data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .ascii)
    }

    private static func sanitized(_ coordinates: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        var result: [CLLocationCoordinate2D] = []
        for coordinate in coordinates where CLLocationCoordinate2DIsValid(coordinate) {
            if result.last.map(CoordinateSnapshot.init) == CoordinateSnapshot(coordinate) {
                continue
            }
            result.append(coordinate)
        }
        return result
    }

    private static func coordinate(
        first: Double,
        second: Double,
        order: CoordinateOrder
    ) -> CLLocationCoordinate2D? {
        let preferred: CLLocationCoordinate2D
        let fallback: CLLocationCoordinate2D

        switch order {
        case .latitudeLongitude:
            preferred = CLLocationCoordinate2D(latitude: first, longitude: second)
            fallback = CLLocationCoordinate2D(latitude: second, longitude: first)
        case .longitudeLatitude:
            preferred = CLLocationCoordinate2D(latitude: second, longitude: first)
            fallback = CLLocationCoordinate2D(latitude: first, longitude: second)
        }

        if CLLocationCoordinate2DIsValid(preferred) {
            return preferred
        }
        if CLLocationCoordinate2DIsValid(fallback) {
            return fallback
        }
        return nil
    }

    private static func parseJSONCoordinates(from data: Data) throws -> [CLLocationCoordinate2D] {
        let object = try JSONSerialization.jsonObject(with: data)
        return sanitized(coordinates(fromJSONObject: object, order: .latitudeLongitude))
    }

    private static func coordinates(
        fromJSONObject object: Any,
        order: CoordinateOrder
    ) -> [CLLocationCoordinate2D] {
        if let dictionary = object as? [String: Any] {
            if let latitude = numberValue(forAnyKey: ["latitude", "lat"], in: dictionary),
               let longitude = numberValue(forAnyKey: ["longitude", "lon", "lng"], in: dictionary),
               let coordinate = coordinate(first: latitude, second: longitude, order: .latitudeLongitude) {
                return [coordinate]
            }

            if let geometry = dictionary["geometry"] {
                return coordinates(fromJSONObject: geometry, order: order)
            }

            if let type = dictionary["type"] as? String {
                let loweredType = type.lowercased()
                if loweredType == "featurecollection",
                   let features = dictionary["features"] as? [Any] {
                    return features.flatMap { coordinates(fromJSONObject: $0, order: .longitudeLatitude) }
                }
                if loweredType == "geometrycollection",
                   let geometries = dictionary["geometries"] as? [Any] {
                    return geometries.flatMap { coordinates(fromJSONObject: $0, order: .longitudeLatitude) }
                }
                if let coordinateObject = dictionary["coordinates"] {
                    return coordinates(fromJSONObject: coordinateObject, order: .longitudeLatitude)
                }
            }

            return dictionary.values.flatMap { coordinates(fromJSONObject: $0, order: order) }
        }

        if let array = object as? [Any] {
            if array.count >= 2,
               let first = numericValue(array[0]),
               let second = numericValue(array[1]),
               let coordinate = coordinate(first: first, second: second, order: order) {
                return [coordinate]
            }

            return array.flatMap { coordinates(fromJSONObject: $0, order: order) }
        }

        return []
    }

    private static func numericValue(_ value: Any) -> Double? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func numberValue(forAnyKey keys: [String], in dictionary: [String: Any]) -> Double? {
        let keyedValues = Dictionary(uniqueKeysWithValues: dictionary.map { ($0.key.lowercased(), $0.value) })
        for key in keys {
            if let value = keyedValues[key],
               let number = numericValue(value) {
                return number
            }
        }
        return nil
    }

    private static func parseXMLCoordinates(from data: Data) -> [CLLocationCoordinate2D] {
        let collector = XMLCoordinateCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else { return [] }
        return sanitized(collector.coordinates)
    }

    private final class XMLCoordinateCollector: NSObject, XMLParserDelegate {
        var coordinates: [CLLocationCoordinate2D] = []
        private var isCollectingKMLCoordinates = false
        private var kmlCoordinateBuffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.lowercased()
            if ["wpt", "trkpt", "rtept"].contains(name),
               let latitude = Double(attributeDict["lat"] ?? ""),
               let longitude = Double(attributeDict["lon"] ?? ""),
               let coordinate = CoordinateImportParser.coordinate(
                    first: latitude,
                    second: longitude,
                    order: .latitudeLongitude
               ) {
                coordinates.append(coordinate)
            } else if name == "coordinates" {
                isCollectingKMLCoordinates = true
                kmlCoordinateBuffer = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if isCollectingKMLCoordinates {
                kmlCoordinateBuffer += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard elementName.lowercased() == "coordinates" else { return }
            coordinates.append(contentsOf: CoordinateImportParser.parseKMLCoordinateText(kmlCoordinateBuffer))
            isCollectingKMLCoordinates = false
            kmlCoordinateBuffer = ""
        }
    }

    private static func parseKMLCoordinateText(_ text: String) -> [CLLocationCoordinate2D] {
        text
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { token -> CLLocationCoordinate2D? in
                let values = token
                    .split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard values.count >= 2 else { return nil }
                return coordinate(first: values[0], second: values[1], order: .longitudeLatitude)
            }
    }

    private static func parseTextCoordinates(from text: String) -> [CLLocationCoordinate2D] {
        var coordinates: [CLLocationCoordinate2D] = []
        var headerIndices: (latitude: Int, longitude: Int)?

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fields = splitFields(trimmed)
            if headerIndices == nil,
               let detectedHeader = detectHeader(in: fields) {
                headerIndices = detectedHeader
                continue
            }

            if let headerIndices,
               fields.indices.contains(headerIndices.latitude),
               fields.indices.contains(headerIndices.longitude),
               let latitude = numbers(in: fields[headerIndices.latitude]).first,
               let longitude = numbers(in: fields[headerIndices.longitude]).first,
               let coordinate = coordinate(first: latitude, second: longitude, order: .latitudeLongitude) {
                coordinates.append(coordinate)
                continue
            }

            let values = numbers(in: trimmed)
            if values.count >= 2,
               let coordinate = coordinate(first: values[0], second: values[1], order: .latitudeLongitude) {
                coordinates.append(coordinate)
            }
        }

        return coordinates
    }

    private static func splitFields(_ line: String) -> [String] {
        line
            .split { character in
                character == "," ||
                character == ";" ||
                character == "\t"
            }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func detectHeader(in fields: [String]) -> (latitude: Int, longitude: Int)? {
        let lowered = fields.map { $0.lowercased() }
        guard let latitude = lowered.firstIndex(where: { $0 == "lat" || $0 == "latitude" }),
              let longitude = lowered.firstIndex(where: { $0 == "lon" || $0 == "lng" || $0 == "long" || $0 == "longitude" }) else {
            return nil
        }
        return (latitude, longitude)
    }

    private static func numbers(in text: String) -> [Double] {
        let pattern = #"[-+]?(?:\d+(?:\.\d*)?|\.\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return Double(text[matchRange])
        }
    }
}

// MARK: - Bookmark Model

struct LocationBookmark: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    /// Icône (SF Symbol) et adresse lisible, ajoutées le 9 déc. 2026 ; absentes des anciens favoris.
    var icon: String? = nil
    var address: String? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - Search Completer

@MainActor
final class LocationSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Les suggestions privilégient la zone affichée sur la carte (simple préférence, pas un filtre).
    func setRegion(_ region: MKCoordinateRegion) {
        completer.region = region
    }

    func update(query: String) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            results = []
            completer.queryFragment = ""
            return
        }
        completer.queryFragment = query
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        Task { @MainActor in self.results = results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.results = [] }
    }
}

private struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct LocationSimulationView: View {
    @ObservedObject private var tunnel = TunnelManager.shared
    /// Essai gratuit : seules les bases sont ouvertes (téléportation, favoris, retour à la vraie position).
    @ObservedObject private var account = AccountStore.shared
    private var isTrial: Bool { account.status == "trialing" }
    @State private var lockedFeature: String?
    @State private var lockedKey: String?
    private var showUpgrade: Binding<Bool> {
        Binding(get: { lockedFeature != nil }, set: { if !$0 { lockedFeature = nil } })
    }
    /// Lance la fonction si l'offre du compte l'inclut ; sinon, explique quelle offre la débloque.
    private func premium(_ feature: String, _ key: String, _ action: () -> Void) {
        if account.can(key) {
            action()
        } else {
            lockedKey = key
            lockedFeature = feature
        }
    }
    /// Fonction nécessaire pour un mode de trajet.
    private func featureKey(for mode: TravelMode) -> String {
        switch mode {
        case .moto, .train, .boat: return "trips_all"
        case .plane: return "plane"
        default: return "trips_basic"
        }
    }
    @State private var showConnectedStatus = true
    @State private var locationConnectionNotice: String?
    @State private var connectionErrorMessage: String?
    private var isDeviceConnected: Bool {
        tunnel.isConnected && !tunnel.isStarting && tunnel.lastError == nil && connectionErrorMessage == nil
    }
    @ObservedObject private var simulationSession = LocationSimulationSession.shared
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)

    @State private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @State private var routeLoadTask: Task<Void, Never>?
    @State private var routeSpeedPrefetchTask: Task<Void, Never>?
    @State private var routePlaybackTask: Task<Void, Never>?
    @State private var autoReturnTask: Task<Void, Never>?
    @State private var isBusy = false
    /// Vue satellite (photos réelles, comme Snap en mode satellite) ou plan. Satellite par défaut.
    @AppStorage("ctlMapSatellite") private var mapSatellite = true
    /// Champ de recherche de la barre du haut : fermé dès qu'un lieu est choisi.
    @FocusState private var searchFocused: Bool
    /// Nom du lieu choisi par la recherche, affiché au-dessus des coordonnées.
    @State private var selectedPlaceName: String?
    /// Retour visuel du bouton « Changer ma position ici » : en cours, puis réussi.
    private enum TeleportPhase { case idle, running, done }
    @State private var teleportPhase: TeleportPhase = .idle
    @State private var isLoadingRoute = false
    @State private var isPrefetchingRouteSpeeds = false
    @State private var isImportingCoordinates = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    @State private var searchText = ""
    @StateObject private var searchCompleter = LocationSearchCompleter()
    @AppStorage("travelMode") private var travelModeRaw = TravelMode.car.rawValue
    @AppStorage("customSpeedKmh") private var customSpeedKmh = 50.0
    /// Trajet complet (train, avion, bateau) : passer par la gare, l'aéroport ou le port.
    /// Éteint au début de chaque trajet : sinon l'avion fait 3 trajets d'un coup et on s'y perd (Wael, 1er janv. 2027).
    @State private var useTransportHubs = false
    @AppStorage("accessMode") private var accessModeRaw = AccessMode.car.rawValue
    private var accessMode: AccessMode {
        AccessMode(rawValue: accessModeRaw) ?? .car
    }
    @State private var journeyLegs: [JourneyLeg] = []
    @State private var journeyHubs: [TransportHub] = []
    @State private var journeyNotes: [String] = []
    /// Trajet complet calculé pour chaque façon de rejoindre la gare : on passe de l'un à l'autre sans recalcul.
    @State private var journeyPlans: [AccessMode: JourneyPlan] = [:]
    // Étapes, pauses et départ programmé.
    @State private var routeStops: [RouteSearchSelection] = []
    @State private var stopAddition: StopAddition?
    @State private var editedPause: EditedPause?
    /// Durée de chaque tronçon, pauses non comprises.
    @State private var routeLegs: [TimeInterval] = []
    @State private var routeProgress: RouteProgress?
    @State private var skipPause = false
    /// Pourquoi le trajet n'a pas pu être calculé, affiché dans le panneau (pas de fenêtre à fermer).
    @State private var routeProblem: String?
    private struct EditedPause: Identifiable { let id: Int }
    @State private var showCircuits = false
    @State private var showEvents = false
    @State private var showPlanning = false
    @State private var showDuo = false
    @AppStorage("planningSteps") private var planningRaw = "[]"
    @State private var planningTask: Task<Void, Never>?
    @ObservedObject private var duo = DuoStore.shared
    private var planningSteps: Binding<[PlanStep]> {
        Binding(get: { PlanStep.load(planningRaw) }, set: { planningRaw = PlanStep.save($0) })
    }
    /// « Ma maison » : point de départ du faux voyage et d'arrivée du retour discret.
    @AppStorage("homeLatitude") private var homeLatitude: Double = 0
    @AppStorage("homeLongitude") private var homeLongitude: Double = 0
    private var homeCoordinate: CLLocationCoordinate2D? {
        homeLatitude == 0 && homeLongitude == 0 ? nil : CLLocationCoordinate2D(latitude: homeLatitude, longitude: homeLongitude)
    }
    @State private var showDeparturePicker = false
    @State private var scheduledDeparture: Date?
    @State private var departureWaitTask: Task<Void, Never>?
    // Manette : se déplacer en direct.
    @State private var joystickEnabled = false
    @State private var joystickVector: CGVector = .zero
    @AppStorage("joystickSpeed") private var joystickSpeedRaw = JoystickSpeed.walk.rawValue
    @State private var joystickTask: Task<Void, Never>?
    private var travelMode: TravelMode {
        TravelMode(rawValue: travelModeRaw) ?? .car
    }
    @State private var showCustomSpeedPrompt = false
    @State private var customSpeedInput = ""
    /// Le curseur couvre les vitesses courantes ; une vitesse plus haute se tape à la main.
    private var customSpeedSliderBinding: Binding<Double> {
        Binding(
            get: { min(max(customSpeedKmh, 1), RouteSimulationDefaults.customSpeedSliderMaxKmh) },
            set: { customSpeedKmh = $0 }
        )
    }
    @State private var showCoordinateImporter = false
    @State private var showRouteSearch = false
    @State private var routeStartSelection: RouteSearchSelection?
    @State private var routeEndSelection: RouteSearchSelection?
    @State private var routePlan: RouteSimulationPlan?
    @State private var routePolyline: MKPolyline?
    @State private var routePlaybackSamples: [RoutePlaybackSample] = []
    @State private var routePlaybackCoordinate: CLLocationCoordinate2D?
    @State private var simulatedCoordinate: CLLocationCoordinate2D?
    @State private var routeRequestID = UUID()

    private static let routeDurationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()

    // Bookmarks
    @State private var bookmarks: [LocationBookmark] = []
    @State private var showBookmarks = false
    @State private var showSaveBookmark = false
    @State private var newBookmarkName = ""

    private var pairingFilePath: String {
        PairingFileStore.prepareURL().path
    }

    private var pairingExists: Bool {
        FileManager.default.fileExists(atPath: pairingFilePath)
    }

    private var deviceIP: String {
        DeviceConnectionContext.targetIPAddress
    }

    private var routeStartCoordinate: CLLocationCoordinate2D? {
        routeStartSelection?.coordinate
    }

    private var routeEndCoordinate: CLLocationCoordinate2D? {
        routeEndSelection?.coordinate
    }

    private var hasActiveSimulation: Bool {
        simulationSession.isActive || simulatedCoordinate != nil || routePlaybackTask != nil
    }

    private var isRouteRunning: Bool {
        routePlaybackTask != nil || simulationSession.routeCoordinates != nil
    }

    private var hasRouteContext: Bool {
        routeStartSelection != nil ||
        routeEndSelection != nil ||
        routePlan != nil ||
        isLoadingRoute ||
        isPrefetchingRouteSpeeds ||
        routePlaybackCoordinate != nil ||
        simulationSession.routeCoordinates != nil
    }

    private var displayedRouteCoordinate: CLLocationCoordinate2D? {
        simulationSession.routeCoordinates == nil ? routePlaybackCoordinate : simulationSession.coordinate
    }

    private var routeSummaryText: String? {
        guard let routePlan else { return nil }
        let distanceText = Measurement(
            value: routePlan.distance / 1000,
            unit: UnitLength.kilometers
        ).formatted(.measurement(width: .abbreviated, usage: .road))
        let travel = routeLegs.isEmpty ? routePlan.expectedTravelTime : routeLegs.reduce(0, +)
        var parts = [distanceText]
        parts.append(StopPause.durationText(max(1, Int((travel / 60).rounded()))))
        if let arrival = routeSchedule.last?.arrival {
            parts.append("arrivée vers \(tripTimeText(arrival))")
        }
        return parts.joined(separator: " · ")
    }

    /// Icône + petit mot en dessous : sans texte, personne ne devine ce que fait chaque bouton.
    private func toolbarLabel(_ icon: String, _ title: String) -> some View {
        // Icône dans un cadre de hauteur fixe : les icônes hautes (Trajet) ne poussent plus le texte
        // vers le bas, et le « j » de « Trajet » n'est plus coupé par le bord du bouton.
        VStack(spacing: 1) {
            Image(systemName: icon)
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .frame(width: 22, height: 16)
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var routeAttributionLink: some View {
        Link(
            "Vitesses de route © contributeurs OpenStreetMap (ODbL)",
            destination: OpenStreetMapSpeedLimitService.copyrightURL
        )
        .font(.system(size: 9))
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// Suggestions de recherche. Une `List` dans ce VStack se tassait sur une seule ligne coupée :
    /// on empile les lignes nous-mêmes, à leur hauteur naturelle (6 au maximum).
    private var searchResultsListBase: some View {
        let results = Array(searchCompleter.results.prefix(6))
        let typed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 0) {
            if results.isEmpty {
                Button {
                    applyCoordinatesFromSearchText()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26)
                        Text("Rechercher « \(typed) »")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                Button {
                    selectSearchResult(result)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: result.subtitle.isEmpty ? "magnifyingglass" : "mappin.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !result.subtitle.isEmpty {
                                Text(result.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < results.count - 1 {
                    Divider().padding(.leading, 52)
                }
            }
        }
        .frame(maxWidth: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        Group {
            if #available(iOS 26, *) {
                searchResultsListBase
                    .glassEffect(in: .rect(cornerRadius: 16))
            } else {
                searchResultsListBase
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            MapReader { proxy in
                Map(position: $position) {
                    if hasRouteContext {
                        if let routePolyline {
                            MapPolyline(routePolyline)
                                .stroke(.blue.opacity(0.8), lineWidth: 5)
                        }
                        if let routeStartCoordinate {
                            Marker("Départ", coordinate: routeStartCoordinate)
                                .tint(.green)
                        }
                        if let routeEndCoordinate {
                            Marker("Arrivée", coordinate: routeEndCoordinate)
                                .tint(.red)
                        }
                        ForEach(Array(routeStops.enumerated()), id: \.offset) { index, stop in
                            Marker(stop.title, systemImage: stop.isStep ? "cup.and.saucer.fill" : "\(min(destinationNumber(index), 50)).circle.fill", coordinate: stop.coordinate)
                                .tint(stop.isStep ? .purple : .red)
                        }
                        ForEach(Array(journeyHubs.enumerated()), id: \.offset) { _, hub in
                            Marker(hub.name, systemImage: hub.systemImage, coordinate: hub.coordinate)
                                .tint(.orange)
                        }
                        if let displayedRouteCoordinate {
                            Marker("Toi", coordinate: displayedRouteCoordinate)
                                .tint(.blue)
                        }
                    } else if let coordinate {
                        Marker(
                            hasActiveSimulation ? "Tu es ici" : "Lieu choisi",
                            systemImage: hasActiveSimulation ? "location.fill" : "mappin",
                            coordinate: coordinate
                        )
                        .tint(hasActiveSimulation ? Color.accentColor : .red)
                    }
                }
                .mapStyle(mapSatellite ? MapStyle.hybrid(elevation: .realistic) : MapStyle.standard(elevation: .realistic))
                .onTapGesture { point in
                    // Toucher la carte pendant une recherche ferme d'abord le clavier et les suggestions.
                    if searchFocused || !searchCompleter.results.isEmpty {
                        dismissKeyboard()
                        searchCompleter.results = []
                        return
                    }
                    // Un trajet est ouvert : toucher la carte ne doit pas l'effacer. La croix du panneau le ferme.
                    if hasRouteContext { return }
                    if let loc = proxy.convert(point, from: .local) {
                        applySelection(loc)
                    }
                }
                .mapControls {
                    MapCompass()
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    searchCompleter.setRegion(context.region)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12).onChanged { _ in
                        if searchFocused { dismissKeyboard() }
                    }
                )
            }
                .ignoresSafeArea()
                .onChange(of: coordinate.map(CoordinateSnapshot.init)) { _, new in
                    if let new, !joystickEnabled {
                        withAnimation(.easeInOut(duration: 0.9)) {
                        position = .region(
                            MKCoordinateRegion(
                                center: new.coordinate,
                                latitudinalMeters: 1000,
                                longitudinalMeters: 1000
                            )
                        )
                        }
                    }
                }

            VStack(spacing: 0) {
                if showsSearchPanel {
                    searchResultsList
                }

                Spacer()

                if !searchFocused {
                VStack(spacing: 10) {
                    if isImportingCoordinates {
                        ProgressView("Import des coordonnées…")
                            .font(.footnote)
                    }

                    if hasRouteContext {
                        routeControls
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        pinControls
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(14)
                .frame(maxWidth: 520)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12))
                )
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
                .padding(.bottom, 10)
                .padding(.horizontal, 12)
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: hasRouteContext)
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: coordinate.map(CoordinateSnapshot.init))
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: hasActiveSimulation)
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: travelModeRaw)
                .sensoryFeedback(.success, trigger: hasActiveSimulation) { _, active in active }
                .sensoryFeedback(.impact(weight: .light), trigger: hasActiveSimulation) { _, active in !active }
                .sensoryFeedback(.selection, trigger: coordinate.map(CoordinateSnapshot.init))
                .sensoryFeedback(.selection, trigger: travelModeRaw)
                .sensoryFeedback(.error, trigger: showAlert) { _, shown in shown }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            // Le panneau reste en bas (derrière le clavier) au lieu de remonter par-dessus la carte.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(.easeInOut(duration: 0.2), value: searchFocused)
        }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 8) {
            topSearchBar
            UpdateBanner()
            TrialBadge()
            ExpiryBadge()
            if locationConnectionNotice != nil || !isDeviceConnected || showConnectedStatus || tunnel.connectionNotice != nil {
                Group {
                    if let notice = locationConnectionNotice {
                        Label(notice, systemImage: "airplane")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        DeviceConnectionStatusView(errorMessage: connectionErrorMessage)
                    }
                }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
            }
        }
            }
        .task(id: isDeviceConnected) {
            showConnectedStatus = true
            guard isDeviceConnected else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                showConnectedStatus = false
            } catch {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .locationTunnelConnected).receive(on: DispatchQueue.main)) { notification in
            locationConnectionNotice = notification.object as? String
        }
        .task(id: locationConnectionNotice) {
            guard locationConnectionNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            locationConnectionNotice = nil
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: .ctlOpenMapPanel).receive(on: DispatchQueue.main)) { note in
            openMapPanel(note.object as? String)
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .alert("Vitesse du trajet", isPresented: $showCustomSpeedPrompt) {
            TextField("km/h", text: $customSpeedInput)
                .keyboardType(.numberPad)
            Button("Valider") { applyCustomSpeedInput() }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text("Entre la vitesse en km/h, de 1 à 2 000.")
        }
        .alert("Enregistrer ce lieu", isPresented: $showSaveBookmark) {
            TextField("Nom", text: $newBookmarkName)
            Button("Enregistrer") { addBookmark() }
            Button("Annuler", role: .cancel) { newBookmarkName = "" }
        } message: {
            Text("Donne un nom à ce lieu.")
        }
        .sheet(isPresented: showUpgrade) {
            UpgradeSheet(feature: lockedFeature ?? "Cette fonction", tierName: AccountStore.tierName(for: lockedKey ?? "trips_all"), isTrial: isTrial, buyURL: isTrial ? account.buyURL : URL(string: "https://changetaloc.com/tarifs")!) {
                lockedFeature = nil
                lockedKey = nil
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarksView(bookmarks: $bookmarks) { bookmark in
                applySelection(bookmark.coordinate)
                selectedPlaceName = bookmark.name
                showBookmarks = false
            } onSelectDestination: { coordinate, name in
                applySelection(coordinate)
                selectedPlaceName = name
                showBookmarks = false
            } onDelete: { offsets in
                bookmarks.remove(atOffsets: offsets)
                saveBookmarks()
            } onSave: {
                saveBookmarks()
            }
        }
        .sheet(isPresented: $showRouteSearch) {
            RouteSearchSheet(
                initialStart: routeStartSelection,
                initialEnd: routeEndSelection,
                onOpenCircuits: {
                    // Laisse la feuille se fermer avant d'ouvrir la suivante.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showCircuits = true }
                },
                onImportFile: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showCoordinateImporter = true }
                },
                onOpenPlanning: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        premium("Le planning de la journée", "planning") { showPlanning = true }
                    }
                },
                onOpenDuo: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showDuo = true }
                }
            ) { startSelection, endSelection in
                resetRouteSelection()
                routeStartSelection = startSelection
                routeEndSelection = endSelection
                travelModeRaw = TravelMode.car.rawValue
                refreshRoute()
            }
        }
        .sheet(isPresented: $showEvents) {
            EventsSheet(
                onSelect: { title, eventCoordinate in
                    showEvents = false
                    applySelection(eventCoordinate)
                    selectedPlaceName = title
                },
                onTrip: { event in
                    showEvents = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { startEventTrip(event) }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showPlanning) {
            PlanningSheet(
                steps: planningSteps,
                placeTitle: coordinate == nil ? nil : placeTitle,
                placeCoordinate: coordinate,
                isRunning: planningTask != nil,
                onStart: {
                    showPlanning = false
                    startPlanning()
                },
                onStop: stopPlanning
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showDuo) {
            DuoSheet(
                canCreate: account.can("duo"),
                canJoin: account.status == "active",
                onLocked: {
                    showDuo = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { premium("Le mode duo", "duo") {} }
                },
                onJoinLocked: {
                    showDuo = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        lockedKey = "trips_basic"
                        lockedFeature = "Rejoindre un duo"
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            DuoStore.shared.onFollow = { target in followDuo(target) }
            DuoStore.shared.onEnded = {
                alertTitle = "Le duo est terminé"
                alertMessage = "Ton pote a arrêté le duo. Ta position reste là où vous étiez."
                showAlert = true
            }
        }
        .sheet(isPresented: $showCircuits) {
            CircuitsSheet { circuit in
                showCircuits = false
                loadCircuit(circuit)
            }
        }
        .sheet(item: $stopAddition) { addition in
            StopSearchSheet(isStep: addition.id != "destination") { title, stopCoordinate in
                stopAddition = nil
                addPlace(title: title, at: stopCoordinate, as: addition)
            }
        }
        .sheet(item: $editedPause) { edited in
            if routeStops.indices.contains(edited.id) {
                StopPauseSheet(
                    place: routeStops[edited.id].title,
                    initial: routeStops[edited.id].pause,
                    arrival: routeSchedule.indices.contains(edited.id) ? routeSchedule[edited.id].arrival : nil,
                    canApplyEverywhere: routeStops.count > 1
                ) { pause, everywhere in
                    editedPause = nil
                    setPause(pause, at: edited.id, everywhere: everywhere)
                }
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $showDeparturePicker) {
            DepartureTimeSheet(initial: scheduledDeparture ?? Date().addingTimeInterval(15 * 60)) { date in
                scheduledDeparture = date
                showDeparturePicker = false
            } onDepartNow: {
                scheduledDeparture = nil
                showDeparturePicker = false
            }
            .presentationDetents([.medium, .large])
        }
        .fileImporter(
            isPresented: $showCoordinateImporter,
            allowedContentTypes: CoordinateImportParser.supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            importCoordinates(result)
        }
        .onAppear {
            loadBookmarks()
            AppExpiry.scheduleReminders()
            if let routeCoordinates = simulationSession.routeCoordinates {
                coordinate = nil
                routePolyline = makeRoutePolyline(for: routeCoordinates)
                routeStartSelection = routeCoordinates.first.map {
                    RouteSearchSelection(title: "Départ", coordinate: $0)
                }
                routeEndSelection = routeCoordinates.last.map {
                    RouteSearchSelection(title: "Arrivée", coordinate: $0)
                }
                if let routePolyline {
                    position = .rect(routePolyline.boundingMapRect)
                }
            } else if let activeCoordinate = simulationSession.coordinate {
                coordinate = activeCoordinate
                simulatedCoordinate = activeCoordinate
            }
        }
        .onDisappear {
            stopJoystickLoop()
            locationConnectionNotice = nil
            routeLoadTask?.cancel()
            routeLoadTask = nil
            routeSpeedPrefetchTask?.cancel()
            routeSpeedPrefetchTask = nil
            endBackgroundTask()
        }
    }

    // MARK: - Bookmarks

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: "locationBookmarks"),
              let decoded = try? JSONDecoder().decode([LocationBookmark].self, from: data) else { return }
        bookmarks = decoded
    }

    private func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "locationBookmarks")
        }
    }

    private func addBookmark() {
        guard let coord = coordinate else { return }
        let name = newBookmarkName.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = LocationBookmark(
            name: name.isEmpty ? String(format: "%.4f, %.4f", coord.latitude, coord.longitude) : name,
            latitude: coord.latitude,
            longitude: coord.longitude,
            icon: PlaceIcon.other.rawValue,
            address: selectedPlaceName
        )
        bookmarks.append(bookmark)
        saveBookmarks()
        newBookmarkName = ""
    }

    private func applyCustomSpeedInput() {
        let digits = customSpeedInput.filter(\.isNumber)
        guard let value = Double(digits) else { return }
        let range = RouteSimulationDefaults.customSpeedRangeKmh
        customSpeedKmh = min(max(value, range.lowerBound), range.upperBound)
        refreshRoute()
    }

    /// Affiche le trajet complet déjà calculé pour cette façon de rejoindre la gare.
    private func applyJourneyPlan(for access: AccessMode, fitMap: Bool = false) {
        guard let plan = journeyPlans[access] else { return }
        let plans = journeyPlans
        setRoutePlan(
            RouteSimulationPlan(
                displayCoordinates: plan.displayCoordinates,
                distance: plan.distance,
                expectedTravelTime: plan.duration
            )
        )
        journeyPlans = plans
        routePlaybackSamples = plan.samples
        routeLegs = [plan.duration]
        journeyLegs = plan.legs
        journeyHubs = plan.hubs
        journeyNotes = plan.notes
        if fitMap, let routePolyline {
            position = .rect(routePolyline.boundingMapRect)
        }
    }

    private func setRoutePlan(_ plan: RouteSimulationPlan?) {
        routePlan = plan
        if plan == nil {
            journeyLegs = []
            journeyHubs = []
            journeyNotes = []
            journeyPlans = [:]
        }
        routePolyline = plan.flatMap { makeRoutePolyline(for: $0.displayCoordinates) }
    }

    private func makeRoutePolyline(for coordinates: [CLLocationCoordinate2D]) -> MKPolyline? {
        guard coordinates.count > 1 else { return nil }
        return coordinates.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return MKPolyline(coordinates: baseAddress, count: buffer.count)
        }
    }

    // MARK: - Location

    /// Barre du haut : recherche sur toute la largeur + bouton Satellite / Plan.
    private var topSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Ville, adresse, lieu…", text: $searchText)
                    .focused($searchFocused)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onChange(of: searchText) { _, newValue in
                        searchCompleter.update(query: newValue)
                    }
                    .onSubmit {
                        applyCoordinatesFromSearchText()
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        searchCompleter.results = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Effacer")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .modifier(GlassCapsule())
            .onTapGesture { searchFocused = true }

            if searchFocused {
                Button("Annuler") {
                    searchText = ""
                    searchCompleter.results = []
                    dismissKeyboard()
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
            Button {
                withAnimation(.easeInOut(duration: 0.3)) { mapSatellite.toggle() }
            } label: {
                Image(systemName: mapSatellite ? "map.fill" : "globe.europe.africa.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .modifier(GlassCapsule())
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(.primary)
            .accessibilityLabel(mapSatellite ? "Afficher le plan" : "Afficher la vue satellite")
            }
        }
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.2), value: searchFocused)
    }

    /// Suggestions visibles : dès qu'il y en a, ou pendant la saisie (indice « Rechercher … »).
    private var showsSearchPanel: Bool {
        !searchCompleter.results.isEmpty
            || (searchFocused && searchText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2)
    }

    /// Onglets du bas Destinations / Trajets / Événements.
    private func openMapPanel(_ name: String?) {
        guard let name, let shortcut = MapPanelShortcut(rawValue: name) else { return }
        dismissKeyboard()
        if shortcut != .destinations, isBusy || isRouteRunning || departureWaitTask != nil {
            alertTitle = "Un trajet est en cours"
            alertMessage = "Arrête d'abord le trajet en cours, puis réessaie."
            showAlert = true
            return
        }
        switch shortcut {
        case .destinations: showBookmarks = true
        case .routes: premium("Les trajets", "trips_basic") { showRouteSearch = true }
        case .events: premium("Les événements en direct", "events") { showEvents = true }
        }
    }

    private func toggleJoystick() {
        dismissKeyboard()
        if joystickEnabled {
            stopJoystickLoop()
        } else {
            premium("La manette", "joystick") {
                joystickEnabled = true
                startJoystickLoop()
            }
        }
    }

    /// Ferme le clavier (FocusState + repli UIKit).
    private func dismissKeyboard() {
        searchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func selectSearchResult(_ result: MKLocalSearchCompletion) {
        searchText = ""
        searchCompleter.results = []
        dismissKeyboard()

        let request = MKLocalSearch.Request(completion: result)
        MKLocalSearch(request: request).start { response, _ in
            DispatchQueue.main.async {
                if let item = response?.mapItems.first {
                    applySelection(item.placemark.coordinate)
                    selectedPlaceName = item.name ?? result.title
                } else {
                    alertTitle = "Lieu introuvable"
                    alertMessage = "Impossible d'ouvrir « \(result.title) ». Réessaie ou choisis une autre suggestion."
                    showAlert = true
                }
            }
        }
    }

    private func applyCoordinatesFromSearchText() {
        dismissKeyboard()
        let importedCoordinates = CoordinateImportParser.parseInline(searchText)
        guard importedCoordinates.isEmpty else {
            searchText = ""
            searchCompleter.results = []
            applyImportedCoordinates(importedCoordinates, sourceName: "Import")
            return
        }

        // Du texte et non des coordonnées : on prend la première suggestion, sinon on cherche le lieu tapé.
        if let firstResult = searchCompleter.results.first {
            selectSearchResult(firstResult)
            return
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        MKLocalSearch(request: request).start { response, _ in
            DispatchQueue.main.async {
                guard let item = response?.mapItems.first else {
                    alertTitle = "Lieu introuvable"
                    alertMessage = "Aucun lieu trouvé pour « \(query) ». Vérifie l'orthographe ou ajoute la ville."
                    showAlert = true
                    return
                }
                searchText = ""
                searchCompleter.results = []
                applySelection(item.placemark.coordinate)
                selectedPlaceName = item.name ?? query
            }
        }
    }

    private func importCoordinates(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let sourceName = url.deletingPathExtension().lastPathComponent
            isImportingCoordinates = true

            Task {
                do {
                    let coordinates = try await Task.detached(priority: .userInitiated) {
                        try CoordinateImportParser.parse(url: url)
                    }.value

                    await MainActor.run {
                        isImportingCoordinates = false
                        applyImportedCoordinates(
                            coordinates,
                            sourceName: sourceName.isEmpty ? "Import" : sourceName
                        )
                    }
                } catch {
                    await MainActor.run {
                        isImportingCoordinates = false
                        showImportError(error)
                    }
                }
            }
        case .failure(let error):
            showImportError(error)
        }
    }

    private func applyImportedCoordinates(
        _ importedCoordinates: [CLLocationCoordinate2D],
        sourceName: String
    ) {
        guard !isRouteRunning else { return }

        let coordinates = importedCoordinates.filter(CLLocationCoordinate2DIsValid)
        guard let firstCoordinate = coordinates.first else {
            showImportError(CoordinateImportError.noCoordinates)
            return
        }

        if coordinates.count == 1 {
            applySelection(firstCoordinate)
            return
        }

        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        routeRequestID = UUID()
        setRoutePlan(nil)
        routePlaybackSamples = []
        routePlaybackCoordinate = nil
        isLoadingRoute = false
        isPrefetchingRouteSpeeds = false
        coordinate = nil

        let displayCoordinates = sampledRouteCoordinates(
            from: coordinates,
            targetDistance: RouteSimulationDefaults.pathSamplingDistance
        )

        guard displayCoordinates.count > 1,
              let lastCoordinate = displayCoordinates.last else {
            applySelection(firstCoordinate)
            return
        }

        let distance = distanceAlong(displayCoordinates)
        let fallbackSpeed = RouteSimulationDefaults.importedRouteFallbackSpeedMetersPerSecond
        routeStartSelection = RouteSearchSelection(title: "\(sourceName) : départ", coordinate: firstCoordinate)
        routeEndSelection = RouteSearchSelection(title: "\(sourceName) : arrivée", coordinate: lastCoordinate)
        setRoutePlan(RouteSimulationPlan(
            displayCoordinates: displayCoordinates,
            distance: distance,
            expectedTravelTime: distance / fallbackSpeed
        ))

        if let routePolyline {
            position = .rect(routePolyline.boundingMapRect)
        }

        let requestID = UUID()
        routeRequestID = requestID
        isPrefetchingRouteSpeeds = true
        routeSpeedPrefetchTask = Task.detached(priority: .utility) {
            let playbackSamples = await prefetchRoutePlaybackSamples(
                displayCoordinates: displayCoordinates,
                fallbackSpeedMetersPerSecond: fallbackSpeed
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard routeRequestID == requestID else { return }
                routePlaybackSamples = playbackSamples
                isPrefetchingRouteSpeeds = false
            }
        }
    }

    private func showImportError(_ error: Error) {
        alertTitle = "Import impossible"
        alertMessage = error.localizedDescription
        showAlert = true
    }

    private var canShowJoystick: Bool {
        hasActiveSimulation && !isRouteRunning && departureWaitTask == nil
    }

    /// « Ferme puis rouvre Snapchat » + retour à la vraie position, sur une seule ligne.
    private var activeFooter: some View {
        HStack(spacing: 10) {
            Label("Ferme puis rouvre Snapchat pour voir ta loc.", systemImage: "info.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: clear) {
                Label("Vraie position", systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Color.red.opacity(0.16), in: Capsule())
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(.red)
            .disabled(!pairingExists || isBusy)
            .accessibilityLabel("Retour à ma vraie position")
        }
        .transition(.opacity)
    }

    @ViewBuilder
    private var pinControls: some View {
        if let coord = coordinate {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(hasActiveSimulation ? Color.green : Color.secondary.opacity(0.6))
                            .frame(width: 7, height: 7)
                            .symbolEffect(.pulse, isActive: hasActiveSimulation)
                        Text(hasActiveSimulation ? "Position changée" : "Lieu choisi")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasActiveSimulation ? Color.green : Color.secondary)
                            .contentTransition(.opacity)
                    }
                    Text(placeTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                Button {
                    dismissKeyboard()
                    newBookmarkName = selectedPlaceName ?? ""
                    showSaveBookmark = true
                } label: {
                    Image(systemName: "star")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .foregroundStyle(.primary)
                .disabled(isRouteRunning)
                .accessibilityLabel("Enregistrer ce lieu")
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        coordinate = nil
                        selectedPlaceName = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .foregroundStyle(.secondary)
                .disabled(isRouteRunning || joystickEnabled)
                .accessibilityLabel("Fermer")
            }

            HStack(spacing: 10) {
                Button(action: simulate) {
                    HStack(spacing: 8) {
                        switch teleportPhase {
                        case .running:
                            ProgressView().tint(.black)
                            Text("Téléportation en cours…")
                        case .done:
                            Image(systemName: "checkmark.circle.fill")
                            Text("Position changée !")
                        case .idle:
                            if isBusy {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "location.fill")
                            }
                            Text("Changer ma position ici")
                        }
                    }
                    .contentTransition(.opacity)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(!pairingExists || isBusy || isLoadingRoute || teleportPhase == .running)
                .opacity(!pairingExists ? 0.5 : 1)

                if canShowJoystick {
                    Button(action: toggleJoystick) {
                        Image(systemName: joystickEnabled ? "xmark" : (isTrial ? "lock.fill" : "gamecontroller.fill"))
                            .font(.title3.weight(.semibold))
                            .frame(width: 52, height: 52)
                            .background(
                                joystickEnabled ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .foregroundStyle(.primary)
                    .disabled(isBusy)
                    .accessibilityLabel(joystickEnabled ? "Fermer la manette" : "Manette : avancer en direct")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }

            if !isRouteRunning {
                travelShortcuts
            }

            joystickSection

            if hasActiveSimulation && !isRouteRunning {
                activeFooter
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "hand.tap.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choisis où tu veux être")
                        .font(.headline)
                    Text("Touche la carte ou cherche un lieu en haut.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if hasActiveSimulation {
                activeFooter
            }
        }
    }

    /// Faux voyage, « C'est chez moi » et retour discret, sous le bouton principal.
    private var travelShortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shortcutButton(account.can("fake_trip") ? "Faux voyage" : "Faux voyage 🔒", "airplane.departure", action: startFakeTrip)
                if hasActiveSimulation {
                    shortcutButton(account.can("discreet_return") ? "Rentrer discrètement" : "Rentrer discrètement 🔒", "car.fill", action: startDiscreetReturn)
                }
                shortcutButton(isHomeHere ? "Ma maison" : "C'est chez moi", isHomeHere ? "house.fill" : "house", action: setHomeHere)
                // Planning et Duo se lancent depuis Trajets ; ici seulement quand ils tournent, pour les retrouver ou les arrêter.
                if planningTask != nil {
                    shortcutButton("Planning en cours", "calendar.badge.clock") { showPlanning = true }
                }
                if duo.role != nil {
                    shortcutButton(duo.role == .leader ? "Duo \(duo.code ?? "")" : "Duo : tu suis", "person.2.fill") { showDuo = true }
                }
            }
        }
    }

    private var isHomeHere: Bool {
        guard let home = homeCoordinate, let coord = coordinate else { return false }
        return abs(home.latitude - coord.latitude) < 0.00001 && abs(home.longitude - coord.longitude) < 0.00001
    }

    private func shortcutButton(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.primary)
        .disabled(isBusy || departureWaitTask != nil)
    }

    private func setHomeHere() {
        guard let coord = coordinate else { return }
        homeLatitude = coord.latitude
        homeLongitude = coord.longitude
        UserDefaults.standard.set(selectedPlaceName ?? "", forKey: "homeAddress")
        alertTitle = "C'est noté : ta maison"
        alertMessage = "Elle sert de départ au faux voyage et d'arrivée au retour discret."
        showAlert = true
    }

    /// Faux voyage : de ta position (ou de ta maison) au lieu choisi, en voiture au départ. On change ensuite de moyen de transport.
    private func startFakeTrip() {
        premium("Le faux voyage", "fake_trip") {
            guard let destination = coordinate else { return }
            guard let start = simulationSession.coordinate ?? homeCoordinate else {
                alertTitle = "D'où tu pars ?"
                alertMessage = "Choisis d'abord ta maison : touche ton adresse sur la carte, puis « C'est chez moi »."
                showAlert = true
                return
            }
            let title = placeTitle
            stopJoystickLoop()
            resetRouteSelection()
            routeStartSelection = RouteSearchSelection(title: simulationSession.coordinate == nil ? "Ma maison" : "Ma position", coordinate: start)
            routeEndSelection = RouteSearchSelection(title: title, coordinate: destination)
            travelModeRaw = TravelMode.car.rawValue
            refreshRoute()
        }
    }

    /// Retour discret : au lieu de revenir d'un coup, on rentre à la maison en voiture.
    private func startDiscreetReturn() {
        premium("Le retour discret", "discreet_return") {
            guard let start = simulationSession.coordinate else { return }
            guard let home = homeCoordinate else {
                alertTitle = "Où est ta maison ?"
                alertMessage = "Touche ton adresse sur la carte, puis « C'est chez moi ». Ensuite tu pourras rentrer discrètement."
                showAlert = true
                return
            }
            stopJoystickLoop()
            resetRouteSelection()
            routeStartSelection = RouteSearchSelection(title: "Ma position", coordinate: start)
            routeEndSelection = RouteSearchSelection(title: "Ma maison", coordinate: home)
            travelModeRaw = TravelMode.car.rawValue
            refreshRoute()
        }
    }

    /// Aller-retour à un événement : départ de ta position (ou de ta maison), voiture ou avion au-delà de 300 km,
    /// tu restes sur place pendant l'événement, puis retour à la maison.
    private func startEventTrip(_ event: LiveEvent) {
        premium("Les événements en direct", "events") {
            guard let start = simulationSession.coordinate ?? homeCoordinate else {
                alertTitle = "D'où tu pars ?"
                alertMessage = "Choisis d'abord ta maison : touche ton adresse sur la carte, puis « C'est chez moi »."
                showAlert = true
                return
            }
            let venue = CLLocationCoordinate2D(latitude: event.lat, longitude: event.lon)
            let back = homeCoordinate ?? start
            let far = CLLocation(latitude: start.latitude, longitude: start.longitude)
                .distance(from: CLLocation(latitude: venue.latitude, longitude: venue.longitude)) > 300_000
            let iso = ISO8601DateFormatter()
            var minutes = 150.0
            if let end = iso.date(from: event.end) {
                if event.live == true {
                    minutes = end.timeIntervalSinceNow / 60
                } else if let begin = iso.date(from: event.start) {
                    minutes = end.timeIntervalSince(begin) / 60
                }
            }
            let stay = [60, 120, 180, 240].min { abs(Double($0) - minutes) < abs(Double($1) - minutes) } ?? 120
            stopJoystickLoop()
            resetRouteSelection()
            routeStartSelection = RouteSearchSelection(title: simulationSession.coordinate == nil ? "Ma maison" : "Ma position", coordinate: start)
            routeStops = [RouteSearchSelection(title: "\(event.title) — \(event.venue)", coordinate: venue, pause: .minutes(stay))]
            routeEndSelection = RouteSearchSelection(title: homeCoordinate == nil ? "Retour au départ" : "Retour à la maison", coordinate: back)
            travelModeRaw = (far ? TravelMode.plane : TravelMode.car).rawValue
            refreshRoute()
        }
    }

    /// Planning : à chaque heure prévue, la position part toute seule pour le lieu de l'étape.
    private func startPlanning() {
        premium("Le planning de la journée", "planning") {
            let steps = PlanStep.load(planningRaw).compactMap { step in step.nextDate.map { (step, $0) } }
            guard !steps.isEmpty else {
                alertTitle = "Planning vide pour aujourd'hui"
                alertMessage = "Toutes les heures de ton planning sont déjà passées : ajoute des étapes plus tard dans la journée."
                showAlert = true
                return
            }
            planningTask?.cancel()
            beginBackgroundTask()
            planningTask = Task { @MainActor in
                for (step, date) in steps {
                    let wait = date.timeIntervalSinceNow
                    if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    guard !Task.isCancelled else { return }
                    if isRouteRunning { cancelRoutePlayback(resetMarker: true) }
                    applySelection(step.coordinate)
                    selectedPlaceName = step.title
                    moveSilently(to: step.coordinate)
                }
                planningTask = nil
            }
            alertTitle = "Planning lancé"
            alertMessage = "\(steps.count) étape\(steps.count > 1 ? "s" : "") aujourd'hui. Garde l'app ouverte (ou en arrière-plan) avec le VPN activé."
            showAlert = true
        }
    }

    private func stopPlanning() {
        planningTask?.cancel()
        planningTask = nil
    }

    /// Mode duo (suiveur) : on se place à côté du pote.
    private func followDuo(_ target: CLLocationCoordinate2D) {
        guard !isRouteRunning, departureWaitTask == nil else { return }
        moveSilently(to: target)
    }

    /// Change la position sans animation ni message (planning, duo).
    private func moveSilently(to coord: CLLocationCoordinate2D) {
        guard pairingExists, !isBusy else { return }
        stopJoystickLoop()
        runLocationCommand(
            errorTitle: "Changement impossible",
            errorMessage: { code in LocationFailureMessage.text(code: code) },
            operation: { locationUpdateCode(for: coord) }
        ) {
            routePlaybackCoordinate = nil
            beginBackgroundTask()
            LocationSimulationSession.shared.clearRoute()
            startResendLoop(with: coord)
        }
    }

    private var placeTitle: String {
        if let name = selectedPlaceName, !name.isEmpty { return name }
        return "Point sur la carte"
    }

    private func legDurationText(_ duration: TimeInterval) -> String {
        guard duration >= 60 else { return "< 1 min" }
        return Self.routeDurationFormatter.string(from: duration) ?? ""
    }

    /// « Voiture 12 min → Train 2 h → À pied 8 min », puis les remarques éventuelles.
    private var journeySummary: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(journeyLegs.enumerated()), id: \.element.id) { index, leg in
                        if index > 0 {
                            Image(systemName: "arrow.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.primary.opacity(0.6))
                        }
                        Label("\(leg.title) \(legDurationText(leg.duration))", systemImage: leg.systemImage)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
            }
            ForEach(journeyNotes, id: \.self) { note in
                Label(note, systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .multilineTextAlignment(.leading)
            }
        }
    }

    /// Bouton « À pied 12 min » : le temps réel pour rejoindre la gare et en repartir avec ce moyen.
    private func accessModeButton(_ mode: AccessMode) -> some View {
        let selected = mode.rawValue == accessModeRaw
        let plan = journeyPlans[mode]
        let timeText: String
        if let plan {
            timeText = plan.accessDuration < 30 ? "Sur place" : legDurationText(plan.accessDuration)
        } else if isLoadingRoute {
            timeText = "…"
        } else if journeyPlans.isEmpty {
            timeText = " "
        } else {
            timeText = "Indisponible"
        }
        return Button {
            accessModeRaw = mode.rawValue
        } label: {
            VStack(spacing: 3) {
                Image(systemName: mode.systemImage)
                    .font(.body.weight(.semibold))
                    .frame(height: 18)
                Text(mode.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                Text(timeText)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(selected ? Color.black : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(
                selected ? Color.accentColor : Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!journeyPlans.isEmpty && plan == nil)
        .accessibilityLabel("\(mode.title), \(timeText)")
    }

    /// Réglages du trajet complet : passer par la gare (ou l'aéroport, le port) et comment la rejoindre.
    @ViewBuilder
    private var journeyOptions: some View {
        if let hubKind = travelMode.hubKind {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $useTransportHubs) {
                    Label("Passer par \(hubKind.article)", systemImage: hubKind.systemImage)
                        .font(.footnote.weight(.semibold))
                }
                .onChange(of: useTransportHubs) { _, _ in
                    refreshRoute()
                }
                if useTransportHubs {
                    Text("Pour rejoindre \(hubKind.article) et en repartir :")
                        .font(.caption)
                        .foregroundStyle(Color.primary.opacity(0.6))
                    HStack(spacing: 8) {
                        ForEach(AccessMode.allCases) { mode in
                            accessModeButton(mode)
                        }
                    }
                    .onChange(of: accessModeRaw) { _, _ in
                        if journeyPlans[accessMode] != nil {
                            // Déjà calculé : le trajet change tout de suite.
                            applyJourneyPlan(for: accessMode)
                        } else if !isLoadingRoute {
                            refreshRoute()
                        }
                    }
                }
            }
            .disabled(isBusy || isRouteRunning)
            .opacity(isRouteRunning ? 0.55 : 1)
        }
    }

    /// Manette : la position avance en direct dans la direction choisie.
    @ViewBuilder
    private var joystickSection: some View {
        if hasActiveSimulation && !isRouteRunning && departureWaitTask == nil {
            VStack(spacing: 10) {
                if joystickEnabled {
                    HStack(alignment: .center, spacing: 14) {
                        JoystickPad(vector: $joystickVector, size: 128)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(JoystickSpeed.allCases) { speed in
                                let selected = speed.rawValue == joystickSpeedRaw
                                Button {
                                    joystickSpeedRaw = speed.rawValue
                                } label: {
                                    Label("\(speed.title) · \(speed.kmh) km/h", systemImage: speed.systemImage)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 30)
                                        .foregroundStyle(selected ? Color.black : Color.primary)
                                        .background(
                                            selected ? Color.accentColor : Color.primary.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                }
                                .buttonStyle(PressableButtonStyle())
                            }
                        }
                    }
                    Text("Fais glisser le rond vers où tu veux aller : ta position avance en direct. Relâche pour t'arrêter.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private func startJoystickLoop() {
        joystickTask?.cancel()
        joystickTask = Task { @MainActor in
            let tick: Double = 0.5
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                guard !Task.isCancelled else { return }
                guard joystickEnabled, hasActiveSimulation, !isRouteRunning, !isBusy,
                      let current = simulatedCoordinate ?? coordinate else { continue }
                let east = Double(joystickVector.dx)
                let north = Double(joystickVector.dy)
                let magnitude = min(1, (east * east + north * north).squareRoot())
                guard magnitude > 0.12 else { continue }
                let speed = (JoystickSpeed(rawValue: joystickSpeedRaw) ?? .walk).metersPerSecond
                let next = joystickStep(from: current, east: east, north: north, meters: speed * tick * magnitude)
                coordinate = next
                LocationSimulationCommandQueue.shared.async {
                    _ = locationUpdateCode(for: next)
                }
                startResendLoop(with: next)
                withAnimation(.linear(duration: tick)) {
                    position = .region(MKCoordinateRegion(center: next, latitudinalMeters: 600, longitudinalMeters: 600))
                }
            }
        }
    }

    private func stopJoystickLoop() {
        joystickTask?.cancel()
        joystickTask = nil
        joystickEnabled = false
        joystickVector = .zero
    }

    // MARK: Lieux du trajet

    /// Tous les lieux après le départ, dans l'ordre : ceux de `routeStops`, puis la dernière destination.
    private var tripPlaces: [RouteSearchSelection] {
        routeStops + [routeEndSelection].compactMap { $0 }
    }

    /// Numéro affiché d'une destination : les étapes ne comptent pas.
    private func destinationNumber(_ index: Int) -> Int {
        tripPlaces.prefix(index + 1).filter { !$0.isStep }.count
    }

    /// Heures d'arrivée prévues à chaque lieu, pauses comprises.
    private var routeSchedule: [(arrival: Date, leave: Date)] {
        guard routeLegs.count == tripPlaces.count else { return [] }
        var now = scheduledDeparture ?? Date()
        return zip(routeLegs, tripPlaces).map { leg, place in
            let arrival = now.addingTimeInterval(leg)
            now = place.pause.leaveDate(arrival: arrival)
            return (arrival, now)
        }
    }

    private func addPlace(title: String, at coordinate: CLLocationCoordinate2D, as addition: StopAddition) {
        switch addition {
        case .destination:
            // La destination actuelle devient un passage ; la nouvelle est la fin du trajet.
            if var previous = routeEndSelection {
                previous.pause = .minutes(30)
                routeStops.append(previous)
            }
            routeEndSelection = RouteSearchSelection(title: title, coordinate: coordinate)
        case .step(let index):
            routeStops.insert(
                RouteSearchSelection(title: title, coordinate: coordinate, isStep: true, pause: .minutes(15)),
                at: min(max(index, 0), routeStops.count)
            )
        }
        refreshRoute()
    }

    private func removePlace(at index: Int) {
        if routeStops.indices.contains(index) {
            routeStops.remove(at: index)
        } else if var last = routeStops.popLast() {
            last.isStep = false
            last.pause = .none
            routeEndSelection = last
        }
        refreshRoute()
    }

    /// Changer une pause ne recalcule pas le trajet : seules les heures bougent.
    private func setPause(_ pause: StopPause, at index: Int, everywhere: Bool) {
        for i in routeStops.indices where everywhere || i == index {
            routeStops[i].pause = pause
        }
    }

    /// Plans répond « erreur du serveur » quand il y a la mer entre les deux : impossible de savoir si c'est la connexion.
    /// On propose donc l'avion, et « Réessayer » est toujours à côté.
    private func routeProblemText(_ error: Error, mode: TravelMode, several: Bool) -> String {
        if several { return "Un des lieux n'est pas joignable comme ça. Change de transport, ou retire-le." }
        return mode.followsRoads ? "Pas de route trouvée. Essaie l'avion ou le bateau." : "Aucun trajet trouvé. Essaie un autre lieu."
    }

    /// Départ, destinations et étapes, l'un sous l'autre.
    private var placesList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(Color.green).frame(width: 10, height: 10).frame(width: 22)
                Text(routeStartSelection?.title ?? "Départ").font(.subheadline).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 32)
            ForEach(Array(tripPlaces.enumerated()), id: \.offset) { index, place in
                placeRow(index, place)
            }
        }
    }

    private func placeRow(_ index: Int, _ place: RouteSearchSelection) -> some View {
        HStack(spacing: 10) {
            Group {
                if place.isStep {
                    Image(systemName: "cup.and.saucer.fill").font(.caption2).foregroundStyle(.purple)
                } else {
                    Text("\(destinationNumber(index))").font(.caption2.weight(.heavy)).foregroundStyle(.black)
                        .frame(width: 20, height: 20).background(Color.accentColor, in: Circle())
                }
            }
            .frame(width: 22)
            Text(place.title)
                .font(place.isStep ? .subheadline : .subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if index < routeStops.count {
                Button { editedPause = EditedPause(id: index) } label: {
                    HStack(spacing: 4) {
                        Text(place.pause.label)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 28)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
                .foregroundStyle(.primary)
                .layoutPriority(1)
            }
            if tripPlaces.count > 1 {
                Button { removePlace(at: index) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.primary.opacity(0.6)).frame(width: 28, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retirer \(place.title)")
            }
        }
        .frame(minHeight: 36)
    }

    private var placesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if tripPlaces.count > 4 {
                ScrollView { placesList }.frame(height: 32 + 36 * 3.5)
            } else {
                placesList
            }
            HStack(spacing: 8) {
                Button {
                    premium("Plusieurs destinations", "itinerary_pro") { stopAddition = .destination }
                } label: { addLabel("Destination") }
                let destinations = tripPlaces.indices.filter { !tripPlaces[$0].isStep }
                if destinations.count > 1 {
                    // Plusieurs destinations : on demande avant laquelle s'arrêter.
                    Menu {
                        ForEach(destinations, id: \.self) { index in
                            Button("Avant \(tripPlaces[index].title)") {
                                premium("Les étapes", "itinerary_pro") { stopAddition = .step(before: index) }
                            }
                        }
                    } label: { addLabel("Étape en route") }
                } else {
                    Button {
                        premium("Les étapes", "itinerary_pro") { stopAddition = .step(before: routeStops.count) }
                    } label: { addLabel("Étape en route") }
                }
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(.primary)
            .disabled(isBusy || routeStops.count >= 10)
        }
    }

    private func addLabel(_ title: String) -> some View {
        Label(account.can("itinerary_pro") ? title : "\(title) 🔒", systemImage: "plus")
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Heure de départ : maintenant, ou à l'heure choisie (avec compte à rebours).
    @ViewBuilder
    private var departureSection: some View {
        if departureWaitTask != nil, let scheduledDeparture {
            VStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(
                        "Départ \(departureDayText(scheduledDeparture)) · dans \(departureCountdownText(until: scheduledDeparture, now: context.date))",
                        systemImage: "clock.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                }
                Text("Tu es déjà au point de départ. Garde l'app ouverte : le trajet démarre tout seul.")
                    .font(.caption2)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button(action: startScheduledRouteNow) {
                        Label("Partir maintenant", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressableButtonStyle())
                    Button(action: cancelScheduledDeparture) {
                        Label("Annuler", systemImage: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .foregroundStyle(.primary)
                }
            }
        } else if !isRouteRunning {
            Button {
                premium("Le départ programmé", "scheduled") { showDeparturePicker = true }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                    Text(scheduledDeparture.map { "Départ \(departureDayText($0))" } ?? "Départ : maintenant")
                    Spacer()
                    Text(scheduledDeparture == nil ? "Programmer" : "Modifier")
                        .foregroundStyle(Color.primary.opacity(0.6))
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(.primary)
            .disabled(isBusy)
        }
    }

    /// Lance le trajet tout de suite, ou place au départ et attend l'heure programmée.
    private func launchRoute() {
        guard let departure = scheduledDeparture, departure.timeIntervalSinceNow > 5 else {
            scheduledDeparture = nil
            simulateRoute()
            return
        }
        guard pairingExists, let firstCoordinate = routePlaybackSamples.first?.coordinate, !isBusy else { return }
        stopJoystickLoop()
        runLocationCommand(
            errorTitle: "Départ impossible",
            errorMessage: { code in
                "Impossible de se placer au point de départ (erreur \(code)). Vérifie que le VPN ChangeTaLoc est activé dans WireGuard."
            },
            operation: { locationUpdateCode(for: firstCoordinate) }
        ) {
            beginBackgroundTask()
            LocationSimulationSession.shared.clearRoute()
            startResendLoop(with: firstCoordinate)
            // Pas de retour automatique pendant l'attente : il annulerait le départ programmé.
            // Il est relancé à l'arrivée du trajet.
            autoReturnTask?.cancel()
            autoReturnTask = nil
            routePlaybackCoordinate = firstCoordinate
            departureWaitTask?.cancel()
            departureWaitTask = Task { @MainActor in
                let wait = departure.timeIntervalSinceNow
                if wait > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
                guard !Task.isCancelled else { return }
                departureWaitTask = nil
                scheduledDeparture = nil
                guard routePlan != nil, !routePlaybackSamples.isEmpty else {
                    alertTitle = "Départ annulé"
                    alertMessage = "Le trajet a changé pendant l'attente. Vérifie-le, puis relance le départ."
                    showAlert = true
                    return
                }
                simulateRoute()
            }
        }
    }

    private func startScheduledRouteNow() {
        departureWaitTask?.cancel()
        departureWaitTask = nil
        scheduledDeparture = nil
        simulateRoute()
    }

    private func cancelScheduledDeparture() {
        departureWaitTask?.cancel()
        departureWaitTask = nil
        scheduledDeparture = nil
    }

    /// Charge un circuit tout prêt : départ, étapes, arrivée et mode conseillé.
    private func loadCircuit(_ circuit: TourCircuit) {
        guard !isRouteRunning, circuit.stops.count >= 2 else { return }
        if circuit.mode == "boat" && !account.can("luxury_boats") {
            lockedKey = "luxury_boats"
            lockedFeature = "Les circuits en bateau de luxe"
            return
        }
        stopJoystickLoop()
        resetRouteSelection()
        coordinate = nil
        let selections = circuit.stops.map {
            RouteSearchSelection(title: $0.name, coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))
        }
        routeStartSelection = selections.first
        routeEndSelection = selections.last
        routeStops = Array(selections.dropFirst().dropLast())
        if TravelMode(rawValue: circuit.mode) != nil {
            travelModeRaw = circuit.mode
        }
        refreshRoute()
    }

    /// Trois états, un seul affiché à la fois : on prépare, on attend l'heure du départ, ou on roule.
    private var routeControls: some View {
        VStack(spacing: 10) {
            if isRouteRunning {
                runningPanel
            } else if departureWaitTask != nil {
                departureSection
                realPositionButton
            } else {
                tripHeader
                // Petit iPhone ou gros texte : le milieu défile, le bouton jaune reste visible.
                ViewThatFits(in: .vertical) {
                    tripOptions
                    ScrollView { tripOptions }
                }
                launchButton
                if hasActiveSimulation { realPositionButton }
            }
            // Mention légale obligatoire (ODbL), volontairement discrète.
            routeAttributionLink
        }
        .onChange(of: travelModeRaw) { _, _ in
            if !isRouteRunning { refreshRoute() }
        }
    }

    private var tripHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ton trajet").font(.headline)
                if let routeProblem {
                    Text(routeProblem)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if isLoadingRoute || isPrefetchingRouteSpeeds {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Calcul du trajet…")
                    }
                    .foregroundStyle(Color.primary.opacity(0.6))
                } else if let routeSummaryText {
                    Text(routeSummaryText).foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .font(.footnote)
            Spacer(minLength: 0)
            if routeProblem != nil {
                Button("Réessayer", action: refreshRoute).font(.footnote.weight(.semibold))
            }
            Button(action: resetRouteSelection) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(Color.primary.opacity(0.6))
            .disabled(isBusy)
            .accessibilityLabel("Fermer le trajet")
        }
    }

    private var tripOptions: some View {
        VStack(spacing: 10) {
            placesSection
            modePicker
            if routeStops.isEmpty { journeyOptions }
            if !isLoadingRoute && !journeyLegs.isEmpty { journeySummary }
            customSpeedControls
            departureSection
        }
    }

    private var modePicker: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TravelMode.allCases) { mode in
                    let selected = mode.rawValue == travelModeRaw
                    Button {
                        premium(mode.title, featureKey(for: mode)) { travelModeRaw = mode.rawValue }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: mode.systemImage)
                                .font(.body.weight(.semibold))
                                .frame(height: 20)
                            Text(mode.title)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(
                            selected ? Color.accentColor : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(mode.title)
                    // 4 modes et demi visibles : le bout du 5e montre qu'on peut faire défiler.
                    .containerRelativeFrame(.horizontal, count: 9, span: 2, spacing: 8)
                    .id(mode.rawValue)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .disabled(isBusy)
        // Le moyen choisi reste toujours visible (l'avion est au bout de la liste).
        .onAppear { proxy.scrollTo(travelModeRaw, anchor: .center) }
        .onChange(of: travelModeRaw) { _, mode in withAnimation { proxy.scrollTo(mode, anchor: .center) } }
        }
    }

    @ViewBuilder
    private var customSpeedControls: some View {
        if travelMode == .custom {
            HStack(spacing: 10) {
                Slider(value: customSpeedSliderBinding, in: 1...RouteSimulationDefaults.customSpeedSliderMaxKmh, step: 1) { editing in
                    if !editing {
                        refreshRoute()
                    }
                }
                // Touche la vitesse pour taper la valeur exacte (jusqu'à 2 000 km/h).
                Button {
                    customSpeedInput = String(Int(customSpeedKmh))
                    showCustomSpeedPrompt = true
                } label: {
                    HStack(spacing: 4) {
                        Text("\(Int(customSpeedKmh)) km/h")
                            .font(.footnote.monospaced().weight(.semibold))
                            .contentTransition(.numericText())
                        Image(systemName: "pencil")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
                .foregroundStyle(.primary)
                .accessibilityLabel("Saisir la vitesse")
            }
            .disabled(isBusy || isRouteRunning || departureWaitTask != nil)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var launchButton: some View {
        Button(action: launchRoute) {
            HStack(spacing: 8) {
                if isBusy || isLoadingRoute || isPrefetchingRouteSpeeds {
                    ProgressView().tint(.black)
                } else {
                    Image(systemName: isRouteRunning ? "location.north.line.fill" : (scheduledDeparture != nil ? "clock.fill" : "play.fill"))
                }
                Text(isRouteRunning ? "Trajet en cours" : (scheduledDeparture != nil ? "Programmer le départ" : "Lancer le trajet"))
            }
            .font(.headline)
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(
            !pairingExists ||
            isBusy ||
            isRouteRunning ||
            isLoadingRoute ||
            isPrefetchingRouteSpeeds ||
            routePlan == nil ||
            routePlaybackSamples.isEmpty
        )
        .opacity(routeProblem == nil ? 1 : 0.4)
    }

    private var realPositionButton: some View {
        Button(action: clear) {
            Label("Vraie position", systemImage: "arrow.uturn.backward")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.red)
        .disabled(!pairingExists || isBusy)
        .accessibilityLabel("Retour à ma vraie position")
    }

    /// Trajet lancé : où tu vas, quand tu arrives, et comment l'arrêter. Rien d'autre.
    private var runningPanel: some View {
        let places = tripPlaces
        let leg = min(routeProgress?.leg ?? 0, max(places.count - 1, 0))
        let waiting = routeProgress?.waitingUntil
        let target = places.indices.contains(leg) ? places[leg].title : "ta destination"
        return VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: waiting == nil ? travelMode.systemImage : "pause.fill").foregroundStyle(Color.accentColor)
                    Text(waiting == nil ? "En route vers \(target)" : "En pause : \(target)").lineLimit(1)
                }
                .font(.headline)
                .foregroundStyle(Color.primary)
                if let waiting {
                    Text("Tu repars vers \(tripTimeText(waiting))")
                } else if let arrival = arrivalAtCurrentPlace {
                    Text("Arrivée vers \(tripTimeText(arrival))")
                }
                if places.indices.contains(leg + 1) {
                    Text("Ensuite : \(places[leg + 1].title)").lineLimit(1)
                }
                if waiting == nil, routeLegs.indices.contains(leg), routeLegs[leg] > 0 {
                    ProgressView(value: min(1, (routeProgress?.elapsed ?? 0) / routeLegs[leg])).padding(.top, 4)
                }
                Text("Garde l'app ouverte en arrière-plan, et WireGuard allumé.").font(.caption).padding(.top, 2)
            }
            .font(.subheadline)
            .foregroundStyle(Color.primary.opacity(0.6))
            .frame(maxWidth: .infinity, alignment: .leading)
            if waiting != nil {
                Button { skipPause = true } label: {
                    Label("Repartir maintenant", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
            }
            HStack(spacing: 10) {
                Button(action: stopHere) {
                    Label("M'arrêter ici", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .foregroundStyle(.primary)
                .disabled(isBusy)
                realPositionButton
            }
        }
    }

    private var arrivalAtCurrentPlace: Date? {
        guard let progress = routeProgress, routeLegs.indices.contains(progress.leg) else { return nil }
        return Date().addingTimeInterval(max(0, routeLegs[progress.leg] - progress.elapsed))
    }

    /// Arrête le trajet et garde la position là où on est.
    private func stopHere() {
        guard let here = displayedRouteCoordinate else { return }
        finishRoute(at: here, name: nil)
    }

    /// Fin du trajet (arrivé ou arrêté) : on revient à l'écran simple, posé sur la position actuelle.
    private func finishRoute(at here: CLLocationCoordinate2D, name: String?) {
        cancelRoutePlayback(resetMarker: true)
        LocationSimulationSession.shared.clearRoute()
        resetRouteSelection()
        coordinate = here
        selectedPlaceName = name
        startResendLoop(with: here)
    }

    private func simulate() {
        dismissKeyboard()
        guard pairingExists, let coord = coordinate, !isBusy else { return }
        let startedAt = Date()
        withAnimation(.easeInOut(duration: 0.2)) { teleportPhase = .running }
        runLocationCommand(
            errorTitle: "Changement impossible",
            errorMessage: { code in LocationFailureMessage.text(code: code) },
            operation: { locationUpdateCode(for: coord) }
        ) {
            routePlaybackCoordinate = nil
            beginBackgroundTask()
            LocationSimulationSession.shared.clearRoute()
            startResendLoop(with: coord)
            showTeleportSuccess(at: coord, startedAt: startedAt)
        }
    }

    /// « Téléportation en cours… » reste visible au moins un instant, puis « Position changée ! »
    /// et la carte revient en douceur sur le point, un peu plus près.
    private func showTeleportSuccess(at coord: CLLocationCoordinate2D, startedAt: Date) {
        let wait = max(0, 0.9 - Date().timeIntervalSince(startedAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            withAnimation(.easeInOut(duration: 0.25)) { teleportPhase = .done }
            withAnimation(.smooth(duration: 1.4)) {
                position = .camera(MapCamera(centerCoordinate: coord, distance: 650, heading: 0, pitch: 40))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                if teleportPhase == .done {
                    withAnimation(.easeInOut(duration: 0.3)) { teleportPhase = .idle }
                }
            }
        }
    }

    private func simulateRoute() {
        guard pairingExists,
              let routePlan,
              let firstCoordinate = routePlaybackSamples.first?.coordinate,
              !isBusy else {
            return
        }
        stopResendLoop()
        cancelRoutePlayback(resetMarker: false)
        runLocationCommand(
            errorTitle: "Trajet impossible",
            errorMessage: { code in
                "Impossible de lancer le trajet (erreur \(code)). Vérifie que le VPN ChangeTaLoc est activé dans WireGuard, puis utilise « Réparer la connexion » dans Réglages."
            },
            operation: { locationUpdateCode(for: firstCoordinate) }
        ) {
            beginBackgroundTask()
            let routeID = LocationSimulationSession.shared.startRoute(
                at: firstCoordinate,
                coordinates: routePlan.displayCoordinates
            )
            simulatedCoordinate = nil
            routePlaybackCoordinate = firstCoordinate
            startRoutePlayback(routeID: routeID)
        }
    }

    private func runLocationCommand(
        errorTitle: String,
        errorMessage: @escaping (Int32) -> String,
        operation: @escaping () -> Int32,
        onSuccess: @escaping () -> Void
    ) {
        isBusy = true
        LocationSimulationCommandQueue.shared.async {
            let code = operation()
            DispatchQueue.main.async {
                isBusy = false
                if code == 0 {
                    connectionErrorMessage = nil
                    onSuccess()
                } else {
                    teleportPhase = .idle
                    alertTitle = errorTitle
                    alertMessage = errorMessage(code)
                    connectionErrorMessage = "Code \(code): \(alertMessage)"
                    locationConnectionNotice = nil
                    showAlert = true
                }
            }
        }
    }

    private func clear() {
        dismissKeyboard()
        guard pairingExists, !isBusy else { return }
        stopPlanning()
        if duo.role == .follower { duo.stop() }
        cancelScheduledDeparture()
        stopJoystickLoop()
        autoReturnTask?.cancel()
        autoReturnTask = nil
        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        cancelRoutePlayback(resetMarker: true)
        stopResendLoop()
        LocationSimulationSession.shared.clearRoute()
        // Adresse et fichier de liaison lus ici (fil principal) : si la connexion a été perdue, « Vraie position » la refait.
        let targetIP = deviceIP
        let pairingPath = pairingFilePath
        runLocationCommand(
            errorTitle: "Retour impossible",
            errorMessage: { code in
                code == 4
                    ? LocationFailureMessage.text(code: code)
                    : "Impossible de revenir à la vraie position (erreur \(code)). Vérifie que « ChangeTaLoc » est allumé dans WireGuard et que tu es en Wi-Fi, puis touche de nouveau « Vraie position ». Si ça ne marche toujours pas, redémarre l'iPhone : ta vraie position revient."
            },
            operation: { clear_simulated_location(targetIP, pairingPath) }
        ) {
            endBackgroundTask()
            LocationSimulationSession.shared.stop()
            locationConnectionNotice = nil
        }
    }

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func startResendLoop(with coordinate: CLLocationCoordinate2D) {
        simulatedCoordinate = coordinate
        LocationSimulationSession.shared.startResending(at: coordinate) {
            // Micro-mouvements : la position bouge de quelques mètres, comme un vrai téléphone posé.
            let target = UserDefaults.standard.bool(forKey: "microMovements") && AccountStore.shared.can("natural")
                ? jitteredCoordinate(around: coordinate)
                : coordinate
            LocationSimulationCommandQueue.shared.async {
                _ = locationUpdateCode(for: target)
            }
        }
        scheduleAutoReturn()
    }

    private func jitteredCoordinate(around coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let meters = 3.0
        let latitudeOffset = Double.random(in: -meters...meters) / 111_111
        let longitudeScale = max(cos(coordinate.latitude * .pi / 180), 0.01)
        let longitudeOffset = Double.random(in: -meters...meters) / (111_111 * longitudeScale)
        return CLLocationCoordinate2D(
            latitude: coordinate.latitude + latitudeOffset,
            longitude: coordinate.longitude + longitudeOffset
        )
    }

    // Retour automatique : la vraie position revient seule après la durée choisie dans Réglages.
    private func scheduleAutoReturn() {
        autoReturnTask?.cancel()
        autoReturnTask = nil
        let minutes = AccountStore.shared.can("auto_return") ? UserDefaults.standard.integer(forKey: "autoReturnMinutes") : 0
        guard minutes > 0, AccountStore.shared.status != "trialing" else { return }
        autoReturnTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            autoReturnTask = nil
            clear()
        }
    }

    private func stopResendLoop() {
        LocationSimulationSession.shared.pauseResending()
        simulatedCoordinate = nil
    }

    private func cancelRoutePlayback(resetMarker: Bool) {
        routePlaybackTask?.cancel()
        routePlaybackTask = nil
        if resetMarker {
            routePlaybackCoordinate = nil
        }
    }

    private func applySelection(_ coordinate: CLLocationCoordinate2D) {
        guard !isRouteRunning else { return }
        if hasRouteContext {
            resetRouteSelection()
        }
        self.coordinate = coordinate
        selectedPlaceName = nil
    }

    private func resetRouteSelection() {
        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        routeRequestID = UUID()
        setRoutePlan(nil)
        cancelScheduledDeparture()
        routeStops = []
        routeLegs = []
        routeProgress = nil
        routeProblem = nil
        useTransportHubs = false
        routeStartSelection = nil
        routeEndSelection = nil
        routePlaybackSamples = []
        routePlaybackCoordinate = nil
        isLoadingRoute = false
        isPrefetchingRouteSpeeds = false
    }

    private func refreshRoute() {
        routeLoadTask?.cancel()
        routeSpeedPrefetchTask?.cancel()
        setRoutePlan(nil)
        routePlaybackSamples = []
        routeLegs = []
        routeProblem = nil

        guard let routeStart = routeStartSelection?.coordinate,
              let routeEnd = routeEndSelection?.coordinate else {
            isLoadingRoute = false
            isPrefetchingRouteSpeeds = false
            return
        }

        let requestID = UUID()
        routeRequestID = requestID
        let mode = travelMode
        let fixedSpeed = mode.fixedSpeed(customKmh: customSpeedKmh)

        if !routeStops.isEmpty {
            isLoadingRoute = true
            isPrefetchingRouteSpeeds = false
            let points = [routeStart] + routeStops.map(\.coordinate) + [routeEnd]
            let customKmh = customSpeedKmh
            routeLoadTask = Task {
                do {
                    let result = try await buildStopsPlan(points: points, mode: mode, customKmh: customKmh)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        setRoutePlan(result.plan)
                        routePlaybackSamples = result.samples
                        routeLegs = result.legs
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                        if let routePolyline {
                            position = .rect(routePolyline.boundingMapRect)
                        }
                    }
                } catch is CancellationError {
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                    }
                } catch {
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                        routeProblem = routeProblemText(error, mode: mode, several: true)
                    }
                }
            }
            return
        }

        if useTransportHubs, let hubKind = mode.hubKind {
            isLoadingRoute = true
            isPrefetchingRouteSpeeds = false
            routeLoadTask = Task {
                do {
                    let plans = try await buildJourneyPlans(
                        from: routeStart,
                        to: routeEnd,
                        mainMode: mode,
                        kind: hubKind
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        journeyPlans = plans
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                        // Garde le choix du client si ce trajet existe, sinon prend le premier disponible.
                        if plans[accessMode] == nil, let fallback = AccessMode.allCases.reversed().first(where: { plans[$0] != nil }) {
                            accessModeRaw = fallback.rawValue
                        }
                        applyJourneyPlan(for: accessMode, fitMap: true)
                    }
                } catch is CancellationError {
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                    }
                } catch {
                    await MainActor.run {
                        guard routeRequestID == requestID else { return }
                        isLoadingRoute = false
                        isPrefetchingRouteSpeeds = false
                        routeProblem = "Trajet pas calculé. Éteins « Passer par \(hubKind.article) », ou vérifie ta connexion."
                    }
                }
            }
            return
        }

        if !mode.followsRoads {
            // Bateau et avion : ligne droite entre le départ et l'arrivée.
            let speed = fixedSpeed ?? 13.4
            let distance = CLLocation(latitude: routeStart.latitude, longitude: routeStart.longitude)
                .distance(from: CLLocation(latitude: routeEnd.latitude, longitude: routeEnd.longitude))
            let spacing = max(RouteSimulationDefaults.pathSamplingDistance, distance / 2000)
            let displayCoordinates: [CLLocationCoordinate2D]
            if mode == .plane {
                displayCoordinates = greatCircleCoordinates(
                    from: routeStart,
                    to: routeEnd,
                    pointCount: Int(ceil(distance / spacing))
                )
            } else {
                displayCoordinates = sampledRouteCoordinates(from: [routeStart, routeEnd], targetDistance: spacing)
            }
            setRoutePlan(
                RouteSimulationPlan(
                    displayCoordinates: displayCoordinates,
                    distance: distance,
                    expectedTravelTime: distance / speed
                )
            )
            routePlaybackSamples = buildPlaybackSamples(
                from: displayCoordinates,
                speedWays: [],
                fallbackSpeedMetersPerSecond: speed
            )
            routeLegs = [distance / speed]
            isLoadingRoute = false
            isPrefetchingRouteSpeeds = false
            if let routePolyline {
                position = .rect(routePolyline.boundingMapRect)
            }
            return
        }

        isLoadingRoute = true
        isPrefetchingRouteSpeeds = false

        func directionsRequest(_ transportType: MKDirectionsTransportType) -> MKDirections.Request {
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: routeStart))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: routeEnd))
            request.requestsAlternateRoutes = false
            request.transportType = transportType
            return request
        }

        routeLoadTask = Task {
            do {
                let response: MKDirections.Response
                do {
                    response = try await MKDirections(request: directionsRequest(mode.transportType)).calculate()
                } catch {
                    // Plans ne propose pas d'itinéraire piéton sur les très longues distances :
                    // on suit alors les routes, toujours à la vitesse du mode choisi.
                    guard mode.transportType == .walking, !Task.isCancelled else { throw error }
                    response = try await MKDirections(request: directionsRequest(.automobile)).calculate()
                }
                guard !Task.isCancelled else { return }
                guard let route = response.routes.first else {
                    throw NSError(
                        domain: "RouteSimulation",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Aucun itinéraire trouvé entre ces deux points."]
                    )
                }

                let displayCoordinates = sampledRouteCoordinates(
                    from: route.polyline.coordinateArray,
                    targetDistance: max(
                        RouteSimulationDefaults.pathSamplingDistance,
                        route.distance / RouteSimulationDefaults.maximumDisplayPointCount
                    )
                )
                let routePlan = RouteSimulationPlan(
                    displayCoordinates: displayCoordinates,
                    distance: route.distance,
                    expectedTravelTime: fixedSpeed.map { route.distance / $0 } ?? route.expectedTravelTime
                )

                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    self.setRoutePlan(routePlan)
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = true
                    if let routePolyline {
                        position = .rect(routePolyline.boundingMapRect)
                    }
                }

                let fallbackSpeed = route.expectedTravelTime > 0
                    ? route.distance / route.expectedTravelTime
                    : 13.4

                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    routeSpeedPrefetchTask?.cancel()
                    routeSpeedPrefetchTask = Task.detached(priority: .utility) {
                        let playbackSamples: [RoutePlaybackSample]
                        if let fixedSpeed {
                            playbackSamples = await fixedSpeedPlaybackSamples(
                                displayCoordinates: displayCoordinates,
                                speedMetersPerSecond: fixedSpeed
                            )
                        } else {
                            playbackSamples = await prefetchRoutePlaybackSamples(
                                displayCoordinates: displayCoordinates,
                                fallbackSpeedMetersPerSecond: fallbackSpeed
                            )
                        }
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            guard routeRequestID == requestID else { return }
                            routePlaybackSamples = playbackSamples
                            routeLegs = [playbackSamples.reduce(0) { $0 + $1.delayFromPrevious }]
                            isPrefetchingRouteSpeeds = false
                        }
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = false
                }
            } catch {
                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = false
                    routeProblem = routeProblemText(error, mode: mode, several: false)
                }
            }
        }
    }

    private func startRoutePlayback(routeID: UUID) {
        routeProgress = RouteProgress()
        skipPause = false
        routePlaybackTask = Task {
            var lastSuccessfulCoordinate = routePlaybackSamples.first?.coordinate
            var progress = RouteProgress()

            /// Envoie une position. `false` : le trajet est arrêté (par toi, ou par une erreur déjà affichée).
            func send(_ coordinate: CLLocationCoordinate2D) async -> Bool {
                let code = await sendLocationUpdate(for: coordinate)
                guard !Task.isCancelled, LocationSimulationSession.shared.isCurrentRoute(routeID) else { return false }
                guard code == 0 else {
                    let last = lastSuccessfulCoordinate
                    await MainActor.run {
                        routePlaybackTask = nil
                        routePlaybackCoordinate = last
                        LocationSimulationSession.shared.clearRoute()
                        if let last {
                            startResendLoop(with: last)
                        }
                        alertTitle = "Trajet interrompu"
                        alertMessage = "Le trajet s'est arrêté (erreur \(code))."
                        connectionErrorMessage = "Code \(code) : le trajet s'est arrêté."
                        locationConnectionNotice = nil
                        showAlert = true
                    }
                    return false
                }
                return true
            }

            for sample in routePlaybackSamples.dropFirst() {
                try? await Task.sleep(for: .seconds(sample.delayFromPrevious))
                guard !Task.isCancelled,
                      LocationSimulationSession.shared.isCurrentRoute(routeID) else {
                    return
                }
                guard await send(sample.coordinate) else { return }

                lastSuccessfulCoordinate = sample.coordinate
                progress.elapsed += sample.delayFromPrevious
                let current = progress
                await MainActor.run {
                    routePlaybackCoordinate = sample.coordinate
                    routeProgress = current
                    LocationSimulationSession.shared.updateCoordinate(sample.coordinate)
                }

                guard let stop = sample.stopIndex else { continue }
                // Arrivé à un lieu du trajet : on y reste le temps choisi, en continuant d'envoyer la position.
                let leave = await MainActor.run { () -> Date in
                    skipPause = false
                    return (routeStops.indices.contains(stop) ? routeStops[stop].pause : .none).leaveDate(arrival: Date())
                }
                if leave.timeIntervalSinceNow > 0 {
                    progress.waitingUntil = leave
                    let waiting = progress
                    await MainActor.run { routeProgress = waiting }
                    var second = 0
                    while leave.timeIntervalSinceNow > 0 {
                        try? await Task.sleep(for: .seconds(min(1, max(0.05, leave.timeIntervalSinceNow))))
                        guard !Task.isCancelled, LocationSimulationSession.shared.isCurrentRoute(routeID) else { return }
                        if await MainActor.run(body: { skipPause }) { break }
                        second += 1
                        if second % 4 == 0 {
                            guard await send(sample.coordinate) else { return }
                        }
                    }
                }
                progress = RouteProgress(leg: progress.leg + 1)
                let next = progress
                await MainActor.run {
                    skipPause = false
                    routeProgress = next
                }
            }

            let end = lastSuccessfulCoordinate
            await MainActor.run {
                guard LocationSimulationSession.shared.isCurrentRoute(routeID) else { return }
                // Arrivé : le trajet se ferme tout seul et la position reste sur la destination.
                if let end {
                    finishRoute(at: end, name: routeEndSelection?.title)
                } else {
                    routePlaybackTask = nil
                    LocationSimulationSession.shared.clearRoute()
                }
            }
        }
    }

    private func sendLocationUpdate(for coordinate: CLLocationCoordinate2D) async -> Int32 {
        await withCheckedContinuation { continuation in
            LocationSimulationCommandQueue.shared.async {
                continuation.resume(returning: locationUpdateCode(for: coordinate))
            }
        }
    }

    private func locationUpdateCode(for coordinate: CLLocationCoordinate2D) -> Int32 {
        let code = simulate_location(deviceIP, coordinate.latitude, coordinate.longitude, pairingFilePath)
        if code == 0 { DuoStore.shared.leaderMoved(coordinate) }
        return code
    }
}

private struct RouteSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let initialStart: RouteSearchSelection?
    let initialEnd: RouteSearchSelection?
    let onApply: (RouteSearchSelection, RouteSearchSelection) -> Void
    var onOpenCircuits: (() -> Void)? = nil
    var onImportFile: (() -> Void)? = nil
    var onOpenPlanning: (() -> Void)? = nil
    var onOpenDuo: (() -> Void)? = nil
    /// Maison et adresses enregistrées : raccourcis pour remplir Départ / Arrivée en un geste.
    @State private var savedPlaces: [SavedPlace] = []

    @StateObject private var startCompleter = LocationSearchCompleter()
    @StateObject private var endCompleter = LocationSearchCompleter()
    @State private var startQuery: String
    @State private var endQuery: String
    @State private var startSelection: RouteSearchSelection?
    @State private var endSelection: RouteSearchSelection?
    @State private var isResolvingSelection = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: RouteSearchField?
    /// Dernier champ modifié : sert si le clavier est fermé au moment où l'on touche une suggestion.
    @State private var lastEditedField: RouteSearchField = .start

    init(
        initialStart: RouteSearchSelection?,
        initialEnd: RouteSearchSelection?,
        onOpenCircuits: (() -> Void)? = nil,
        onImportFile: (() -> Void)? = nil,
        onOpenPlanning: (() -> Void)? = nil,
        onOpenDuo: (() -> Void)? = nil,
        onApply: @escaping (RouteSearchSelection, RouteSearchSelection) -> Void
    ) {
        self.initialStart = initialStart
        self.initialEnd = initialEnd
        self.onOpenCircuits = onOpenCircuits
        self.onImportFile = onImportFile
        self.onOpenPlanning = onOpenPlanning
        self.onOpenDuo = onOpenDuo
        self.onApply = onApply
        _startQuery = State(initialValue: initialStart?.title ?? "")
        _endQuery = State(initialValue: initialEnd?.title ?? "")
        _startSelection = State(initialValue: initialStart)
        _endSelection = State(initialValue: initialEnd)
    }

    private var activeResults: [MKLocalSearchCompletion] {
        // Clavier fermé : on garde les suggestions du dernier champ modifié tant qu'il n'a pas de lieu choisi.
        switch focusedField ?? lastEditedField {
        case .start:
            return startSelection == nil ? startCompleter.results : []
        case .end:
            return endSelection == nil ? endCompleter.results : []
        }
    }

    /// « Utiliser » fonctionne dès que les deux champs sont remplis :
    /// un lieu tapé sans toucher de suggestion est recherché automatiquement.
    private var canApply: Bool {
        let hasStart = startSelection != nil || !startQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasEnd = endSelection != nil || !endQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasStart && hasEnd && !isResolvingSelection
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                routeField(
                    title: "Départ",
                    icon: "circle.fill",
                    tint: .green,
                    text: $startQuery,
                    selection: startSelection,
                    field: .start
                )

                routeField(
                    title: "Arrivée",
                    icon: "flag.checkered.circle.fill",
                    tint: .red,
                    text: $endQuery,
                    selection: endSelection,
                    field: .end
                )

                if !savedPlaces.isEmpty && activeResults.isEmpty && !isResolvingSelection {
                    savedPlacesRow
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if isResolvingSelection {
                    ProgressView("Recherche du lieu…")
                        .font(.footnote)
                } else if !activeResults.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(activeResults.enumerated()), id: \.element) { index, result in
                                Button {
                                    resolve(result)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.title)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if !result.subtitle.isEmpty {
                                            Text(result.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 12)
                                }
                                .buttonStyle(.plain)

                                if index < activeResults.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    .scrollDismissesKeyboard(.immediately)
                } else {
                    ScrollView {
                        possibilitiesCard
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollIndicators(.hidden)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Nouveau trajet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Utiliser") {
                        applyRoute()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canApply)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            savedPlaces = SavedPlace.load()
            if startSelection == nil {
                focusedField = .start
            } else if endSelection == nil {
                focusedField = .end
            }
        }
    }

    /// Maison, chez un pote, le lycée… : un geste remplit le champ en cours (Départ, sinon Arrivée).
    private var savedPlacesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(savedPlaces) { place in
                    Button {
                        pick(place)
                    } label: {
                        Label(place.name, systemImage: place.icon)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func pick(_ place: SavedPlace) {
        let field = focusedField ?? (startSelection == nil ? .start : (endSelection == nil ? .end : lastEditedField))
        let selection = RouteSearchSelection(title: place.name, coordinate: place.coordinate)
        errorMessage = nil
        switch field {
        case .start:
            startSelection = selection
            startQuery = place.name
            focusedField = endSelection == nil ? .end : nil
        case .end:
            endSelection = selection
            endQuery = place.name
            focusedField = nil
        }
    }

    /// Une grosse tuile : planning de la journée, duo avec un pote.
    private func featureTile(icon: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.black)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// Ce qu'on peut faire avec un trajet : affiché tant qu'aucune suggestion n'est à l'écran.
    private var possibilitiesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let onOpenPlanning {
                featureTile(icon: "calendar.badge.clock", title: "Planning de la journée", detail: "Lycée le matin, chez un pote à 17 h… ta loc suit ta journée toute seule.", action: onOpenPlanning)
            }
            if let onOpenDuo {
                featureTile(icon: "person.2.fill", title: "Duo : bouge avec un pote", detail: "Ton pote tape ton code : partout où tu vas, il te suit en direct, à quelques mètres.", action: onOpenDuo)
            }
            Text("Une fois ton trajet créé, tu peux :")
                .font(.subheadline.weight(.semibold))

            possibilityRow(
                icon: "car.fill",
                tint: .yellow,
                title: "Choisir comment tu te déplaces",
                detail: "À pied, vélo, moto, voiture, train, bateau, avion ou à la vitesse que tu veux."
            )
            possibilityRow(
                icon: "flag.fill",
                tint: .orange,
                title: "Ajouter des destinations et des étapes",
                detail: "Passe chez un pote ou au McDo, reste le temps que tu veux, puis repars."
            )
            possibilityRow(
                icon: "clock.fill",
                tint: .blue,
                title: "Programmer le départ",
                detail: "Demain à 12 h, cette nuit… Le trajet démarre tout seul, même si tu dors."
            )
            possibilityRow(
                icon: "figure.walk.motion",
                tint: .green,
                title: "Bouger de façon naturelle",
                detail: "Ta loc avance à la vitesse réelle des routes, comme un vrai déplacement."
            )

            if let onOpenCircuits {
                Button {
                    dismiss()
                    onOpenCircuits()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "map.fill")
                            .font(.title3)
                            .foregroundStyle(.black)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pas d'idée ? Prends un circuit tout prêt")
                                .font(.subheadline.weight(.semibold))
                            Text("Paris, Lyon, Marseille, Rome, Tokyo…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if let onImportFile {
                Button {
                    dismiss()
                    onImportFile()
                } label: {
                    Label("Importer un fichier GPX ou KML (avancé)", systemImage: "doc.badge.plus")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Text("Seulement si tu as déjà un fichier de trajet (exporté de Strava, Google Earth…).")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func possibilityRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func routeField(
        title: String,
        icon: String,
        tint: Color,
        text: Binding<String>,
        selection: RouteSearchSelection?,
        field: RouteSearchField
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(tint)

                TextField(title, text: text)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: field)
                    .submitLabel(field == .start ? .next : .done)
                    .onChange(of: text.wrappedValue) { _, newValue in
                        errorMessage = nil
                        update(query: newValue, for: field)
                    }
                    .onSubmit {
                        if field == .start {
                            focusedField = .end
                        } else {
                            // « Terminé » sur l'arrivée valide directement le trajet.
                            focusedField = nil
                            if canApply { applyRoute() }
                        }
                    }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)

            if let selection {
                Text(String(format: "%.5f, %.5f", selection.coordinate.latitude, selection.coordinate.longitude))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func update(query: String, for field: RouteSearchField) {
        if focusedField == field { lastEditedField = field }
        switch field {
        case .start:
            if query != startSelection?.title {
                startSelection = nil
            }
            startCompleter.update(query: query)
        case .end:
            if query != endSelection?.title {
                endSelection = nil
            }
            endCompleter.update(query: query)
        }
    }

    /// Valide le trajet. Les champs tapés à la main sont d'abord transformés en lieux.
    private func applyRoute() {
        guard !isResolvingSelection else { return }
        if let startSelection, let endSelection {
            onApply(startSelection, endSelection)
            dismiss()
            return
        }

        isResolvingSelection = true
        errorMessage = nil
        let typedStart = startQuery
        let typedEnd = endQuery
        let knownStart = startSelection
        let knownEnd = endSelection
        let startSuggestion = startCompleter.results.first
        let endSuggestion = endCompleter.results.first

        Task { @MainActor in
            let start: RouteSearchSelection?
            if let knownStart {
                start = knownStart
            } else {
                start = await Self.lookUp(typedStart, suggestion: startSuggestion)
            }
            let end: RouteSearchSelection?
            if let knownEnd {
                end = knownEnd
            } else {
                end = await Self.lookUp(typedEnd, suggestion: endSuggestion)
            }
            isResolvingSelection = false

            guard let start else {
                errorMessage = "Départ introuvable. Vérifie l'orthographe ou choisis une suggestion."
                focusedField = .start
                return
            }
            guard let end else {
                errorMessage = "Arrivée introuvable. Vérifie l'orthographe ou choisis une suggestion."
                focusedField = .end
                return
            }
            startSelection = start
            endSelection = end
            onApply(start, end)
            dismiss()
        }
    }

    /// Cherche un lieu à partir du texte tapé ; la première suggestion affichée passe en priorité.
    private static func lookUp(_ text: String, suggestion: MKLocalSearchCompletion?) async -> RouteSearchSelection? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        if let suggestion,
           let item = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: suggestion)).start().mapItems.first {
            return RouteSearchSelection(title: query, coordinate: item.placemark.coordinate)
        }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        return RouteSearchSelection(title: query, coordinate: item.placemark.coordinate)
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        let field = focusedField ?? lastEditedField
        let request = MKLocalSearch.Request(completion: completion)
        isResolvingSelection = true
        errorMessage = nil

        MKLocalSearch(request: request).start { response, error in
            DispatchQueue.main.async {
                isResolvingSelection = false

                guard let item = response?.mapItems.first else {
                    errorMessage = error?.localizedDescription ?? "Lieu introuvable."
                    return
                }

                let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = name.isEmpty ? completion.title : name
                let selection = RouteSearchSelection(title: title, coordinate: item.placemark.coordinate)

                switch field {
                case .start:
                    startSelection = selection
                    startQuery = title
                    startCompleter.results = []
                    focusedField = .end
                case .end:
                    endSelection = selection
                    endQuery = title
                    endCompleter.results = []
                    focusedField = nil
                }
            }
        }
    }
}

// MARK: - Bookmarks Sheet

private struct Destination: Identifiable {
    enum Category: String, CaseIterable, Identifiable {
        case all = "Tout"
        case city = "Villes"
        case beach = "Plages"
        case luxury = "Luxe"
        case landmark = "Lieux"

        var id: String { rawValue }
    }

    let flag: String
    let name: String
    let country: String
    let category: Category
    let latitude: Double
    let longitude: Double

    var id: String { name }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    static let all: [Destination] = [
        Destination(flag: "🇦🇪", name: "Dubaï, Burj Khalifa", country: "Émirats arabes unis", category: .landmark, latitude: 25.1972, longitude: 55.2744),
        Destination(flag: "🇦🇪", name: "Dubaï, Palm Jumeirah", country: "Émirats arabes unis", category: .luxury, latitude: 25.1304, longitude: 55.1171),
        Destination(flag: "🇫🇷", name: "Paris, tour Eiffel", country: "France", category: .landmark, latitude: 48.8584, longitude: 2.2945),
        Destination(flag: "🇫🇷", name: "Paris, Champs-Élysées", country: "France", category: .city, latitude: 48.8698, longitude: 2.3078),
        Destination(flag: "🇲🇨", name: "Monaco, casino de Monte-Carlo", country: "Monaco", category: .luxury, latitude: 43.7392, longitude: 7.4278),
        Destination(flag: "🇫🇷", name: "Saint-Tropez, le port", country: "France", category: .luxury, latitude: 43.2727, longitude: 6.6386),
        Destination(flag: "🇫🇷", name: "Cannes, la Croisette", country: "France", category: .beach, latitude: 43.5494, longitude: 7.0281),
        Destination(flag: "🇫🇷", name: "Courchevel 1850", country: "France", category: .luxury, latitude: 45.4153, longitude: 6.6347),
        Destination(flag: "🇫🇷", name: "Marseille, Vieux-Port", country: "France", category: .city, latitude: 43.2951, longitude: 5.3744),
        Destination(flag: "🇫🇷", name: "Nice, promenade des Anglais", country: "France", category: .beach, latitude: 43.6950, longitude: 7.2650),
        Destination(flag: "🇺🇸", name: "New York, Times Square", country: "États-Unis", category: .city, latitude: 40.7580, longitude: -73.9855),
        Destination(flag: "🇺🇸", name: "Los Angeles, Beverly Hills", country: "États-Unis", category: .luxury, latitude: 34.0696, longitude: -118.4053),
        Destination(flag: "🇺🇸", name: "Miami Beach", country: "États-Unis", category: .beach, latitude: 25.7907, longitude: -80.1300),
        Destination(flag: "🇺🇸", name: "Las Vegas, le Strip", country: "États-Unis", category: .city, latitude: 36.1147, longitude: -115.1728),
        Destination(flag: "🇬🇧", name: "Londres, Big Ben", country: "Royaume-Uni", category: .landmark, latitude: 51.5007, longitude: -0.1246),
        Destination(flag: "🇪🇸", name: "Barcelone, Sagrada Família", country: "Espagne", category: .landmark, latitude: 41.4036, longitude: 2.1744),
        Destination(flag: "🇪🇸", name: "Ibiza, Playa d'en Bossa", country: "Espagne", category: .beach, latitude: 38.8850, longitude: 1.4070),
        Destination(flag: "🇪🇸", name: "Marbella, Puerto Banús", country: "Espagne", category: .luxury, latitude: 36.4870, longitude: -4.9520),
        Destination(flag: "🇮🇹", name: "Rome, le Colisée", country: "Italie", category: .landmark, latitude: 41.8902, longitude: 12.4922),
        Destination(flag: "🇮🇹", name: "Capri, Marina Grande", country: "Italie", category: .luxury, latitude: 40.5570, longitude: 14.2380),
        Destination(flag: "🇬🇷", name: "Mykonos", country: "Grèce", category: .beach, latitude: 37.4467, longitude: 25.3289),
        Destination(flag: "🇬🇷", name: "Santorin, Oia", country: "Grèce", category: .beach, latitude: 36.4618, longitude: 25.3753),
        Destination(flag: "🇲🇦", name: "Marrakech, Jemaa el-Fna", country: "Maroc", category: .city, latitude: 31.6258, longitude: -7.9891),
        Destination(flag: "🇹🇷", name: "Istanbul, Sainte-Sophie", country: "Turquie", category: .landmark, latitude: 41.0086, longitude: 28.9802),
        Destination(flag: "🇯🇵", name: "Tokyo, Shibuya", country: "Japon", category: .city, latitude: 35.6595, longitude: 139.7005),
        Destination(flag: "🇹🇭", name: "Phuket, Patong Beach", country: "Thaïlande", category: .beach, latitude: 7.8961, longitude: 98.2954),
        Destination(flag: "🇮🇩", name: "Bali, Canggu", country: "Indonésie", category: .beach, latitude: -8.6478, longitude: 115.1385),
        Destination(flag: "🇲🇻", name: "Maldives, Malé", country: "Maldives", category: .beach, latitude: 4.1755, longitude: 73.5093),
        Destination(flag: "🇧🇷", name: "Rio, Copacabana", country: "Brésil", category: .beach, latitude: -22.9711, longitude: -43.1822),
        Destination(flag: "🇦🇺", name: "Sydney, l'Opéra", country: "Australie", category: .landmark, latitude: -33.8568, longitude: 151.2153),
    ]
}

struct BookmarksView: View {
    @Binding var bookmarks: [LocationBookmark]
    let onSelect: (LocationBookmark) -> Void
    let onSelectDestination: (CLLocationCoordinate2D, String) -> Void
    let onDelete: (IndexSet) -> Void
    var onSave: () -> Void = {}

    @AppStorage("homeLatitude") private var homeLatitude: Double = 0
    @AppStorage("homeLongitude") private var homeLongitude: Double = 0
    @AppStorage("homeAddress") private var homeAddress = ""

    @State private var tab = 0
    @State private var category = Destination.Category.all
    @State private var filter = ""
    @State private var showAddPlace = false
    @State private var showHomeEditor = false
    @State private var editing: LocationBookmark?

    private var hasHome: Bool { homeLatitude != 0 || homeLongitude != 0 }

    private var destinations: [Destination] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return Destination.all.filter { destination in
            (category == .all || destination.category == category)
                && (query.isEmpty
                    || destination.name.localizedCaseInsensitiveContains(query)
                    || destination.country.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Liste", selection: $tab) {
                    Text("Destinations").tag(0)
                    Text("Mes favoris").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if tab == 0 {
                    destinationList
                } else {
                    placesList
                }
            }
            .navigationTitle(tab == 0 ? "Destinations" : "Mes favoris")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showAddPlace) {
                AddPlaceSheet { name, icon, address, coordinate in
                    bookmarks.append(LocationBookmark(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, icon: icon, address: address))
                    onSave()
                }
            }
            .sheet(isPresented: $showHomeEditor) {
                AddPlaceSheet(title: "Ma maison", askName: false) { _, _, address, coordinate in
                    homeLatitude = coordinate.latitude
                    homeLongitude = coordinate.longitude
                    homeAddress = address
                }
            }
            .sheet(item: $editing) { place in
                AddPlaceSheet(title: "Modifier l'adresse", initialName: place.name, initialIcon: place.icon ?? PlaceIcon.other.rawValue) { name, icon, address, coordinate in
                    if let index = bookmarks.firstIndex(where: { $0.id == place.id }) {
                        bookmarks[index] = LocationBookmark(id: place.id, name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, icon: icon, address: address)
                        onSave()
                    }
                }
            }
        }
    }

    /// Maison en premier, puis les adresses nommées (chez un pote, le lycée…), comme dans un GPS.
    private var placesList: some View {
        List {
            Section {
                Button {
                    if hasHome {
                        onSelect(LocationBookmark(name: "Maison", latitude: homeLatitude, longitude: homeLongitude))
                    } else {
                        showHomeEditor = true
                    }
                } label: {
                    placeRow(icon: "house.fill", title: "Maison", subtitle: hasHome ? (homeAddress.isEmpty ? "Choisie sur la carte" : homeAddress) : "Ajoute ton adresse : elle sert au faux voyage, au retour discret et aux trajets", highlighted: !hasHome)
                }
                .swipeActions {
                    if hasHome {
                        Button("Modifier") { showHomeEditor = true }.tint(.blue)
                    }
                }
                if hasHome {
                    Button("Changer l'adresse de ma maison") { showHomeEditor = true }
                        .font(.footnote.weight(.semibold))
                }
            }

            Section {
                ForEach(bookmarks) { bookmark in
                    Button {
                        onSelect(bookmark)
                    } label: {
                        placeRow(icon: bookmark.icon ?? "star.fill", title: bookmark.name, subtitle: bookmark.address ?? String(format: "%.5f, %.5f", bookmark.latitude, bookmark.longitude), highlighted: false)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("Supprimer", role: .destructive) {
                            if let index = bookmarks.firstIndex(where: { $0.id == bookmark.id }) {
                                onDelete(IndexSet(integer: index))
                            }
                        }
                        Button("Modifier") { editing = bookmark }.tint(.blue)
                    }
                }
                Button {
                    showAddPlace = true
                } label: {
                    Label("Ajouter une adresse", systemImage: "plus.circle.fill")
                        .font(.body.weight(.semibold))
                }
            } header: {
                Text("Mes favoris")
            } footer: {
                Text("Chez un pote, ton lycée, ton resto préféré… Touche une adresse pour t'y téléporter. Elles apparaissent aussi dans Trajets. Glisse vers la gauche pour modifier ou supprimer.")
            }
        }
    }

    private func placeRow(icon: String, title: String, subtitle: String, highlighted: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundStyle(.black)
                .frame(width: 38, height: 38)
                .background(Color.accentColor.opacity(highlighted ? 0.6 : 1), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private var destinationList: some View {
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Destination.Category.allCases) { item in
                            Button {
                                category = item
                            } label: {
                                Text(item.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(category == item ? Color.black : Color.primary)
                                    .background(
                                        category == item ? Color.accentColor : Color.secondary.opacity(0.18),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(destinations) { destination in
                    Button {
                        onSelectDestination(destination.coordinate, destination.name)
                    } label: {
                        HStack(spacing: 12) {
                            Text(destination.flag).font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(destination.name).foregroundStyle(.primary)
                                Text(destination.country).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                if destinations.isEmpty {
                    Text("Aucune destination ne correspond.").foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filtrer les destinations")
        .scrollDismissesKeyboard(.immediately)
    }
}


/// Pendant l'essai : explique ce que l'abonnement débloque et ouvre le paiement immédiat sur le site.
private struct UpgradeSheet: View {
    let feature: String
    var tierName: String = "Annuel"
    var isTrial: Bool = true
    let buyURL: URL
    let onClose: () -> Void

    private let unlocked: [(String, String)] = [
        ("point.topleft.down.curvedto.point.bottomright.up", "Trajets à pied, à vélo, en moto ou en voiture"),
        ("gamecontroller.fill", "Manette pour avancer en direct"),
        ("airplane", "Train, avion et bateau, de porte à porte"),
        ("map", "Circuits tout prêts"),
        ("mappin.and.ellipse", "Destinations, étapes et départ programmé"),
        ("dot.radiowaves.left.and.right", "Micro-mouvements et retour automatique"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "lock.open.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(isTrial ? "\(feature) : avec l'abonnement" : "\(feature) : inclus dans l'\(tierName)")
                        .font(.title2.weight(.bold))
                    Text(isTrial ? "Ton essai gratuit comprend les bases : te téléporter n'importe où, tes favoris et revenir à ta vraie position. Abonne-toi maintenant pour tout débloquer tout de suite." : "Passe à l'\(tierName) sur changetaloc.com : ton abonnement actuel s'arrête dès que le paiement passe, tu n'es jamais prélevé deux fois.")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(unlocked, id: \.1) { item in
                            Label(item.1, systemImage: item.0)
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    Link(destination: buyURL) {
                        Text(isTrial ? "Passer à l'abonnement maintenant" : "Passer à l'\(tierName)")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    Text(isTrial ? "Ton essai s'arrête et le paiement démarre aujourd'hui : rien n'est prélevé deux fois. Sans engagement : tu résilies en 1 clic depuis ton compte, et l'abonnement s'arrête à la fin de la période payée." : "Renouvelé au même prix, résiliable en 1 clic depuis ton compte.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isTrial ? "Continuer l'essai" : "Plus tard", action: onClose)
                }
            }
        }
    }
}


/// Marque toujours visible en haut à gauche de la carte, comme LiveLoc :
/// logo + nom, rien d'autre.
/// Réserve de la place en haut de la pile de navigation : la barre du système (Favoris / Trajet /
/// Circuits + recherche) descend de `height` points, alors que la carte, qui ignore les marges,
/// continue de remplir tout l'écran derrière. Un simple safeAreaInset ne déplace pas cette barre.
struct NavigationBarTopSpace: UIViewControllerRepresentable {
    let height: CGFloat
    /// Place réservée en bas pour la barre Carte / Destinations / Trajets…
    var bottom: CGFloat = 0

    func makeUIViewController(context: Context) -> Controller { Controller(height: height, bottom: bottom) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.height = height
        controller.bottom = bottom
        controller.apply()
    }

    final class Controller: UIViewController {
        var height: CGFloat
        var bottom: CGFloat

        init(height: CGFloat, bottom: CGFloat) {
            self.height = height
            self.bottom = bottom
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) non utilisé") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        func apply() {
            var candidate: UIViewController? = parent
            while let current = candidate, !(current is UINavigationController) {
                candidate = current.parent
            }
            guard let navigation = candidate as? UINavigationController else {
                // Pas encore rattaché : on réessaie au prochain tour.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent != nil, self.navigationController != nil else { return }
                    self.apply()
                }
                return
            }
            if navigation.additionalSafeAreaInsets.top != height {
                navigation.additionalSafeAreaInsets.top = height
            }
            if navigation.additionalSafeAreaInsets.bottom != bottom {
                navigation.additionalSafeAreaInsets.bottom = bottom
            }
        }
    }
}

// Pastille ChangeTaLoc tout en haut de la carte (au-dessus de Favoris / Trajet / Circuits),
// pour que le nom de l'app se voie sur les enregistrements d'écran. Ne capte aucun toucher.
struct BrandPill: View {
    /// Hauteur totale de la pastille (30 de logo + 2 × 5 de marge intérieure + 2 au-dessus + 4 au-dessous).
    static let reservedHeight: CGFloat = 46

    var body: some View {
        HStack(spacing: 8) {
            Image("StikDebug")
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            (Text("Change").foregroundStyle(.white)
                + Text("TaLoc").foregroundStyle(Color(red: 1.0, green: 0.9, blue: 0.0)))
                .font(.system(size: 22, weight: .heavy))
                .kerning(-0.4)
        }
        .padding(.leading, 6)
        .padding(.trailing, 16)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(red: 1.0, green: 0.9, blue: 0.0).opacity(0.4), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(height: Self.reservedHeight)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ChangeTaLoc")
    }
}

/// Fond « verre » arrondi (iOS 26), matériau flou avant.
private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
