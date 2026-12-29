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

    public init(id: Int, name: String, coordinate: Coordinate, distance: Double, dwell: Double? = nil) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.distance = distance
        self.dwell = dwell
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
            RouteStop(id: i, name: s.name, coordinate: s.coordinate, distance: len - s.distance, dwell: s.dwell)
        }
        return RoutePlan(name: name, mode: mode, path: path.reversed(), stops: Array(rev),
                         startName: endName, endName: startName)
    }
}
