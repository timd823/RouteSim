import Foundation

public enum EndBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Stay at the destination (location remains set).
    case stay
    /// Drive back the same way, forever.
    case reverse
    /// Jump back to the start and go again.
    case loop

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .stay: return "Am Ziel bleiben"
        case .reverse: return "Hin und zurück"
        case .loop: return "Von vorne"
        }
    }
}

public enum MotionPhase: String, Sendable, Equatable {
    case accelerating, cruising, braking, dwelling, stoppedByUser, finished
}

/// One update from the simulator.
public struct MotionSample: Sendable, Equatable {
    public var coordinate: Coordinate
    /// m/s
    public var speed: Double
    /// degrees, 0 = north
    public var course: Double
    public var distanceTravelled: Double
    public var distanceRemaining: Double
    public var phase: MotionPhase
    public var nextStop: RouteStop?
    /// Seconds left standing at the current stop.
    public var dwellRemaining: Double
    public var lap: Int

    public var speedKmh: Double { speed * 3.6 }
}

/// Steps a vehicle along a route in real time. Not thread-safe; drive it from one queue.
///
/// Speed rules each step:
/// - accelerate up to min(cruise, envelope) with the profile's acceleration,
/// - brake with the profile's deceleration when the envelope (curve or stop ahead) or
///   the user's brake asks for it,
/// - at a stop: come to 0, wait `dwell`, then accelerate again.
public final class MotionSimulator {
    public private(set) var plan: RoutePlan
    public private(set) var profile: MotionProfile
    public var endBehavior: EndBehavior
    /// While true the vehicle brakes to 0 and stays there.
    public var userBrake = false

    private var path: Polyline
    private var stops: [RouteStop]
    private var envelope: SpeedEnvelope
    private var s = 0.0
    private var v = 0.0
    private var nextStopIndex = 0
    private var dwellLeft = 0.0
    private var clock = 0.0
    private var forward = true
    private var lap = 0
    private var finished = false
    private var lastPhase: MotionPhase = .accelerating
    private let originalPlan: RoutePlan

    public init(plan: RoutePlan, profile: MotionProfile, endBehavior: EndBehavior = .stay) {
        self.originalPlan = plan
        self.plan = plan
        self.profile = profile.sanitized
        self.endBehavior = endBehavior
        (path, stops, envelope) = Self.prepare(plan: plan, profile: profile.sanitized, endBehavior: endBehavior)
    }

    private static func prepare(plan: RoutePlan, profile: MotionProfile, endBehavior: EndBehavior)
        -> (Polyline, [RouteStop], SpeedEnvelope) {
        let path = plan.path.resampled(spacing: profile.spacing)
        let snapped: [RouteStop] = plan.stops.map { stop in
            var st = stop
            let idx = SpeedEnvelope.nearestIndex(in: path, to: stop.distance * (path.length / max(plan.path.length, 1e-9)))
            st.distance = path.cumulative.isEmpty ? 0 : path.cumulative[idx]
            return st
        }.filter { $0.distance > 0 && $0.distance < path.length }
        // Curves only. Stops (and the route end) are braked for analytically in step(),
        // so a stop that was just left can never hold the vehicle at 0.
        let env = SpeedEnvelope(path: path, stops: [], profile: profile, stopAtEnd: false)
        return (path, snapped, env)
    }

    /// Final approach speed to a stop in m/s.
    static let creepSpeed = 0.3

    /// Smaller changes (m/s²) are natural variation and still count as cruising.
    static let steadyAcceleration = 0.1

    public var currentSpeed: Double { v }
    public var isFinished: Bool { finished }
    public var routeLength: Double { path.length }

    /// Points of the route between two distances, in the current driving direction.
    func routeAhead(from a: Double, to b: Double) -> [Coordinate] { path.slice(from: a, to: b).points }

    /// Changes speed/profile while moving; the envelope is rebuilt when braking values change.
    public func update(profile newProfile: MotionProfile) {
        let p = newProfile.sanitized
        let needsRebuild = p.deceleration != profile.deceleration
            || p.lateralAcceleration != profile.lateralAcceleration
            || p.curveWindow != profile.curveWindow
            || p.minCurveKmh != profile.minCurveKmh
            || p.spacing != profile.spacing
        profile = p
        if needsRebuild {
            let fraction = path.length > 0 ? s / path.length : 0
            (path, stops, envelope) = Self.prepare(plan: plan, profile: p, endBehavior: endBehavior)
            s = fraction * path.length
            nextStopIndex = stops.firstIndex { $0.distance > s + 0.5 } ?? stops.count
        }
    }

    /// Jumps to a fraction (0...1) of the route, standing still.
    public func seek(fraction: Double) {
        s = min(max(0, fraction), 1) * path.length
        v = 0
        dwellLeft = 0
        finished = false
        nextStopIndex = stops.firstIndex { $0.distance > s + 0.5 } ?? stops.count
    }

