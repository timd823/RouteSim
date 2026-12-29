import Foundation
import RouteSimCore

/// User settings, persisted as JSON in UserDefaults.
struct AppSettings: Codable, Equatable {
    var deviceIP = "10.7.0.1"
    /// Seconds between location updates while moving.
    var updateInterval: Double = 1.0
    /// Seconds between re-sends of a fixed location (also detects a dropped connection).
    var keepAliveInterval: Double = 3.0
    var backgroundAudio = true
    var autoResume = true
    var notifyOnConnectionLoss = true
    /// 0.6 = gentle braking for curves (slower), 1 = normal, 1.5 = sporty.
    var curveFactor: Double = 1.0
    var naturalSpeedVariation = true
    var endBehavior: EndBehavior = .stay
    var trainDwell: Double = 40
    var trainSearchRadius: Int = 700
    var speeds: [String: Double] = [:]

    func speed(for mode: TravelMode) -> Double {
        speeds[mode.rawValue] ?? mode.defaultProfile.cruiseKmh
    }

    mutating func setSpeed(_ kmh: Double, for mode: TravelMode) {
        speeds[mode.rawValue] = kmh
    }

    /// The motion profile for a mode with the user's choices applied.
    func profile(for mode: TravelMode) -> MotionProfile {
        var p = mode.defaultProfile
        p.cruiseKmh = speed(for: mode)
        p.lateralAcceleration *= curveFactor
        if !naturalSpeedVariation { p.speedVariation = 0 }
        if mode == .train { p.stopDwell = trainDwell }
        return p.sanitized
    }

    private static let key = "routesim.settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    // Decode tolerantly so new fields never wipe old settings.
    init() {}

    init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceIP = (try? c.decode(String.self, forKey: .deviceIP)) ?? d.deviceIP
        updateInterval = (try? c.decode(Double.self, forKey: .updateInterval)) ?? d.updateInterval
        keepAliveInterval = (try? c.decode(Double.self, forKey: .keepAliveInterval)) ?? d.keepAliveInterval
        backgroundAudio = (try? c.decode(Bool.self, forKey: .backgroundAudio)) ?? d.backgroundAudio
        autoResume = (try? c.decode(Bool.self, forKey: .autoResume)) ?? d.autoResume
        notifyOnConnectionLoss = (try? c.decode(Bool.self, forKey: .notifyOnConnectionLoss)) ?? d.notifyOnConnectionLoss
        curveFactor = (try? c.decode(Double.self, forKey: .curveFactor)) ?? d.curveFactor
        naturalSpeedVariation = (try? c.decode(Bool.self, forKey: .naturalSpeedVariation)) ?? d.naturalSpeedVariation
        endBehavior = (try? c.decode(EndBehavior.self, forKey: .endBehavior)) ?? d.endBehavior
        trainDwell = (try? c.decode(Double.self, forKey: .trainDwell)) ?? d.trainDwell
        trainSearchRadius = (try? c.decode(Int.self, forKey: .trainSearchRadius)) ?? d.trainSearchRadius
        speeds = (try? c.decode([String: Double].self, forKey: .speeds)) ?? d.speeds
    }
}

/// Stores the pairing file inside the app's Documents folder.
enum PairingStore {
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairingFile.plist")
    }

    static func load() -> Data? { try? Data(contentsOf: url) }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        try validate(data)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// A pairing file is a property list with a HostID and certificates.
    static func validate(_ data: Data) throws {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw DeviceError(message: "Das ist keine gültige Pairing-Datei (keine Property List).", code: -1)
        }
        let needed = ["HostID", "HostCertificate", "HostPrivateKey"]
        let missing = needed.filter { plist[$0] == nil }
        if !missing.isEmpty {
            throw DeviceError(message: "Pairing-Datei unvollständig, es fehlt: \(missing.joined(separator: ", "))", code: -1)
        }
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }
}

/// What should be running; saved so the app can resume after iOS restarted it.
struct SimulationIntent: Codable {
    enum Kind: String, Codable { case fixed, route }
    var kind: Kind
    var fixed: Coordinate?
    var plan: RoutePlan?
    var progress: Double = 0

    private static let key = "routesim.intent.v1"

    static func load() -> SimulationIntent? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SimulationIntent.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
