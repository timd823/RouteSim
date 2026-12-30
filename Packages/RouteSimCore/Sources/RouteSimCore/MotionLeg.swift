import Foundation

/// The next few seconds of a drive at one speed. iOS plays it by itself and tells apps the
/// speed and direction, which a single coordinate cannot do.
public struct MotionLeg: Sendable, Equatable {
    /// At least two points, in driving order.
    public var points: [Coordinate]
    /// m/s, always > 0 (iOS has no "speed 0" for a route).
    public var speed: Double
    /// Metres between two updates to apps: one per second.
    public var step: Double

    /// Used while standing: apps show 0 km/h and the position stays put.
    public static let standstillSpeed = 0.01

    public var isStandstill: Bool { speed <= Self.standstillSpeed }
}

/// Decides when the running leg no longer matches the simulation and a new one is due.
/// Sending rarely keeps the movement smooth: every new leg restarts the playback.
public struct MotionFeed: Sendable {
    /// Seconds of route in one leg. If the connection drops, the device drives on for this
    /// long and then stays where it is.
    public let lookahead: Double
    private var sent: (sample: MotionSample, time: Double)?

    public init(lookahead: Double = 8) {
        self.lookahead = max(2, lookahead)
    }

    public mutating func markSent(_ sample: MotionSample, at time: Double) {
        sent = (sample, time)
    }

    public mutating func reset() { sent = nil }

    public func needsLeg(for sample: MotionSample, at time: Double) -> Bool {
        guard let sent else { return true }
        let age = time - sent.time
        if age < 0 || age >= lookahead / 2 || sample.lap != sent.sample.lap { return true }
        let old = sent.sample.speed, new = sample.speed
        if (old == 0) != (new == 0) { return true }
        if abs(new - old) > max(0.25, 0.03 * old) { return true }
        let expected = sent.sample.distanceTravelled + old * age
        return abs(expected - sample.distanceTravelled) > max(2, 0.5 * old)
    }

    /// Seconds the device keeps driving on its own after `time`.
    public func coasting(at time: Double) -> Double {
        guard let sent, sent.sample.speed > 0 else { return 0 }
        return max(0, lookahead - max(0, time - sent.time))
    }
}

extension MotionSimulator {
    /// The route ahead of the current position, never past the next stop.
    public func leg(seconds: Double) -> MotionLeg {
        let sample = currentSample()
        let here = sample.coordinate
        let standing = sample.speed < MotionLeg.standstillSpeed
        let speed = standing ? MotionLeg.standstillSpeed : sample.speed
        let s = sample.distanceTravelled
        let limit = sample.nextStop.map(\.distance) ?? routeLength
        let ahead = standing ? 5 : min(limit - s, speed * seconds)
        var points = [here]
        if ahead > 0, s < routeLength {
            points = routeAhead(from: s, to: min(routeLength, s + ahead))
        }
        if points.count < 2 || Geo.distance(points[0], points[points.count - 1]) < 0.5 {
            // At the very end of a stretch: just keep the direction.
            points = [here, Geo.destination(from: here, bearing: sample.course, distance: 1)]
        }
        return MotionLeg(points: points, speed: speed, step: speed)
    }
}
