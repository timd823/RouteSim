import Foundation

/// How long the rest of a drive takes, from a run simulated in advance.
public struct TravelTimes: Sendable {
    private var distance: [Double] = []
    private var time: [Double] = []

    public var total: Double { time.last ?? 0 }

    public init(plan: RoutePlan, profile: MotionProfile) {
        let steady = { () -> MotionProfile in var p = profile; p.speedVariation = 0; return p }()
        for (t, x) in MotionSimulator.simulate(plan: plan, profile: steady, dt: min(5, max(2, plan.length / steady.cruise / 50_000)),
                                                maxSeconds: 30 * 24 * 3600) {
            distance.append(x.distanceTravelled)
            time.append(t)
        }
    }

    /// Seconds from `a` until arriving at `b`. Standing at a stop counts as having waited already.
    public func seconds(from a: Double, to b: Double) -> Double {
        guard distance.count > 1, b > a else { return 0 }
        return max(0, arrival(at: b) - departure(from: a))
    }

    public func remaining(from s: Double) -> Double {
        guard distance.count > 1 else { return 0 }
        return max(0, total - departure(from: s))
    }

    /// First time the distance is reached.
    private func arrival(at s: Double) -> Double {
        let i = index { distance[$0] >= s - 0.5 }
        return i < time.count ? time[i] : total
    }

    /// Last time the vehicle was not beyond the distance.
    private func departure(from s: Double) -> Double {
        let i = index { distance[$0] > s + 0.5 } // first beyond
        guard i > 0 else { return 0 }
        guard i < time.count else { return total }
        let (d0, d1) = (distance[i - 1], distance[i])
        let f = d1 > d0 ? min(1, max(0, (s - d0) / (d1 - d0))) : 0
        return time[i - 1] + (time[i] - time[i - 1]) * f
    }

    private func index(where ok: (Int) -> Bool) -> Int {
        var lo = 0, hi = distance.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ok(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
