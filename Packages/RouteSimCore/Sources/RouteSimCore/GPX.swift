import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum GPX {
    /// Writes a timed track (one point per sample) that Xcode, pymobiledevice3 and
    /// most location tools can replay with the same speed profile.
    public static func export(plan: RoutePlan, profile: MotionProfile, start: Date = Date(),
                              interval: Double = 1) -> String {
        let samples = MotionSimulator.simulate(plan: plan, profile: profile, dt: interval)
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RouteSim" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(plan.name))</name></metadata>

        """
        for stop in plan.stops {
            out += "  <wpt lat=\"\(f(stop.coordinate.latitude))\" lon=\"\(f(stop.coordinate.longitude))\"><name>\(escape(stop.name))</name></wpt>\n"
        }
        out += "  <trk><name>\(escape(plan.name))</name><trkseg>\n"
        for (t, s) in samples {
            let time = fmt.string(from: start.addingTimeInterval(t))
            out += "    <trkpt lat=\"\(f(s.coordinate.latitude))\" lon=\"\(f(s.coordinate.longitude))\"><time>\(time)</time></trkpt>\n"
        }
        out += "  </trkseg></trk>\n</gpx>\n"
        return out
    }

    private static func f(_ d: Double) -> String { String(format: "%.7f", d) }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public struct Parsed: Sendable {
        public var name: String?
        public var points: [Coordinate]
        public var waypoints: [(name: String, coordinate: Coordinate)]
    }

    public enum ParseError: Error, LocalizedError {
        case invalid(String)
        case empty
        public var errorDescription: String? {
            switch self {
            case .invalid(let m): return "GPX konnte nicht gelesen werden: \(m)"
            case .empty: return "Die GPX-Datei enthält keine Punkte."
            }
        }
    }

    /// Reads track points, else route points, else waypoints.
    public static func parse(_ data: Data) throws -> Parsed {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ParseError.invalid(parser.parserError?.localizedDescription ?? "XML")
        }
        let pts = !delegate.trk.isEmpty ? delegate.trk : (!delegate.rte.isEmpty ? delegate.rte : delegate.wpt.map { $0.1 })
        guard pts.count >= 1 else { throw ParseError.empty }
        return Parsed(name: delegate.name, points: pts, waypoints: delegate.wpt.map { (name: $0.0, coordinate: $0.1) })
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var trk: [Coordinate] = []
        var rte: [Coordinate] = []
        var wpt: [(String, Coordinate)] = []
        var name: String?
        private var stack: [String] = []
        private var text = ""
        private var pendingWpt: Coordinate?
        private var pendingWptName = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let el = elementName.lowercased()
            stack.append(el)
            text = ""
            guard ["trkpt", "rtept", "wpt"].contains(el),
                  let lat = attributes["lat"].flatMap(Double.init),
                  let lon = attributes["lon"].flatMap(Double.init) else { return }
            let c = Coordinate(latitude: lat, longitude: lon)
            guard c.isValid else { return }
            switch el {
            case "trkpt": trk.append(c)
            case "rtept": rte.append(c)
            default:
                pendingWpt = c
                pendingWptName = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let el = elementName.lowercased()
            if el == "name" {
                let parent = stack.count >= 2 ? stack[stack.count - 2] : ""
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if parent == "wpt" { pendingWptName = value }
                else if name == nil, ["metadata", "trk", "rte", "gpx"].contains(parent), !value.isEmpty { name = value }
            }
            if el == "wpt", let c = pendingWpt {
                wpt.append((pendingWptName.isEmpty ? "Wegpunkt \(wpt.count + 1)" : pendingWptName, c))
                pendingWpt = nil
            }
            if !stack.isEmpty { stack.removeLast() }
        }
    }
}
