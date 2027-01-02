import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finds train connections in real timetables via Transitous (a public MOTIS server),
/// including changes. It knows how far a station may be from the chosen place, which matters
/// where it lies outside of town, and returns the shape of the track.
public enum TransitRoute {
    public static let endpoint = URL(string: "https://api.transitous.org/api/v5/plan")!
    /// How long the walk to the station may be, in seconds (about 6 km).
    static let maxAccess = 5400

    public static func url(from: Coordinate, to: Coordinate) -> URL {
        func place(_ c: Coordinate) -> String {
            String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), c.latitude, c.longitude)
        }
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "fromPlace", value: place(from)),
            URLQueryItem(name: "toPlace", value: place(to)),
            URLQueryItem(name: "transitModes", value: "RAIL"),
            URLQueryItem(name: "directModes", value: ""),
            URLQueryItem(name: "maxPreTransitTime", value: "\(maxAccess)"),
            URLQueryItem(name: "maxPostTransitTime", value: "\(maxAccess)"),
            URLQueryItem(name: "numItineraries", value: "5"),
            URLQueryItem(name: "searchWindow", value: "14400"),
            URLQueryItem(name: "detailedTransfers", value: "false"),
        ]
        return parts.url!
    }

    // MARK: - JSON

    struct Response: Decodable { let itineraries: [Itinerary] }
    struct Itinerary: Decodable { let legs: [Leg] }
    struct Stop: Decodable {
        let name: String
        let lat: Double
        let lon: Double
        let cancelled: Bool?
        let arrival: String?
        let departure: String?
        var coordinate: Coordinate { Coordinate(latitude: lat, longitude: lon) }
    }
    struct Shape: Decodable {
        let points: String
        let precision: Int?
    }
    struct Leg: Decodable {
        let mode: String
        let from: Stop
        let to: Stop
        let displayName: String?
        let routeShortName: String?
        let agencyName: String?
        let intermediateStops: [Stop]?
        let legGeometry: Shape?
        let cancelled: Bool?
        let startTime: String?
        let endTime: String?
    }

    static func date(_ text: String?) -> Date? {
        text.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// Google's encoded polyline format with a variable number of decimals.
    static func decode(polyline: String, precision: Int) -> [Coordinate] {
        let bytes = Array(polyline.utf8)
        let factor = pow(10, Double(precision))
        var out: [Coordinate] = []
        var i = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count, shift < 60 {
                let b = Int(bytes[i]) - 63
                i += 1
                guard b >= 0 else { return nil }
                result |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return result & 1 == 1 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        var lat = 0, lon = 0
        while i < bytes.count {
            guard let a = next(), let b = next() else { break }
            lat += a
            lon += b
            out.append(Coordinate(latitude: Double(lat) / factor, longitude: Double(lon) / factor))
        }
        return out
    }

    /// "RE15 (90267)" → "RE15", "GX030600" → "GX"
    static func lineName(_ leg: Leg) -> String {
        let raw = [leg.displayName, leg.routeShortName].compactMap { $0 }.first { !$0.isEmpty } ?? "Zug"
        let short = raw.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\D)\d{5,}$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? raw : short
    }

    /// Some feeds only know the stations and draw straight lines between them.
    static func isCoarse(_ line: Polyline, stops: Int) -> Bool {
        guard line.points.count >= 2 else { return true }
        let longest = zip(line.cumulative, line.cumulative.dropFirst()).map { $1 - $0 }.max() ?? 0
        if longest > 12_000 { return true }
        return line.length > 10_000 && line.points.count <= stops + 2
    }

    public struct Result: Sendable {
        /// Follow the real track.
        public var exact: [RailRoute.Candidate] = []
        /// Only straight lines between stations, at least in parts.
        public var coarse: [RailRoute.Candidate] = []
    }

    /// `byTime` keeps every departure instead of one per stopping pattern.
    public static func candidates(from json: Data, byTime: Bool = false) throws -> Result {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: json)
        } catch {
            throw RailRoute.RailError.badResponse(String(describing: error).prefix(200).description)
        }

        struct Option { let key: String; let changes: Int; let detail: Double; let coarse: Bool; let make: (Int) -> RailRoute.Candidate }
        var options: [Option] = []
        for itinerary in response.itineraries {
            let legs = itinerary.legs.filter { $0.mode != "WALK" }
            guard !legs.isEmpty, !legs.contains(where: { $0.cancelled == true }) else { continue }

            var points: [Coordinate] = []
            var stops: [RouteStop] = []
            var travelled = 0.0
            var coarse = false
            var key: [String] = []
            for (n, leg) in legs.enumerated() {
                let halts = (leg.intermediateStops ?? []).filter { $0.cancelled != true }
                var line = Polyline(leg.legGeometry.map { decode(polyline: $0.points, precision: $0.precision ?? 6) } ?? [])
                if line.length < 50 {
                    line = Polyline([leg.from.coordinate] + halts.map(\.coordinate) + [leg.to.coordinate])
                }
                coarse = coarse || isCoarse(line, stops: halts.count)
                if n > 0 {
                    // Change trains: stand still where the previous one arrived.
                    stops.append(RouteStop(id: stops.count, name: "\(leg.from.name) (Umstieg)", coordinate: points.last ?? leg.from.coordinate, distance: travelled,
                                           arrival: date(legs[n - 1].endTime), departure: date(leg.startTime)))
                    if let last = points.last, let first = line.points.first { travelled += Geo.distance(last, first) }
                }
                var minS = 0.0
                for halt in halts {
                    let p = line.project(halt.coordinate, from: minS)
                    guard p.offset < 1000 else { continue }
                    minS = p.s
                    stops.append(RouteStop(id: stops.count, name: halt.name, coordinate: line.coordinate(at: p.s), distance: travelled + p.s,
                                           arrival: date(halt.arrival), departure: date(halt.departure)))
                }
                points += line.points
                travelled += line.length
                // Long-distance trains have a number per trip; one entry per stopping pattern is enough.
                let name = lineName(leg)
                let longDistance = leg.mode == "HIGHSPEED_RAIL" || leg.mode == "LONG_DISTANCE"
                key.append("\(longDistance ? name.filter { !$0.isNumber } : name)/\(halts.count)")
            }
            let path = Polyline(points)
            guard path.length > 100, let first = legs.first, let last = legs.last else { continue }
            if byTime { key.append(first.startTime ?? "") }

            let lines = legs.map(lineName).joined(separator: " + ")
            let changes = legs.count - 1
            let halts = stops.count - changes
            let operatorName = legs.count == 1 ? first.agencyName.map { " · \($0)" } ?? "" : ""
            let subtitle = "\(first.from.name) → \(last.to.name) · \(RailRoute.haltText(halts))"
                + (changes > 0 ? " · \(changes) Umstieg\(changes > 1 ? "e" : "")" : "")
                + " · \(String(format: "%.1f", path.length / 1000)) km" + (coarse ? " · Strecke vereinfacht" : "")
            var plan = RoutePlan(name: "\(lines): \(first.from.name) → \(last.to.name)", mode: .train, path: path,
                                 stops: stops, startName: first.from.name, endName: last.to.name)
            if let start = date(first.startTime), let end = date(last.endTime), start < end {
                plan.timetable = Timetable(departure: start, arrival: end)
            }
            options.append(Option(key: key.joined(separator: "|"), changes: changes,
                                  detail: Double(path.points.count) / path.length, coarse: coarse) { rank in
                RailRoute.Candidate(id: Int64(-1 - rank), title: lines + operatorName, subtitle: subtitle,
                                    routeType: "train", plan: plan, score: Double(rank), gapCount: 0)
            })
        }

        // The same train is often in several feeds: keep the most detailed track of each.
        var best: [String: Int] = [:]
        for (i, o) in options.enumerated() {
            if let j = best[o.key] {
                let old = options[j]
                if (old.coarse && !o.coarse) || (old.coarse == o.coarse && o.detail > old.detail) { best[o.key] = i }
            } else {
                best[o.key] = i
            }
        }
        // Fewest changes first, then as delivered (by departure).
        let order = byTime ? best.values.sorted()
            : best.values.sorted { (options[$0].changes, $0) < (options[$1].changes, $1) }
        var result = Result()
        for (rank, i) in order.enumerated() {
            let c = options[i].make(rank)
            if options[i].coarse { result.coarse.append(c) } else { result.exact.append(c) }
        }
        return result
    }

    public static func search(from: Coordinate, to: Coordinate, byTime: Bool = false, session: URLSession = .shared) async throws -> Result {
        var req = URLRequest(url: url(from: from, to: to), timeoutInterval: 30)
        req.setValue("RouteSim/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw RailRoute.RailError.network("HTTP \(http.statusCode) vom Fahrplandienst")
        }
        return try candidates(from: data, byTime: byTime)
    }
}

