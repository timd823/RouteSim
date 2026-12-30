import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finds real train lines between two places using OpenStreetMap route relations
/// (via the Overpass API) and turns them into a RoutePlan with every stop.
public enum RailRoute {
    public static let defaultEndpoints = [
        URL(string: "https://overpass-api.de/api/interpreter")!,
        URL(string: "https://overpass.private.coffee/api/interpreter")!,
        URL(string: "https://maps.mail.ru/osm/tools/overpass/api/interpreter")!,
    ]

    public static let routeTypes = "train|light_rail|subway|tram|monorail"

    /// Overpass QL: route relations that have a stop near `from` and a stop near `to`.
    public static func query(from: Coordinate, to: Coordinate, radius: Int = 700) -> String {
        func around(_ c: Coordinate) -> String {
            "around:\(radius),\(String(format: "%.6f", c.latitude)),\(String(format: "%.6f", c.longitude))"
        }
        return """
        [out:json][timeout:120];
        (
          node(\(around(from)))[railway~"^(stop|station|halt|tram_stop)$"];
          node(\(around(from)))[public_transport~"^(stop_position|platform|station)$"];
        )->.sa;
        (
          node(\(around(to)))[railway~"^(stop|station|halt|tram_stop)$"];
          node(\(around(to)))[public_transport~"^(stop_position|platform|station)$"];
        )->.sb;
        rel(bn.sa)[type=route][route~"^(\(routeTypes))$"]->.ra;
        rel(bn.sb)[type=route][route~"^(\(routeTypes))$"]->.rb;
        rel.ra.rb->.routes;
        .routes out geom;
        node(r.routes)->.members;
        .members out body;
        """
    }

    // MARK: - Overpass JSON

    struct Response: Decodable {
        let elements: [Element]
    }

    struct LatLon: Decodable {
        let lat: Double
        let lon: Double
        var coordinate: Coordinate { Coordinate(latitude: lat, longitude: lon) }
    }

    struct Member: Decodable {
        let type: String
        let ref: Int64
        let role: String?
        let lat: Double?
        let lon: Double?
        let geometry: [LatLon?]?
    }

    struct Element: Decodable {
        let type: String
        let id: Int64
        let lat: Double?
        let lon: Double?
        let tags: [String: String]?
        let members: [Member]?
        /// Only for ways.
        let geometry: [LatLon?]?
    }

    /// One train line found between the two places.
    public struct Candidate: Identifiable, Sendable {
        public let id: Int64
        public let title: String
        public let subtitle: String
        public let routeType: String
        public let plan: RoutePlan
        /// Lower is better.
        public let score: Double
        public let gapCount: Int
    }

    public enum RailError: Error, LocalizedError, Equatable {
        case noRoutes
        case badResponse(String)
        case network(String)

        public var errorDescription: String? {
            switch self {
            case .noRoutes:
                return "Keine Zugverbindung zwischen den beiden Orten gefunden. Wähle Orte näher an einem Bahnhof."
            case .badResponse(let m): return "Unerwartete Antwort von OpenStreetMap: \(m)"
            case .network(let m): return "OpenStreetMap nicht erreichbar: \(m)"
            }
        }
    }

