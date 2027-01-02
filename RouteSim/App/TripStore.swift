import CoreLocation
import Foundation
import RouteSimCore

/// Favourites and history, kept in a file because routes have many points.
@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var library: TripLibrary
    private let queue = DispatchQueue(label: "routesim.trips", qos: .utility)

    nonisolated private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("trips.json")
    }

    init() {
        library = (try? Data(contentsOf: Self.url)).flatMap { try? JSONDecoder().decode(TripLibrary.self, from: $0) } ?? TripLibrary()
    }

    func change(_ body: (inout TripLibrary) -> Void) {
        body(&library)
        let copy = library
        queue.async {
            guard let data = try? JSONEncoder().encode(copy) else { return }
            try? data.write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func isFavorite(_ trip: SavedTrip) -> Bool { library.find(trip)?.favorite ?? false }

    /// Places that appear in favourites and history, without repeats.
    var places: [SavedPlace] {
        var out: [SavedPlace] = []
        for trip in library.favorites + library.history {
            for p in [trip.destination, trip.start].compactMap({ $0 })
            where !["Aktueller Ort", "Mein Standort"].contains(p.name)
                && !out.contains(where: { $0.name == p.name || Geo.distance($0.coordinate, p.coordinate) < 25 }) {
                out.append(p)
            }
            if out.count >= 8 { break }
        }
        return Array(out.prefix(8))
    }
}

extension Place {
    init(_ p: SavedPlace) { self.init(name: p.name, coordinate: p.coordinate) }
    var saved: SavedPlace { SavedPlace(name: name, coordinate: coordinate) }
}

/// Asks iOS once where the iPhone is.
@MainActor
final class CurrentLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<Coordinate?, Never>?

    func get() async -> Coordinate? {
        guard waiting == nil else { return nil }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        return await withCheckedContinuation { c in
            waiting = c
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: finish(nil)
            default: manager.requestLocation()
            }
        }
    }

    private func finish(_ c: Coordinate?) {
        waiting?.resume(returning: c)
        waiting = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.waiting != nil else { return }
            switch self.manager.authorizationStatus {
            case .notDetermined: break
            case .denied, .restricted: self.finish(nil)
            default: self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let c = locations.last.map { Coordinate($0.coordinate) }
        Task { @MainActor in self.finish(c) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}