/// Timetable first, OpenStreetMap lines as a fallback.
public enum TrainSearch {
    public static func search(from: Coordinate, to: Coordinate, radius: Int, byTime: Bool = false) async throws -> [RailRoute.Candidate] {
        try await search(radius: radius,
                         timetable: { try await TransitRoute.search(from: from, to: to, byTime: byTime) },
                         map: { try await RailRoute.search(from: from, to: to, radius: $0) })
    }

    /// Ends the work when it takes longer.
    private static func limited<T: Sendable>(to seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }

    static func search(radius: Int, patience: Double = 20, timetable: () async throws -> TransitRoute.Result,
                       map: @escaping @Sendable (Int) async throws -> [RailRoute.Candidate]) async throws -> [RailRoute.Candidate] {
        var coarse: [RailRoute.Candidate] = []
        var timetableAnswered = false
        do {
            let found = try await timetable()
            if !found.exact.isEmpty { return found.exact + found.coarse }
            coarse = found.coarse
            timetableAnswered = true
        } catch {
            try Task.checkCancellation()
        }
        // Without a timetable nobody knows where the station is, so look further and further.
        let radii = timetableAnswered ? [radius] : [radius] + [2500, 8000].filter { $0 > radius }
        for r in radii {
            do {
                // With something to show already, nobody wants to wait for minutes.
                if !coarse.isEmpty { return try await limited(to: patience) { try await map(r) } + coarse }
                return try await map(r)
            } catch RailRoute.RailError.noRoutes {
                continue
            } catch {
                if !coarse.isEmpty { return coarse }
                if timetableAnswered { throw RailRoute.RailError.noRoutes }
                throw error
            }
        }
        if !coarse.isEmpty { return coarse }
        throw RailRoute.RailError.noRoutes
    }
}