    private func cruiseNow() -> Double {
        let base = profile.cruise
        guard profile.speedVariation > 0 else { return base }
        // Smooth, deterministic wobble so the speed looks human, not robotic.
        let w = 0.6 * sin(clock / 23.0) + 0.4 * sin(clock / 7.3 + 1.3)
        return max(0.3, base * (1 + profile.speedVariation * w))
    }

    public func currentSample() -> MotionSample {
        let next = nextStopIndex < stops.count ? stops[nextStopIndex] : nil
        let phase: MotionPhase = finished ? .finished : lastPhase
        return MotionSample(
            coordinate: path.points.isEmpty ? Coordinate(latitude: 0, longitude: 0) : path.coordinate(at: s),
            speed: v,
            course: path.course(at: s),
            distanceTravelled: s,
            distanceRemaining: max(0, path.length - s),
            phase: phase,
            nextStop: next,
            dwellRemaining: dwellLeft,
            lap: lap
        )
    }

    /// Advances time by dt seconds and returns the new state.
    @discardableResult
    public func step(_ rawDt: Double) -> MotionSample {
        let dt = min(max(rawDt.isFinite ? rawDt : 0, 0), 5)
        clock += dt
        guard path.points.count >= 2, dt > 0, !finished else { return currentSample() }

        if dwellLeft > 0 {
            dwellLeft = max(0, dwellLeft - dt)
            v = 0
            lastPhase = .dwelling
            if dwellLeft == 0 { lastPhase = .accelerating }
            return currentSample()
        }

        let nextStop = nextStopIndex < stops.count ? stops[nextStopIndex].distance : path.length
        let toStop = nextStop - s

        // Fastest speed from which the next stop can still be reached with normal braking.
        let stopLimit = sqrt(2 * profile.deceleration * max(0, toStop - 0.5 * v * dt))
        var target = min(cruiseNow(), envelope.allowed(at: min(path.length, s + v * dt)), stopLimit)
        if userBrake { target = 0 }

        var newV: Double
        if v < target {
            newV = min(target, v + profile.acceleration * dt)
        } else {
            // Braking a little harder than the envelope assumes absorbs step-size error.
            newV = max(target, v - profile.deceleration * 1.4 * dt)
        }
        // Never stall short of a stop as the braking curve approaches 0: keep creeping
        // at a walking-pace floor (only if already that fast, so it never jerks).
        if !userBrake && toStop > 0 {
            newV = max(newV, min(v, Self.creepSpeed))
        }

        var ds = 0.5 * (v + newV) * dt
        if ds >= toStop || toStop - ds < 0.25 {
            // Arrive exactly at the stop.
            ds = max(0, toStop)
            s = nextStop
            v = 0
            arrive()
            return currentSample()
        }

        s += ds
        let previous = v
        v = newV
        if userBrake && v == 0 {
            lastPhase = .stoppedByUser
        } else if v > previous + Self.steadyAcceleration * dt {
            lastPhase = .accelerating
        } else if v < previous - Self.steadyAcceleration * dt {
            lastPhase = .braking
        } else {
            lastPhase = v > 0 ? .cruising : lastPhase
        }
        return currentSample()
    }

    private func arrive() {
        if nextStopIndex < stops.count {
            let stop = stops[nextStopIndex]
            nextStopIndex += 1
            dwellLeft = stop.dwell ?? profile.stopDwell
            // Even with no dwell the speed visibly touches 0 for a moment.
            if dwellLeft <= 0 { dwellLeft = 1 }
            lastPhase = .dwelling
            return
        }
        // End of route.
        switch endBehavior {
        case .stay:
            finished = true
            lastPhase = .finished
        case .reverse:
            forward.toggle()
            plan = forward ? originalPlan : originalPlan.reversed()
            (path, stops, envelope) = Self.prepare(plan: plan, profile: profile, endBehavior: endBehavior)
            restartLap()
        case .loop:
            restartLap()
        }
    }

    private func restartLap() {
        lap += 1
        s = 0
        v = 0
        nextStopIndex = 0
        dwellLeft = max(1, profile.stopDwell)
        lastPhase = .dwelling
    }

    /// Simulates the whole route offline with step dt; for previews, ETA and GPX export.
    public static func simulate(plan: RoutePlan, profile: MotionProfile, dt: Double = 1,
                                maxSeconds: Double = 7 * 24 * 3600) -> [(t: Double, sample: MotionSample)] {
        let sim = MotionSimulator(plan: plan, profile: profile, endBehavior: .stay)
        var out: [(Double, MotionSample)] = [(0, sim.currentSample())]
        var t = 0.0
        while !sim.isFinished && t < maxSeconds {
            t += dt
            out.append((t, sim.step(dt)))
        }
        return out
    }
}
