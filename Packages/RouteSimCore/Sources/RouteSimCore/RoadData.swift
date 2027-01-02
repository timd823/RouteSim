import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Speed limits and traffic lights along a car route, from OpenStreetMap.
public enum RoadData {
    /// Longer routes would need too many requests to a public server.
    public static let maxLength = 900_000.0
    static let roads = "^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|service|road)(_link)?$"

    // MARK: Request

    /// Points that keep the shape within `tolerance` metres (Douglas-Peucker).
    static func simplify(_ p: [Coordinate], tolerance: Double) -> [Coordinate] {
        guard p.count > 2 else { return p }
        var keep = Array(repeating: false, count: p.count)
        keep[0] = true
        keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let e = Geo.enu(p[b], origin: p[a])
            let len2 = e.x * e.x + e.y * e.y
            var worst = (index: a, offset: 0.0)
            for i in (a + 1)..<b {
                let q = Geo.enu(p[i], origin: p[a])
                let t = len2 > 0 ? min(1, max(0, (q.x * e.x + q.y * e.y) / len2)) : 0
                let off = hypot(q.x - t * e.x, q.y - t * e.y)
                if off > worst.offset { worst = (i, off) }
            }
            if worst.offset > tolerance {
                keep[worst.index] = true
                stack.append((a, worst.index))
                stack.append((worst.index, b))
            }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// One Overpass request per piece of the route.
    static func queries(for path: Polyline) -> [String] {
        let pieces = max(1, Int((path.length / 30_000).rounded(.up)))
        var out: [String] = []
        for k in 0..<pieces {
            let part = path.slice(from: path.length * Double(k) / Double(pieces),
                                  to: path.length * Double(k + 1) / Double(pieces))
            let points = simplify(part.points, tolerance: 8)
            // Very winding roads: a request stays small enough for the server.
            for start in stride(from: 0, to: max(1, points.count - 1), by: 200) {
                let chunk = points[start..<min(points.count, start + 201)]
                let line = chunk.map {
                    String(format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"), $0.latitude, $0.longitude)
                }.joined(separator: ",")
                out.append("""
                [out:json][timeout:45];
                way(around:22,\(line))[highway~"\(roads)"];
                out tags geom;
                node(around:15,\(line))[highway=traffic_signals];
                out;
                """)
            }
        }
        return out
    }

    // MARK: Limits

    /// "50", "30 mph", "none", "DE:urban", "walk" ... in km/h.
    static func parse(_ value: String?) -> Double? {
        guard let v = value?.lowercased().trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if v == "none" { return SpeedZone.unlimited }
        if v == "walk" || v.hasSuffix("living_street") { return 7 }
        if v == "signals" || v == "variable" { return 120 }
        if v.hasSuffix(":urban") { return 50 }
        if v.hasSuffix(":rural") { return 100 }
        if v.hasSuffix(":motorway") { return v.hasPrefix("de") ? SpeedZone.unlimited : 130 }
        let digits = v.drop { !$0.isNumber }.prefix { $0.isNumber }
        guard let n = Double(digits), n > 0, n < 250 else { return nil }
        return max(5, v.contains("mph") ? (n * 1.609344).rounded() : n)
    }

    static func limit(_ tags: [String: String], along forward: Bool, previous: Double?) -> Double? {
        if let v = parse(tags[forward ? "maxspeed:forward" : "maxspeed:backward"]) ?? parse(tags["maxspeed"])
            ?? parse(tags["maxspeed:type"]) ?? parse(tags["source:maxspeed"]) ?? parse(tags["zone:maxspeed"])
            ?? parse(tags["zone:traffic"]) { return v }
        switch tags["highway"] ?? "" {
        case "motorway": return 130
        case "motorway_link", "trunk_link": return 80
        case "trunk": return 100
        case "living_street": return 7
        case "residential": return min(previous ?? 50, 50)
        case "service": return 20
        default: return (previous ?? 50) <= 50 ? 50 : 80
        }
    }

    private struct Segment {
        let a: Coordinate, b: Coordinate
        let bearing: Double
        let way: Int
    }

    /// Adds speed zones (and red lights) to a plan. `chance` is the share of red lights.
    public static func apply(_ responses: [Data], to plan: RoutePlan, signals: Bool, seed: UInt64,
                             chance: Double = 0.25) throws -> RoutePlan {
        var ways: [[String: String]] = []
        var seenWays = Set<Int64>(), seenNodes = Set<Int64>()
        var lights: [(id: Int64, at: Coordinate)] = []
        var grid: [Int64: [Segment]] = [:]
        // About 220 m; neighbours are searched too.
        func cell(_ c: Coordinate) -> (Int64, Int64) { (Int64((c.latitude / 0.002).rounded(.down)), Int64((c.longitude / 0.002).rounded(.down))) }
        func key(_ x: Int64, _ y: Int64) -> Int64 { x &* 4_000_003 &+ y }

        for json in responses {
            for e in try JSONDecoder().decode(RailRoute.Response.self, from: json).elements {
                if e.type == "node", let la = e.lat, let lo = e.lon, seenNodes.insert(e.id).inserted {
                    lights.append((e.id, Coordinate(latitude: la, longitude: lo)))
                } else if e.type == "way", let g = e.geometry, seenWays.insert(e.id).inserted {
                    let points = Polyline(g.compactMap { $0?.coordinate }).resampled(spacing: 50).points
                    guard points.count >= 2 else { continue }
                    ways.append(e.tags ?? [:])
                    for (a, b) in zip(points, points.dropFirst()) {
                        let (x, y) = cell(a)
                        grid[key(x, y), default: []].append(Segment(a: a, b: b, bearing: Geo.bearing(a, b), way: ways.count - 1))
                    }
                }
            }
        }

        // Which road is the route on, every 15 m?
        let path = plan.path
        var samples: [(s: Double, kmh: Double?)] = []
        var current: Double?, lastWay = -1
        for s in stride(from: 0, through: path.length, by: 15) {
            let p = path.coordinate(at: s), course = path.course(at: s)
            let (x, y) = cell(p)
            var best: (cost: Double, segment: Segment, forward: Bool)?
            for dx in Int64(-1)...1 {
                for dy in Int64(-1)...1 {
                    for seg in grid[key(x + dx, y + dy)] ?? [] {
                        let e = Geo.enu(seg.b, origin: seg.a), q = Geo.enu(p, origin: seg.a)
                        let len2 = max(e.x * e.x + e.y * e.y, 1e-9)
                        let t = min(1, max(0, (q.x * e.x + q.y * e.y) / len2))
                        let off = hypot(q.x - t * e.x, q.y - t * e.y)
                        guard off < 22 else { continue }
                        var turn = abs(course - seg.bearing).truncatingRemainder(dividingBy: 360)
                        if turn > 180 { turn = 360 - turn }
                        let forward = turn <= 90
                        let angle = forward ? turn : 180 - turn
                        let tags = ways[seg.way]
                        let oneway = tags["oneway"] == "yes" || tags["highway"] == "motorway"
                        guard angle < 40, forward || !oneway else { continue }
                        var cost = off + angle * 0.25
                        if seg.way == lastWay { cost -= 3 } // stay on the road
                        if tags["highway"] == "service" { cost += 8 }
                        if best == nil || cost < best!.cost { best = (cost, seg, forward) }
                    }
                }
            }
            if let best {
                current = limit(ways[best.segment.way], along: best.forward, previous: current)
                lastWay = best.segment.way
            }
            samples.append((s, current))
        }
        guard let known = samples.first(where: { $0.kmh != nil })?.kmh else { return plan }

        var zones: [SpeedZone] = []
        for sample in samples {
            let kmh = sample.kmh ?? known
            if zones.last?.kmh != kmh { zones.append(SpeedZone(start: sample.s, kmh: kmh)) }
        }
        // Crossing roads and mapping gaps leave tiny zones; keep the limit before them.
        var clean: [SpeedZone] = []
        for (i, z) in zones.enumerated() {
            let end = i + 1 < zones.count ? zones[i + 1].start : path.length
            if end - z.start < 50 && !clean.isEmpty { continue }
            if clean.last?.kmh == z.kmh { continue }
            clean.append(z)
        }

        var stops = plan.stops
        if signals {
            var red: [Double] = []
            for light in lights.map({ (id: $0.id, hit: path.project($0.at)) }).filter({ $0.hit.offset < 15 })
                .sorted(by: { $0.hit.s < $1.hit.s }) {
                let s = light.hit.s - 4
                // One junction has several signal nodes.
                guard s > 40, s < path.length - 40, s - (red.last ?? -1000) > 300 else { continue }
                var h = UInt64(bitPattern: light.id) ^ seed
                h = (h ^ (h >> 30)) &* 0xbf58476d1ce4e5b9
                h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
                h ^= h >> 31
                guard Double(h % 1000) / 1000 < chance else { continue }
                red.append(s)
                stops.append(RouteStop(id: 10_000 + red.count, name: "Ampel", coordinate: path.coordinate(at: s), distance: s,
                                       dwell: 8 + Double((h >> 20) % 25), signal: true))
            }
        }
        var out = RoutePlan(name: plan.name, mode: plan.mode, path: path, stops: stops,
                            startName: plan.startName, endName: plan.endName)
        out.speedZones = clean
        out.timetable = plan.timetable
        return out
    }

    // MARK: Download

    public static func add(to plan: RoutePlan, signals: Bool, endpoints: [URL] = RailRoute.defaultEndpoints,
                           session: URLSession = .shared) async throws -> RoutePlan {
        guard plan.path.length <= maxLength else { throw RailRoute.RailError.network("Route zu lang für Tempolimits") }
        let answers = try await collect(queries(for: plan.path)) { try await download($0, endpoints: endpoints, session: session) }
        return try apply(answers, to: plan, signals: signals, seed: UInt64.random(in: 0 ... .max))
    }

    /// Fetches all pieces, each a second time if needed. A missing piece only costs its own
    /// stretch: there the limit before it stays. With most of them missing it is an error.
    static func collect(_ queries: [String], pause: Double = 2, _ fetch: @escaping @Sendable (String) async throws -> Data) async throws -> [Data] {
        var answers: [Data] = []
        var open = queries
        var last: Error = RailRoute.RailError.network("kein Server")
        for attempt in 0..<2 where !open.isEmpty {
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            var failed: [String] = []
            // The public servers allow two requests at a time.
            for start in stride(from: 0, to: open.count, by: 2) {
                await withTaskGroup(of: (String, Result<Data, Error>).self) { group in
                    for q in open[start..<min(open.count, start + 2)] {
                        group.addTask {
                            do { return (q, .success(try await fetch(q))) } catch { return (q, .failure(error)) }
                        }
                    }
                    for await (q, result) in group {
                        switch result {
                        case .success(let data): answers.append(data)
                        case .failure(let error):
                            last = error
                            failed.append(q)
                        }
                    }
                }
                try Task.checkCancellation()
                // Nothing at all gets through: do not go on for minutes.
                if answers.isEmpty && start >= 2 { throw last }
            }
            open = failed
        }
        guard open.count * 3 <= queries.count else { throw last }
        return answers
    }

    static func download(_ query: String, endpoints: [URL], session: URLSession) async throws -> Data {
        var last: Error = RailRoute.RailError.network("kein Server")
        for url in endpoints {
            try Task.checkCancellation()
            var req = URLRequest(url: url, timeoutInterval: 45)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("RouteSim/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            req.httpBody = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")).utf8)
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                    last = RailRoute.RailError.network("HTTP \(http.statusCode)")
                    continue
                }
                // A server under load answers with a web page instead of data.
                guard (try? JSONDecoder().decode(RailRoute.Response.self, from: data)) != nil else {
                    last = RailRoute.RailError.network("Server überlastet")
                    continue
                }
                return data
            } catch {
                last = error
            }
        }
        throw last
    }
}
