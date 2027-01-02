import Foundation

/// A place as it is stored on disk.
public struct SavedPlace: Codable, Equatable, Sendable {
    public var name: String
    public var coordinate: Coordinate

    public init(name: String, coordinate: Coordinate) {
        self.name = name
        self.coordinate = coordinate
    }
}

/// A fixed place or a route in the favourites or the history.
public struct SavedTrip: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// nil = fixed place (only `destination` counts).
    public var mode: TravelMode?
    public var start: SavedPlace?
    public var destination: SavedPlace
    public var waypoints: [SavedPlace]
    public var followStreets: Bool
    /// The finished route, so it can start again at once and without a network.
    public var plan: RoutePlan?
    public var lastUsed: Date
    public var favorite: Bool
    /// The way itself comes from a file (GPX) and not from a route search. Optional so that
    /// trips saved by older versions still load.
    public var track: Bool?

    public init(id: UUID = UUID(), name: String, mode: TravelMode?, start: SavedPlace?, destination: SavedPlace,
                waypoints: [SavedPlace] = [], followStreets: Bool = true, plan: RoutePlan? = nil,
                lastUsed: Date = Date(), favorite: Bool = false, track: Bool? = nil) {
        self.id = id
        self.name = name
        self.mode = mode
        self.start = start
        self.destination = destination
        self.waypoints = waypoints
        self.followStreets = followStreets
        self.plan = plan
        self.lastUsed = lastUsed
        self.favorite = favorite
        self.track = track
    }

    /// The same trip, whatever it is called and whenever it was used.
    public func matches(_ o: SavedTrip) -> Bool {
        func near(_ a: SavedPlace?, _ b: SavedPlace?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return Geo.distance(a.coordinate, b.coordinate) < 25
        }
        guard mode == o.mode, near(destination, o.destination) else { return false }
        guard let mode else { return true }
        guard (track ?? false) == (o.track ?? false) else { return false }
        // Two different tracks can begin and end at the same places.
        if track == true, abs((plan?.length ?? 0) - (o.plan?.length ?? 0)) > 1 { return false }
        return near(start, o.start) && waypoints.count == o.waypoints.count
            && zip(waypoints, o.waypoints).allSatisfy { near($0, $1) }
            && (mode != .train || plan?.name == o.plan?.name)
    }
}

/// Favourites and the most recent trips.
public struct TripLibrary: Codable, Equatable, Sendable {
    public static let historyLimit = 30
    public private(set) var trips: [SavedTrip] = []

    public init() {}

    public var favorites: [SavedTrip] {
        trips.filter(\.favorite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    public var history: [SavedTrip] { trips.sorted { $0.lastUsed > $1.lastUsed } }

    public func find(_ trip: SavedTrip) -> SavedTrip? { trips.first { $0.matches(trip) } }

    /// Remembers a started trip. Repeating one moves it to the top, its name and star stay.
    public mutating func use(_ trip: SavedTrip, at date: Date = Date()) {
        var t = trip
        t.lastUsed = date
        if let i = trips.firstIndex(where: { $0.matches(trip) }) {
            (t.id, t.name, t.favorite) = (trips[i].id, trips[i].name, trips[i].favorite)
            trips[i] = t
        } else {
            trips.append(t)
        }
        trim()
    }

    public mutating func setFavorite(_ on: Bool, _ trip: SavedTrip) {
        if let i = trips.firstIndex(where: { $0.id == trip.id || $0.matches(trip) }) {
            trips[i].favorite = on
        } else if on {
            var t = trip
            t.favorite = true
            trips.append(t)
        }
        trim()
    }

    public mutating func rename(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = trips.firstIndex(where: { $0.id == id }) else { return }
        trips[i].name = clean
    }

    public mutating func remove(_ id: UUID) { trips.removeAll { $0.id == id } }
    public mutating func clearHistory() { trips.removeAll { !$0.favorite } }

    private mutating func trim() {
        let old = trips.filter { !$0.favorite }.sorted { $0.lastUsed > $1.lastUsed }.dropFirst(Self.historyLimit)
        let drop = Set(old.map(\.id))
        trips.removeAll { drop.contains($0.id) }
    }
}
