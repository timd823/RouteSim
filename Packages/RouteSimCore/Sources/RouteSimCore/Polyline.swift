import Foundation

/// A path with cumulative distances, sampled evenly so curvature estimates are stable.
public struct Polyline: Sendable, Equatable {
    public let points: [Coordinate]
    /// cumulative[i] = distance from points[0] to points[i] in metres.
    public let cumulative: [Double]

    public var length: Double { cumulative.last ?? 0 }
    public var isEmpty: Bool { points.count < 2 }

    public init(_ raw: [Coordinate]) {
        // Drop invalid points and exact duplicates; they break bearings and curvature.
        var pts: [Coordinate] = []
        pts.reserveCapacity(raw.count)
        for p in raw where p.isValid {
            if let last = pts.last, Geo.distance(last, p) < 0.01 { continue }
            pts.append(p)
        }
        var cum: [Double] = []
        cum.reserveCapacity(pts.count)
        var total = 0.0
        for (i, p) in pts.enumerated() {
            if i > 0 { total += Geo.distance(pts[i - 1], p) }
            cum.append(total)
        }
        points = pts
        cumulative = cum
    }

    /// Returns a copy with points no further apart than `spacing` metres.
    public func resampled(spacing: Double) -> Polyline {
        guard points.count >= 2, spacing > 0 else { return self }
        var out: [Coordinate] = [points[0]]
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let d = cumulative[i] - cumulative[i - 1]
            let n = Int((d / spacing).rounded(.up))
            if n > 1 {
                for k in 1..<n { out.append(Geo.interpolate(a, b, Double(k) / Double(n))) }
            }
            out.append(b)
        }
        return Polyline(out)
    }

    /// Index of the segment containing distance s (segment i spans points i...i+1).
    func segmentIndex(at s: Double) -> Int {
        guard points.count >= 2 else { return 0 }
        if s <= 0 { return 0 }
        if s >= length { return points.count - 2 }
        var lo = 0, hi = cumulative.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulative[mid] <= s { lo = mid } else { hi = mid }
        }
        return lo
    }

    public func coordinate(at s: Double) -> Coordinate {
        guard let first = points.first else { return Coordinate(latitude: 0, longitude: 0) }
        guard points.count >= 2 else { return first }
        let i = segmentIndex(at: s)
        let d = cumulative[i + 1] - cumulative[i]
        let t = d > 0 ? min(1, max(0, (s - cumulative[i]) / d)) : 0
        return Geo.interpolate(points[i], points[i + 1], t)
    }

    /// Course in degrees at distance s.
    public func course(at s: Double) -> Double {
        guard points.count >= 2 else { return 0 }
        let i = segmentIndex(at: s)
        return Geo.bearing(points[i], points[i + 1])
    }

    /// Distance along the path of the point closest to `p`, searching only s >= minS.
    public func project(_ p: Coordinate, from minS: Double = 0) -> (s: Double, offset: Double) {
        guard points.count >= 2 else { return (0, points.first.map { Geo.distance($0, p) } ?? .infinity) }
        var best = (s: minS, offset: Double.infinity)
        let start = segmentIndex(at: minS)
        for i in start..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let pb = Geo.enu(b, origin: a), pp = Geo.enu(p, origin: a)
            let len2 = pb.x * pb.x + pb.y * pb.y
            var t = len2 > 0 ? (pp.x * pb.x + pp.y * pb.y) / len2 : 0
            t = min(1, max(0, t))
            let s = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            if s < minS { continue }
            let off = hypot(pp.x - t * pb.x, pp.y - t * pb.y)
            if off < best.offset { best = (s, off) }
        }
        return best
    }

    /// The part of the path between distances a and b (a < b).
    public func slice(from a: Double, to b: Double) -> Polyline {
        guard points.count >= 2, b > a else { return Polyline([coordinate(at: a)]) }
        var out = [coordinate(at: a)]
        for i in 0..<points.count where cumulative[i] > a && cumulative[i] < b {
            out.append(points[i])
        }
        out.append(coordinate(at: b))
        return Polyline(out)
    }

    /// Fewer points for drawing; stays within `tolerance` metres.
    public func simplified(tolerance: Double) -> [Coordinate] { RoadData.simplify(points, tolerance: tolerance) }

    public func reversed() -> Polyline { Polyline(points.reversed()) }
}

extension Polyline: Codable {
    /// `packed`: latitude and longitude as Int32 in units of 1e-7 degrees (1 cm). Routes have
    /// thousands of points and are saved often. `points` is how versions up to 1.2.0 saved them.
    private enum CodingKeys: String, CodingKey { case points, packed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let data = try c.decodeIfPresent(Data.self, forKey: .packed) {
            let bytes = [UInt8](data)
            func value(_ i: Int) -> Double {
                let bits = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[i * 4 + $1]) << (8 * $1) }
                return Double(Int32(bitPattern: bits)) / 1e7
            }
            self.init((0..<(bytes.count / 8)).map { Coordinate(latitude: value($0 * 2), longitude: value($0 * 2 + 1)) })
            return
        }
        self.init(try c.decode([Coordinate].self, forKey: .points))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(points.count * 8)
        for p in points {
            for v in [p.latitude, p.longitude] {
                let bits = UInt32(bitPattern: Int32((v * 1e7).rounded()))
                for k in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: bits >> (8 * k))) }
            }
        }
        try c.encode(Data(bytes), forKey: .packed)
    }
}
