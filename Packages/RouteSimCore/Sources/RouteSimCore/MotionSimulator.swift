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
    /// Speed limit here in km/h, if known.
    public var speedLimit: Double?
    /// Driving by timetable: planned arrival at the next station.
    public var plannedArrival: Date?
    /// Driving by timetable and standing: planned departure.
    public var plannedDeparture: Date?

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
    private var originalPlan: RoutePlan

    // Driving by timetable.
    private let now: () -> Date
    private var onTimetable = false
    private var departureAt: Date?
    private var segmentCruise: Double?
    private var segmentCap: Double?
    private var cruiseComputedAt = -Double.infinity
    /// Seconds the train will reach the next station after its planned time.
    public private(set) var delay = 0.0
    /// True while times from the timetable set the pace.
    public var followsTimetable: Bool { onTimetable }

    public init(plan: RoutePlan, profile: MotionProfile, endBehavior: EndBehavior = .stay,
                followTimetable: Bool = false, now: @escaping () -> Date = { Date() }) {
        self.now = now
        self.originalPlan = plan
        self.plan = plan
        self.profile = profile.sanitized
        self.endBehavior = endBehavior
        (path, stops, envelope) = Self.prepare(plan: plan, profile: profile.sanitized, endBehavior: endBehavior)
        if followTimetable { joinTimetable() }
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
        let env = SpeedEnvelope(path: path, stops: [], profile: profile, stopAtEnd: false,
                                zones: plan.speedZones ?? [])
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

    /// Takes over speed limits and red lights that arrived after the start.
    /// Returns false when the plan is not the same way or the first run is over.
    @discardableResult
    public func adopt(_ new: RoutePlan) -> Bool {
        guard lap == 0, !finished, new.path == originalPlan.path else { return false }
        originalPlan = new
        plan = new
        (path, stops, envelope) = Self.prepare(plan: new, profile: profile, endBehavior: endBehavior)
        // Too close to stop in time: drive past it.
        let reach = s + 1.3 * v * v / (2 * profile.deceleration) + 0.5
        nextStopIndex = stops.firstIndex { $0.distance > ($0.isSignal ? reach : s + 0.5) } ?? stops.count
        return true
    }

    /// Goes on without the timetable, a waiting train leaves at once.
    public func leaveTimetable() {
        guard onTimetable else { return }
        onTimetable = false
        delay = 0
        if departureAt != nil {
            departureAt = nil
            dwellLeft = min(dwellLeft, 1)
        }
    }

    /// Driving back to the start ("Hin und zurück").
    public var isReturning: Bool { !forward }

    /// Jumps to a fraction (0...1) of the route, standing still. `returning` means the
    /// fraction counts on the way back. With `keepTimetable` a train goes on from there as a
    /// late one, or waits for its departure.
    public func seek(fraction: Double, returning: Bool = false, keepTimetable: Bool = false) {
        if returning != isReturning {
            forward = !returning
            plan = forward ? originalPlan : originalPlan.reversed()
            (path, stops, envelope) = Self.prepare(plan: plan, profile: profile, endBehavior: endBehavior)
            lap = max(lap, returning ? 1 : 0)
        }
        onTimetable = onTimetable && keepTimetable && !returning
        departureAt = nil
        segmentCap = nil
        segmentCruise = nil
        cruiseComputedAt = -.infinity
        s = min(max(0, fraction), 1) * path.length
        v = 0
        dwellLeft = 0
        finished = false
        nextStopIndex = stops.firstIndex { $0.distance > s + 0.5 } ?? stops.count
        if onTimetable {
            var departure = s < 1 ? plan.timetable?.departure : nil
            if let i = stops.firstIndex(where: { abs($0.distance - s) <= profile.spacing }), stops[i].departure.map({ $0 > now() }) == true {
                s = stops[i].distance
                nextStopIndex = i + 1
                departure = stops[i].departure
            }
            if let departure, departure > now() { wait(until: departure) }
        }
    }

    private func cruiseNow() -> Double {
        let base = (onTimetable ? segmentCruise : nil) ?? profile.cruise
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
            lap: lap,
            speedLimit: plan.speedLimit(at: s),
            plannedArrival: onTimetable ? (next?.arrival ?? (next == nil ? plan.timetable?.arrival : nil)) : nil,
            plannedDeparture: onTimetable && dwellLeft > 0 ? departureAt : nil
        )
    }

    /// Advances time by dt seconds and returns the new state.
    @discardableResult
    public func step(_ rawDt: Double) -> MotionSample {
        let dt = min(max(rawDt.isFinite ? rawDt : 0, 0), 5)
        clock += dt
        guard path.points.count >= 2, dt > 0, !finished else { return currentSample() }

        if dwellLeft > 0 {
            // The clock decides, so a dropped connection does not make the train late.
            if let departureAt { dwellLeft = max(0, departureAt.timeIntervalSince(now())) } else { dwellLeft = max(0, dwellLeft - dt) }
            v = 0
            lastPhase = .dwelling
            if dwellLeft == 0 {
                lastPhase = .accelerating
                departureAt = nil
                segmentCap = nil
                cruiseComputedAt = -.infinity
            }
            return currentSample()
        }

        let nextStop = nextStopIndex < stops.count ? stops[nextStopIndex].distance : path.length
        let toStop = nextStop - s
        if onTimetable { updateSegmentCruise(to: nextStop) }

        // Fastest speed from which the next stop can still be reached with normal braking.
        let stopLimit = sqrt(2 * profile.deceleration * max(0, toStop - 0.5 * v * dt))
        var allowed = envelope.allowed(at: min(path.length, s + v * dt))
        if plan.speedZones != nil && profile.speedVariation > 0 {
            // Nobody holds the limit to the decimal: stay a little below it.
            allowed *= 1 - profile.speedVariation * (0.5 + 0.5 * sin(clock / 17.0))
        }
        var target = min(cruiseNow(), allowed, stopLimit)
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

    /// Advances by a longer time, in small steps.
    @discardableResult
    public func advance(_ seconds: Double) -> MotionSample {
        var left = seconds.isFinite ? min(max(0, seconds), 600) : 0
        while left > 1.5, !finished {
            step(1)
            left -= 1
        }
        return step(left)
    }

    private func arrive() {
        if nextStopIndex < stops.count {
            let stop = stops[nextStopIndex]
            nextStopIndex += 1
            dwellLeft = stop.dwell ?? profile.stopDwell
            // Even with no dwell the speed visibly touches 0 for a moment.
            if dwellLeft <= 0 { dwellLeft = 1 }
            if onTimetable, let planned = stop.departure {
                // Also a late train opens its doors for a moment.
                let leave = max(planned, now().addingTimeInterval(20))
                departureAt = leave
                dwellLeft = leave.timeIntervalSince(now())
            }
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
            if !forward {
                // The way back ends at the start: from here forward again, without a jump.
                forward = true
                plan = originalPlan
                (path, stops, envelope) = Self.prepare(plan: plan, profile: profile, endBehavior: endBehavior)
            }
            restartLap()
        }
    }

    private func restartLap() {
        // Times only fit the first run.
        onTimetable = false
        departureAt = nil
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

// MARK: - Timetable

extension MotionSimulator {
    /// Puts the train where it is right now according to the timetable.
    private func joinTimetable() {
        guard let times = plan.timetable, path.length > 0 else { return }
        let t = now()
        guard t < times.arrival else { return } // already over: just drive
        onTimetable = true
        if t < times.departure {
            wait(until: times.departure)
            return
        }
        var from = (s: 0.0, time: times.departure)
        for (i, stop) in stops.enumerated() {
            guard let arrival = stop.arrival ?? stop.departure, let departure = stop.departure ?? stop.arrival else { continue }
            if t < arrival {
                s = between(from, (stop.distance, arrival), at: t)
                nextStopIndex = stops.firstIndex { $0.distance > s + 0.5 } ?? i
                return
            }
            if t < departure {
                s = stop.distance
                nextStopIndex = i + 1
                wait(until: departure)
                return
            }
            from = (stop.distance, departure)
        }
        s = between(from, (path.length, times.arrival), at: t)
        nextStopIndex = stops.firstIndex { $0.distance > s + 0.5 } ?? stops.count
    }

    private func wait(until time: Date) {
        departureAt = time
        dwellLeft = max(1, time.timeIntervalSince(now()))
        lastPhase = .dwelling
    }

    private func between(_ a: (s: Double, time: Date), _ b: (s: Double, time: Date), at t: Date) -> Double {
        let total = b.time.timeIntervalSince(a.time)
        guard total > 0 else { return a.s }
        return a.s + (b.s - a.s) * min(1, max(0, t.timeIntervalSince(a.time) / total))
    }

    /// Chooses the speed that reaches the next station on time; checked again every 20 s.
    private func updateSegmentCruise(to end: Double) {
        let arrival = nextStopIndex < stops.count ? stops[nextStopIndex].arrival : plan.timetable?.arrival
        guard let arrival else { segmentCruise = nil; return }
        guard clock - cruiseComputedAt >= 20 else { return }
        // Close to the station the braking curve is in charge.
        if segmentCap != nil && end - s < 1500 { return }
        cruiseComputedAt = clock
        let left = arrival.timeIntervalSince(now())
        let needed = cruise(from: s, to: end, startSpeed: v, seconds: left)
        if segmentCap == nil {
            // A late train may hurry, but not turn into a rocket: what counts is the planned time.
            let previous = stops[..<nextStopIndex].last { $0.departure != nil || $0.arrival != nil }
            let from = previous?.departure ?? previous?.arrival ?? plan.timetable?.departure
            let planned = from.map { arrival.timeIntervalSince($0) } ?? left
            let average = (end - (previous?.distance ?? 0)) / max(planned, 60)
            segmentCap = max(80 / 3.6, min(needed * 1.15, average * 1.7))
        }
        let speed = min(needed, segmentCap ?? needed)
        segmentCruise = speed
        delay = max(0, travelTime(from: s, to: end, startSpeed: v, cruise: speed) - left)
    }

    /// Lowest cruising speed (m/s) that covers the distance in the given time.
    private func cruise(from a: Double, to b: Double, startSpeed: Double, seconds: Double) -> Double {
        let slowest = 15 / 3.6, fastest = 300 / 3.6
        guard seconds > 0 else { return fastest }
        var lo = slowest, hi = fastest
        if travelTime(from: a, to: b, startSpeed: startSpeed, cruise: lo) <= seconds { return lo }
        if travelTime(from: a, to: b, startSpeed: startSpeed, cruise: hi) >= seconds { return hi }
        for _ in 0..<18 {
            let mid = (lo + hi) / 2
            if travelTime(from: a, to: b, startSpeed: startSpeed, cruise: mid) > seconds { lo = mid } else { hi = mid }
        }
        return hi
    }

    /// Time from a to a full stop at b with this profile's acceleration, braking and curves.
    func travelTime(from a: Double, to b: Double, startSpeed: Double, cruise: Double) -> Double {
        guard b > a else { return 0 }
        let step = max(profile.spacing, (b - a) / 3000)
        let n = max(2, Int(((b - a) / step).rounded(.up)))
        let d = (b - a) / Double(n)
        var time = 0.0, speed = startSpeed
        for i in 1...n {
            let left = b - a - Double(i) * d
            let limit = min(cruise, envelope.allowed(at: a + Double(i) * d), sqrt(2 * profile.deceleration * max(0, left)))
            let next = min(limit, sqrt(speed * speed + 2 * profile.acceleration * d))
            time += d / max(0.3, (speed + next) / 2)
            speed = next
        }
        return time
    }
}
