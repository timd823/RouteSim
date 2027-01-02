import Foundation

/// A place on the route where the vehicle comes to a full stop.
public struct RouteStop: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var coordinate: Coordinate
    /// Distance from route start in metres.
    public var distance: Double
    /// Seconds to stand still; nil uses the profile's default.
    public var dwell: Double?
    /// A red traffic light, not a station.
    public var signal: Bool?
    /// Times from the timetable.
    public var arrival: Date?
    public var departure: Date?

    public var isSignal: Bool { signal == true }

    public init(id: Int, name: String, coordinate: Coordinate, distance: Double, dwell: Double? = nil,
                signal: Bool? = nil, arrival: Date? = nil, departure: Date? = nil) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.distance = distance
        self.dwell = dwell
        self.signal = signal
        self.arrival = arrival
        self.departure = departure
    }
}

/// A speed limit from `start` (metres from the route start) up to the next zone.
public struct SpeedZone: Codable, Equatable, Sendable {
    /// Value for roads without a limit.
    public static let unlimited = 999.0
    public var start: Double
    public var kmh: Double

    public init(start: Double, kmh: Double) {
        self.start = start
        self.kmh = kmh
    }
}

/// When a train leaves the first and reaches the last station.
public struct Timetable: Codable, Equatable, Sendable {
    public var departure: Date
    public var arrival: Date

    public init(departure: Date, arrival: Date) {
        self.departure = departure
        self.arrival = arrival
    }
}

public struct RoutePlan: Codable, Sendable, Equatable {
    public var name: String
    public var mode: TravelMode
    public var path: Polyline
    /// Intermediate stops, sorted by distance. Start and end are implicit.
    public var stops: [RouteStop]
    public var startName: String?
    public var endName: String?
    /// Speed limits, sorted by start. Optional so that routes saved by older versions still load.
    public var speedZones: [SpeedZone]?
    public var timetable: Timetable?

    public init(name: String, mode: TravelMode, path: Polyline, stops: [RouteStop] = [],
                startName: String? = nil, endName: String? = nil) {
        self.name = name
        self.mode = mode
        self.path = path
        self.startName = startName
        self.endName = endName
        let length = path.length
        // Stops at the very start or end are not "intermediate".
        self.stops = stops
            .filter { $0.distance > 1 && $0.distance < length - 1 }
            .sorted { $0.distance < $1.distance }
    }

    public var length: Double { path.length }

    public func reversed() -> RoutePlan {
        let len = path.length
        let rev = stops.reversed().enumerated().map { i, s in
            RouteStop(id: i, name: s.name, coordinate: s.coordinate, distance: len - s.distance, dwell: s.dwell, signal: s.signal)
        }
        var plan = RoutePlan(name: name, mode: mode, path: path.reversed(), stops: Array(rev),
                             startName: endName, endName: startName)
        if let zones = speedZones {
            plan.speedZones = zones.indices.reversed().map { i in
                let end = i + 1 < zones.count ? zones[i + 1].start : len
                return SpeedZone(start: max(0, len - end), kmh: zones[i].kmh)
            }
        }
        return plan
    }

    /// The same journey with every time of the timetable moved, so that it departs at `date`.
    public func departing(at date: Date) -> RoutePlan {
        guard let t = timetable else { return self }
        let shift = date.timeIntervalSince(t.departure)
        var plan = self
        plan.timetable = Timetable(departure: date, arrival: t.arrival + shift)
        for i in plan.stops.indices {
            plan.stops[i].arrival = stops[i].arrival.map { $0 + shift }
            plan.stops[i].departure = stops[i].departure.map { $0 + shift }
        }
        return plan
    }

    public var signalCount: Int { stops.filter(\.isSignal).count }
    /// Stops without the traffic lights.
    public var stations: [RouteStop] { stops.filter { !$0.isSignal } }

    /// Speed limit in km/h at a distance, nil when unknown.
    public func speedLimit(at s: Double) -> Double? {
        guard let zones = speedZones, var hit = zones.first else { return nil }
        for z in zones where z.start <= s { hit = z }
        return hit.kmh
    }
}
