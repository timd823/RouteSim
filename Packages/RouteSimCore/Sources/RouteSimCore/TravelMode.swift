import Foundation

public enum TravelMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case walking, cycling, driving, train

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .walking: return "Gehen"
        case .cycling: return "Fahrrad"
        case .driving: return "Auto"
        case .train: return "Zug"
        }
    }

    public var systemImage: String {
        switch self {
        case .walking: return "figure.walk"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        case .train: return "tram.fill"
        }
    }

    public var defaultProfile: MotionProfile {
        switch self {
        case .walking:
            return MotionProfile(cruiseKmh: 5, acceleration: 0.6, deceleration: 1.0,
                                 lateralAcceleration: 1.2, curveWindow: 8, minCurveKmh: 3,
                                 spacing: 3, stopDwell: 0, speedVariation: 0.06)
        case .cycling:
            return MotionProfile(cruiseKmh: 18, acceleration: 0.8, deceleration: 1.6,
                                 lateralAcceleration: 1.8, curveWindow: 12, minCurveKmh: 8,
                                 spacing: 5, stopDwell: 0, speedVariation: 0.05)
        case .driving:
            return MotionProfile(cruiseKmh: 50, acceleration: 2.0, deceleration: 2.8,
                                 lateralAcceleration: 2.2, curveWindow: 20, minCurveKmh: 12,
                                 spacing: 8, stopDwell: 0, speedVariation: 0.04)
        case .train:
            // Track is tilted in curves, so trains take them much faster than the comfortable
            // 0.65 m/s² alone would allow. Lower values cannot keep real timetables.
            return MotionProfile(cruiseKmh: 120, acceleration: 0.6, deceleration: 0.7,
                                 lateralAcceleration: 1.5, curveWindow: 240, minCurveKmh: 30,
                                 spacing: 15, stopDwell: 40, speedVariation: 0.01)
        }
    }

    public var speedRangeKmh: ClosedRange<Double> {
        switch self {
        case .walking: return 1...15
        case .cycling: return 5...45
        case .driving: return 10...200
        case .train: return 20...300
        }
    }
}

/// How a vehicle moves. All accelerations in m/s².
public struct MotionProfile: Codable, Equatable, Sendable {
    /// Target speed on straight track.
    public var cruiseKmh: Double
    public var acceleration: Double
    /// Normal braking (curves, stops).
    public var deceleration: Double
    /// Comfortable sideways acceleration; lower means slower in curves.
    public var lateralAcceleration: Double
    /// Length in metres over which curve radius is measured.
    public var curveWindow: Double
    /// Never slow below this for a curve (sharp corners still pass).
    public var minCurveKmh: Double
    /// Path resampling distance in metres.
    public var spacing: Double
    /// Seconds standing still at each intermediate stop.
    public var stopDwell: Double
    /// Relative random-looking variation of cruise speed (0.05 = ±5 %).
    public var speedVariation: Double

    public init(cruiseKmh: Double, acceleration: Double, deceleration: Double,
                lateralAcceleration: Double, curveWindow: Double, minCurveKmh: Double,
                spacing: Double, stopDwell: Double, speedVariation: Double) {
        self.cruiseKmh = cruiseKmh
        self.acceleration = acceleration
        self.deceleration = deceleration
        self.lateralAcceleration = lateralAcceleration
        self.curveWindow = curveWindow
        self.minCurveKmh = minCurveKmh
        self.spacing = spacing
        self.stopDwell = stopDwell
        self.speedVariation = speedVariation
    }

    public var cruise: Double { max(0.3, cruiseKmh / 3.6) }

    /// Values clamped to something the simulator can always handle.
    public var sanitized: MotionProfile {
        var p = self
        p.cruiseKmh = min(400, max(1, cruiseKmh.isFinite ? cruiseKmh : 5))
        p.acceleration = min(10, max(0.05, acceleration.isFinite ? acceleration : 1))
        p.deceleration = min(12, max(0.05, deceleration.isFinite ? deceleration : 1))
        p.lateralAcceleration = min(10, max(0.05, lateralAcceleration.isFinite ? lateralAcceleration : 1))
        p.curveWindow = min(500, max(2, curveWindow.isFinite ? curveWindow : 20))
        p.minCurveKmh = min(p.cruiseKmh, max(1, minCurveKmh.isFinite ? minCurveKmh : 5))
        p.spacing = min(50, max(1, spacing.isFinite ? spacing : 5))
        p.stopDwell = min(3600, max(0, stopDwell.isFinite ? stopDwell : 0))
        p.speedVariation = min(0.3, max(0, speedVariation.isFinite ? speedVariation : 0))
        return p
    }
}
