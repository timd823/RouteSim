import CoreLocation
import Foundation
import MapKit
import RouteSimCore

extension Coordinate {
    init(_ c: CLLocationCoordinate2D) { self.init(latitude: c.latitude, longitude: c.longitude) }
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// A chosen place (start, destination or fixed point).
struct Place: Equatable, Identifiable {
    var id = UUID()
    var name: String
    var coordinate: Coordinate

    static func == (a: Place, b: Place) -> Bool { a.id == b.id }
}

enum PlannerError: LocalizedError {
    case missingPoints
    case noRoute(String)

    var errorDescription: String? {
        switch self {
        case .missingPoints: return "Bitte Start und Ziel wählen."
        case .noRoute(let m): return "Keine Route gefunden: \(m)"
        }
    }
}

enum RoutePlanner {
    /// Street routes from Apple Maps. Cycling uses walking paths (MapKit has no cycling routes).
    static func streetRoute(mode: TravelMode, waypoints: [Place]) async throws -> RoutePlan {
        guard waypoints.count >= 2 else { throw PlannerError.missingPoints }
        var all: [Coordinate] = []
        for (a, b) in zip(waypoints, waypoints.dropFirst()) {
            let req = MKDirections.Request()
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate.cl))
            req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b.coordinate.cl))
            req.transportType = mode == .driving ? .automobile : .walking
            req.requestsAlternateRoutes = false
            do {
                let resp = try await MKDirections(request: req).calculate()
                guard let route = resp.routes.first else { throw PlannerError.noRoute("\(a.name) → \(b.name)") }
                let pl = route.polyline
                var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pl.pointCount)
                pl.getCoordinates(&coords, range: NSRange(location: 0, length: pl.pointCount))
                let leg = coords.map(Coordinate.init)
                all.append(contentsOf: all.isEmpty ? leg : Array(leg.dropFirst()))
            } catch let e as PlannerError {
                throw e
            } catch {
                throw PlannerError.noRoute(error.localizedDescription)
            }
        }
        // Apple begins at the nearest road. Begin exactly where the start is, so nothing jumps.
        if let first = all.first, Geo.distance(first, waypoints[0].coordinate) > 2 { all.insert(waypoints[0].coordinate, at: 0) }
        let path = Polyline(all)
        guard path.points.count >= 2 else { throw PlannerError.noRoute("leere Route") }
        let name = "\(mode.title): \(waypoints.first!.name) → \(waypoints.last!.name)"
        return RoutePlan(name: name, mode: mode, path: path, stops: [],
                         startName: waypoints.first!.name, endName: waypoints.last!.name)
    }

    /// Straight lines between tapped points; each tapped point becomes a short stop if asked.
    static func manualRoute(mode: TravelMode, waypoints: [Place], stopAtWaypoints: Bool) -> RoutePlan? {
        guard waypoints.count >= 2 else { return nil }
        // Fine enough that long straight lines follow the curve of the earth.
        let path = Polyline(waypoints.map(\.coordinate)).resampled(spacing: 1000)
        var stops: [RouteStop] = []
        if stopAtWaypoints {
            var minS = 0.0
            for (i, w) in waypoints.enumerated().dropFirst().dropLast() {
                let s = path.project(w.coordinate, from: minS).s
                minS = s
                stops.append(RouteStop(id: i, name: w.name, coordinate: w.coordinate, distance: s))
            }
        }
        return RoutePlan(name: "\(mode.title): eigene Route", mode: mode, path: path, stops: stops,
                         startName: waypoints.first!.name, endName: waypoints.last!.name)
    }

    /// The way from the current location to where a route begins. Always finds one.
    static func approach(from here: Coordinate, to start: Coordinate, name: String) async -> RoutePlan {
        let mode: TravelMode = Geo.distance(here, start) < 1500 ? .walking : .driving
        let points = [Place(name: "Mein Standort", coordinate: here), Place(name: name, coordinate: start)]
        var plan = (try? await streetRoute(mode: mode, waypoints: points))
            ?? RoutePlan(name: "", mode: mode, path: Polyline([here, start]))
        if let last = plan.path.points.last, Geo.distance(last, start) > 2 {
            plan = RoutePlan(name: "", mode: mode, path: Polyline(plan.path.points + [start]))
        }
        plan.name = "Weg zu \(name)"
        plan.startName = "Mein Standort"
        plan.endName = name
        return plan
    }

    static func reverseName(_ c: Coordinate) async -> String {
        let geocoder = CLGeocoder()
        if let p = try? await geocoder.reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first {
            // The name of a whole district says little; the street is better.
            if let street = p.thoroughfare, p.name == nil || p.name == p.subLocality || p.name == p.locality { return street }
            return p.name ?? p.locality ?? String(format: "%.4f, %.4f", c.latitude, c.longitude)
        }
        return String(format: "%.4f, %.4f", c.latitude, c.longitude)
    }
}

/// Autocomplete search for places and stations.
@MainActor
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" {
        didSet {
            isSearching = !query.isEmpty
            if query.isEmpty { results = [] }
            completer.queryFragment = query
        }
    }
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    @Published private(set) var isSearching = false
    /// The search itself failed, usually without internet.
    @Published private(set) var failed = false
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func setRegion(around c: Coordinate?) {
        guard let c else { return }
        completer.region = MKCoordinateRegion(center: c.cl, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let r = completer.results, more = completer.isSearching
        Task { @MainActor in
            self.results = r
            self.isSearching = more
            self.failed = false
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.results = []
            self.isSearching = false
            self.failed = true
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> Place? {
        let req = MKLocalSearch.Request(completion: completion)
        guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { return nil }
        let c = item.placemark.coordinate
        return Place(name: item.name ?? completion.title, coordinate: Coordinate(c))
    }
}
