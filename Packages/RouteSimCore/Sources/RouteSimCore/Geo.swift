import Foundation

/// A WGS84 coordinate in degrees. Kept free of CoreLocation so the core runs on Linux.
public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

public enum Geo {
    public static let earthRadius = 6_371_008.8

    @inline(__always) static func rad(_ d: Double) -> Double { d * .pi / 180 }
    @inline(__always) static func deg(_ r: Double) -> Double { r * 180 / .pi }

    /// Great-circle distance in metres.
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let dLat = rad(b.latitude - a.latitude)
        let dLon = rad(b.longitude - a.longitude)
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(rad(a.latitude)) * cos(rad(b.latitude)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from a to b in degrees, 0...360 (0 = north).
    public static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let φ1 = rad(a.latitude), φ2 = rad(b.latitude)
        let Δλ = rad(b.longitude - a.longitude)
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        let θ = deg(atan2(y, x))
        return (θ + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The point `distance` metres from `a` in direction `bearing` (degrees).
    public static func destination(from a: Coordinate, bearing: Double, distance: Double) -> Coordinate {
        let δ = distance / earthRadius, θ = rad(bearing), φ1 = rad(a.latitude)
        let φ2 = asin(sin(φ1) * cos(δ) + cos(φ1) * sin(δ) * cos(θ))
        let Δλ = atan2(sin(θ) * sin(δ) * cos(φ1), cos(δ) - sin(φ1) * sin(φ2))
        var lon = a.longitude + deg(Δλ)
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return Coordinate(latitude: deg(φ2), longitude: lon)
    }

    /// Linear interpolation; accurate enough for segments of a few hundred metres.
    public static func interpolate(_ a: Coordinate, _ b: Coordinate, _ t: Double) -> Coordinate {
        var dLon = b.longitude - a.longitude
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        var lon = a.longitude + dLon * t
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: lon)
    }

    /// Local east/north offset of `p` from `origin` in metres (equirectangular).
    static func enu(_ p: Coordinate, origin: Coordinate) -> (x: Double, y: Double) {
        var dLon = p.longitude - origin.longitude
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        let x = rad(dLon) * cos(rad(origin.latitude)) * earthRadius
        let y = rad(p.latitude - origin.latitude) * earthRadius
        return (x, y)
    }

    /// Radius of the circle through three points in metres (infinity when straight).
    public static func circumradius(_ a: Coordinate, _ b: Coordinate, _ c: Coordinate) -> Double {
        let pa = enu(a, origin: b), pc = enu(c, origin: b)
        let ab = hypot(pa.x, pa.y)
        let bc = hypot(pc.x, pc.y)
        let ac = hypot(pc.x - pa.x, pc.y - pa.y)
        let cross = abs(pa.x * pc.y - pa.y * pc.x) // = 2 * triangle area
        guard ab > 0, bc > 0 else { return .infinity }
        // Straight on, or back the way it came.
        guard cross > 1e-9 else { return pa.x * pc.x + pa.y * pc.y > 0 ? 0 : .infinity }
        return (ab * bc * ac) / (2 * cross)
    }
}
