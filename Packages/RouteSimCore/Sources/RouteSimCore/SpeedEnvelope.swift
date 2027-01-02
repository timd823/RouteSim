import Foundation

/// The highest speed allowed at each point of a route so that the vehicle can
/// still slow down in time for every curve and stop ahead. Cruise speed is not
/// part of it, so the user can change speed while moving.
public struct SpeedEnvelope: Sendable {
    public let path: Polyline
    /// Allowed speed (m/s) at path.points[i].
    public let limit: [Double]
    /// Speed allowed by curvature alone at path.points[i].
    public let curveLimit: [Double]

    public init(path: Polyline, stops: [RouteStop], profile rawProfile: MotionProfile, stopAtEnd: Bool = true,
                zones: [SpeedZone] = []) {
        let profile = rawProfile.sanitized
        self.path = path
        let n = path.points.count
        guard n >= 2 else {
            limit = Array(repeating: 0, count: n)
            curveLimit = limit
            return
        }

        // 1. Curvature: circle through points about curveWindow/2 behind and ahead.
        let minCurve = profile.minCurveKmh / 3.6
        var curve = Array(repeating: Double.infinity, count: n)
        let half = profile.curveWindow / 2
        var back = 0, ahead = 0
        for i in 0..<n {
            let s = path.cumulative[i]
            while back < i && path.cumulative[back + 1] <= s - half { back += 1 }
            if ahead < i { ahead = i }
            while ahead < n - 1 && path.cumulative[ahead] < s + half { ahead += 1 }
            if back < i && ahead > i {
                let r = Geo.circumradius(path.points[back], path.points[i], path.points[ahead])
                if r.isFinite {
                    curve[i] = max(minCurve, sqrt(profile.lateralAcceleration * r))
                }
            }
        }
        // Spread each curve limit over the window so the whole bend is taken slowly.
        var spread = curve
        var j0 = 0
        for i in 0..<n where curve[i].isFinite {
            let s = path.cumulative[i]
            while j0 < n && path.cumulative[j0] < s - half { j0 += 1 }
            var j = j0
            while j < n && path.cumulative[j] <= s + half {
                spread[j] = min(spread[j], curve[i])
                j += 1
            }
        }
        curveLimit = spread

        // 2. Hard zeros at stops (snapped to nearest point) and at the end.
        var lim = spread
        if !zones.isEmpty {
            var z = 0
            for i in 0..<n {
                while z + 1 < zones.count && zones[z + 1].start <= path.cumulative[i] { z += 1 }
                lim[i] = min(lim[i], max(1.5, zones[z].kmh / 3.6))
            }
        }
        for stop in stops {
            let idx = Self.nearestIndex(in: path, to: stop.distance)
            lim[idx] = 0
        }
        if stopAtEnd { lim[n - 1] = 0 }

        // 3. Backward pass: v_i <= sqrt(v_{i+1}² + 2·b·d).
        let b = profile.deceleration
        for i in stride(from: n - 2, through: 0, by: -1) {
            let d = path.cumulative[i + 1] - path.cumulative[i]
            let reachable = sqrt(lim[i + 1] * lim[i + 1] + 2 * b * d)
            if reachable < lim[i] { lim[i] = reachable }
        }
        limit = lim
    }

    static func nearestIndex(in path: Polyline, to s: Double) -> Int {
        let i = path.segmentIndex(at: s)
        guard i + 1 < path.cumulative.count else { return i }
        return (s - path.cumulative[i]) <= (path.cumulative[i + 1] - s) ? i : i + 1
    }

    /// Allowed speed at distance s, interpolated in v² (exact for constant braking).
    public func allowed(at s: Double) -> Double {
        let n = limit.count
        guard n >= 2 else { return 0 }
        let i = path.segmentIndex(at: s)
        let a = limit[i], b = limit[i + 1]
        if !a.isFinite || !b.isFinite { return min(a, b) }
        let d = path.cumulative[i + 1] - path.cumulative[i]
        let t = d > 0 ? min(1, max(0, (s - path.cumulative[i]) / d)) : 0
        return sqrt(max(0, a * a + (b * b - a * a) * t))
    }
}