    /// Parses an Overpass response and builds plans from `from` to `to`, best first.
    public static func candidates(from json: Data, from: Coordinate, to: Coordinate,
                                  maxStopDistance: Double = 1500) throws -> [Candidate] {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: json)
        } catch {
            throw RailError.badResponse(String(describing: error).prefix(200).description)
        }
        var nodeTags: [Int64: [String: String]] = [:]
        var nodePos: [Int64: Coordinate] = [:]
        for el in response.elements where el.type == "node" {
            if let t = el.tags { nodeTags[el.id] = t }
            if let la = el.lat, let lo = el.lon { nodePos[el.id] = Coordinate(latitude: la, longitude: lo) }
        }

        var result: [Candidate] = []
        for rel in response.elements where rel.type == "relation" {
            guard let members = rel.members else { continue }
            if let c = buildCandidate(relation: rel, members: members, nodeTags: nodeTags, nodePos: nodePos,
                                      from: from, to: to, maxStopDistance: maxStopDistance) {
                result.append(c)
            }
        }
        // Several relations often describe the same line; keep the best per title+direction.
        var seen = Set<String>()
        result.sort { $0.score < $1.score }
        result = result.filter { seen.insert("\($0.title)|\($0.subtitle)").inserted }
        if result.isEmpty { throw RailError.noRoutes }
        return result
    }

    static func isStopRole(_ role: String) -> Bool {
        role == "stop" || role.hasPrefix("stop_") || role == "station"
    }

    static func isPlatformRole(_ role: String) -> Bool {
        role == "platform" || role.hasPrefix("platform_")
    }

    /// Joins way geometries in relation order, flipping ways so ends meet.
    static func assemble(ways: [[Coordinate]]) -> (points: [Coordinate], gaps: Int) {
        let ways = ways.filter { $0.count >= 2 }
        guard var chain = ways.first else { return ([], 0) }
        var gaps = 0
        let tol = 3.0 // metres; shared nodes have identical coordinates
        func near(_ a: Coordinate, _ b: Coordinate) -> Bool { Geo.distance(a, b) <= tol }

        for (k, way) in ways.dropFirst().enumerated() {
            let wFirst = way.first!, wLast = way.last!
            let cLast = chain.last!, cFirst = chain.first!
            if near(cLast, wFirst) {
                chain.append(contentsOf: way.dropFirst())
            } else if near(cLast, wLast) {
                chain.append(contentsOf: way.reversed().dropFirst())
            } else if k == 0 && near(cFirst, wFirst) {
                chain.reverse()
                chain.append(contentsOf: way.dropFirst())
            } else if k == 0 && near(cFirst, wLast) {
                chain.reverse()
                chain.append(contentsOf: way.reversed().dropFirst())
            } else {
                // Not connected: continue from whichever end of the way is closer.
                gaps += 1
                if Geo.distance(cLast, wFirst) <= Geo.distance(cLast, wLast) {
                    chain.append(contentsOf: way)
                } else {
                    chain.append(contentsOf: way.reversed())
                }
            }
        }
        return (chain, gaps)
    }

    static func buildCandidate(relation rel: Element, members: [Member], nodeTags: [Int64: [String: String]],
                               nodePos: [Int64: Coordinate], from: Coordinate, to: Coordinate,
                               maxStopDistance: Double) -> Candidate? {
        let tags = rel.tags ?? [:]
        var ways: [[Coordinate]] = []
        struct RawStop { let ref: Int64; let coordinate: Coordinate; let name: String }
        var stopNodes: [RawStop] = []
        var platformNodes: [RawStop] = []

        for m in members {
            let role = m.role ?? ""
            if m.type == "way" {
                guard !isPlatformRole(role), let g = m.geometry else { continue }
                ways.append(g.compactMap { $0?.coordinate })
            } else if m.type == "node" {
                guard let c = nodePos[m.ref] ?? zip2(m.lat, m.lon) else { continue }
                let t = nodeTags[m.ref] ?? [:]
                let name = t["name"] ?? t["official_name"] ?? t["ref_name"] ?? ""
                if isStopRole(role) {
                    stopNodes.append(RawStop(ref: m.ref, coordinate: c, name: name))
                } else if isPlatformRole(role) {
                    platformNodes.append(RawStop(ref: m.ref, coordinate: c, name: name))
                }
            }
        }

        let (points, gaps) = assemble(ways: ways)
        let line = Polyline(points)
        guard line.points.count >= 2, line.length > 100 else { return nil }
        // Tolerate small mapping gaps; a line with big holes would jump around.
        if gaps > max(3, ways.count / 10) { return nil }

        // Use stop positions; fall back to platforms if the relation has none.
        var raw = stopNodes.isEmpty ? platformNodes : stopNodes
        // Fill missing stop names from the nearest named platform.
        raw = raw.map { st in
            guard st.name.isEmpty else { return st }
            let named = (platformNodes + stopNodes).filter { !$0.name.isEmpty }
            if let best = named.min(by: { Geo.distance($0.coordinate, st.coordinate) < Geo.distance($1.coordinate, st.coordinate) }),
               Geo.distance(best.coordinate, st.coordinate) < 400 {
                return RawStop(ref: st.ref, coordinate: st.coordinate, name: best.name)
            }
            return st
        }
        guard raw.count >= 2 else { return nil }

        // Project stops on the line in order (monotonic, so loops work).
        struct Placed { let stop: RawStop; let s: Double; let offset: Double }
        var placed: [Placed] = []
        var minS = 0.0
        for st in raw {
            var p = line.project(st.coordinate, from: minS)
            if p.offset > 300 {
                // Stop listed out of order; try the whole line.
                let any = line.project(st.coordinate, from: 0)
                if any.offset < p.offset { p = any }
            }
            guard p.offset < 300 else { continue }
            placed.append(Placed(stop: st, s: p.s, offset: p.offset))
            minS = max(minS, p.s)
        }
        placed.sort { $0.s < $1.s }
        // Merge duplicates (stop + platform of the same station).
        var merged: [Placed] = []
        for p in placed {
            if let last = merged.last, p.s - last.s < 150 {
                if last.stop.name.isEmpty && !p.stop.name.isEmpty { merged[merged.count - 1] = p }
                continue
            }
            merged.append(p)
        }
        guard merged.count >= 2 else { return nil }

        // Board at the stop closest to `from`, leave at the stop closest to `to`, in travel direction.
        var best: (a: Int, b: Int, cost: Double)?
        for i in merged.indices {
            let da = Geo.distance(merged[i].stop.coordinate, from)
            guard da <= maxStopDistance else { continue }
            for j in merged.indices where j > i {
                let db = Geo.distance(merged[j].stop.coordinate, to)
                guard db <= maxStopDistance else { continue }
                let cost = da + db
                if best == nil || cost < best!.cost { best = (i, j, cost) }
            }
        }
        guard let pick = best else { return nil }

        let a = merged[pick.a], b = merged[pick.b]
        let slice = line.slice(from: a.s, to: b.s)
        guard slice.length > 50 else { return nil }
        var stops: [RouteStop] = []
        for k in (pick.a + 1)..<pick.b {
            let p = merged[k]
            let name = p.stop.name.isEmpty ? "Halt \(stops.count + 1)" : p.stop.name
            stops.append(RouteStop(id: stops.count, name: name, coordinate: p.stop.coordinate, distance: p.s - a.s))
        }

        let routeType = tags["route"] ?? "train"
        let lineName = [tags["ref"], tags["name"]].compactMap { $0 }.first ?? "Zug"
        let startName = a.stop.name.isEmpty ? "Start" : a.stop.name
        let endName = b.stop.name.isEmpty ? "Ziel" : b.stop.name
        let title = tags["ref"].map { ref in "\(ref)" + (tags["operator"].map { " · \($0)" } ?? "") } ?? lineName
        let subtitle = "\(startName) → \(endName) · \(haltText(stops.count)) · \(String(format: "%.1f", slice.length / 1000)) km"

        // Prefer real trains, connected geometry and stops close to the chosen places.
        let typePenalty: Double = routeType == "train" ? 0 : (routeType == "light_rail" ? 150 : 300)
        let score = pick.cost + Double(gaps) * 500 + typePenalty

        let plan = RoutePlan(name: "\(lineName): \(startName) → \(endName)", mode: .train, path: slice,
                             stops: stops, startName: startName, endName: endName)
        return Candidate(id: rel.id, title: title, subtitle: subtitle, routeType: routeType,
                         plan: plan, score: score, gapCount: gaps)
    }

    static func haltText(_ n: Int) -> String { n == 1 ? "1 Zwischenhalt" : "\(n) Zwischenhalte" }

    private static func zip2(_ a: Double?, _ b: Double?) -> Coordinate? {
        guard let a, let b else { return nil }
        return Coordinate(latitude: a, longitude: b)
    }

    /// Downloads candidates, trying several Overpass servers.
    public static func search(from: Coordinate, to: Coordinate, radius: Int = 700,
                              endpoints: [URL] = defaultEndpoints,
                              session: URLSession = .shared) async throws -> [Candidate] {
        let body = "data=" + (query(from: from, to: to, radius: radius)
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        var lastError: Error = RailError.network("kein Server")
        for url in endpoints {
            var req = URLRequest(url: url, timeoutInterval: 150)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("RouteSim/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            req.httpBody = body.data(using: .utf8)
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                    lastError = RailError.network("HTTP \(http.statusCode) von \(url.host ?? "")")
                    continue
                }
                return try candidates(from: data, from: from, to: to,
                                      maxStopDistance: Double(radius) * 2)
            } catch let e as RailError where e == .noRoutes {
                throw e
            } catch {
                lastError = error
            }
        }
        if let e = lastError as? RailError { throw e }
        throw RailError.network(lastError.localizedDescription)
    }
}
