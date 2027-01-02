import Foundation
import RouteSimCore
import UIKit

/// User settings, persisted as JSON in UserDefaults.
struct AppSettings: Codable, Equatable {
    var deviceIP = "10.7.0.1"
    /// Port of the remotepairing service; 0 = automatic.
    var remotePairingPort: Int = 0
    var rpPort: UInt16 { UInt16(clamping: max(0, remotePairingPort)) }
    /// Seconds between location updates while moving.
    var updateInterval: Double = 1.0
    /// Seconds between re-sends of a fixed location (also detects a dropped connection).
    var keepAliveInterval: Double = 3.0
    /// Hand the driving speed to iOS, so GPS apps show km/h (iOS 27+).
    var sendSpeed = true
    var backgroundAudio = true
    var autoResume = true
    var notifyOnConnectionLoss = true
    /// 0.6 = gentle braking for curves (slower), 1 = normal, 1.5 = sporty.
    var curveFactor: Double = 1.0
    var naturalSpeedVariation = true
    var endBehavior: EndBehavior = .stay
    var trainDwell: Double = 40
    var trainSearchRadius: Int = 700
    /// Cars keep to the speed limits from OpenStreetMap.
    var speedLimits = true
    /// Cars wait at some traffic lights.
    var trafficLights = true
    /// Trains run at the times of the timetable.
    var trainTimetable = true
    /// Car and train drives in the Dynamic Island and on the lock screen.
    var liveActivity = true
    /// Open LocalDevVPN when it is off.
    var autoVPN = true
    var autoMountDDI = true
    var speeds: [String: Double] = [:]

    func speed(for mode: TravelMode) -> Double {
        speeds[mode.rawValue] ?? mode.defaultProfile.cruiseKmh
    }

    mutating func setSpeed(_ kmh: Double, for mode: TravelMode) {
        speeds[mode.rawValue] = kmh
    }

    /// With speed limits the chosen speed is only the most a car goes, stored separately.
    private static let maxSpeedKey = "driving.max"

    func speed(for mode: TravelMode, limited: Bool) -> Double {
        guard limited && mode == .driving else { return speed(for: mode) }
        return speeds[Self.maxSpeedKey] ?? 130
    }

    mutating func setSpeed(_ kmh: Double, for mode: TravelMode, limited: Bool) {
        speeds[limited && mode == .driving ? Self.maxSpeedKey : mode.rawValue] = kmh
    }

    func speed(for plan: RoutePlan) -> Double { speed(for: plan.mode, limited: plan.speedZones != nil) }

    func profile(for plan: RoutePlan) -> MotionProfile {
        var p = profile(for: plan.mode)
        p.cruiseKmh = speed(for: plan)
        return p.sanitized
    }

    /// The plan without the parts that are switched off.
    func applied(to plan: RoutePlan) -> RoutePlan {
        var p = plan
        if !speedLimits { p.speedZones = nil }
        if (!speedLimits || !trafficLights) && p.signalCount > 0 { p.stops = p.stations }
        if !trainTimetable { p.timetable = nil }
        return p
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
        remotePairingPort = (try? c.decode(Int.self, forKey: .remotePairingPort)) ?? d.remotePairingPort
        updateInterval = (try? c.decode(Double.self, forKey: .updateInterval)) ?? d.updateInterval
        keepAliveInterval = (try? c.decode(Double.self, forKey: .keepAliveInterval)) ?? d.keepAliveInterval
        sendSpeed = (try? c.decode(Bool.self, forKey: .sendSpeed)) ?? d.sendSpeed
        backgroundAudio = (try? c.decode(Bool.self, forKey: .backgroundAudio)) ?? d.backgroundAudio
        autoResume = (try? c.decode(Bool.self, forKey: .autoResume)) ?? d.autoResume
        notifyOnConnectionLoss = (try? c.decode(Bool.self, forKey: .notifyOnConnectionLoss)) ?? d.notifyOnConnectionLoss
        curveFactor = (try? c.decode(Double.self, forKey: .curveFactor)) ?? d.curveFactor
        naturalSpeedVariation = (try? c.decode(Bool.self, forKey: .naturalSpeedVariation)) ?? d.naturalSpeedVariation
        endBehavior = (try? c.decode(EndBehavior.self, forKey: .endBehavior)) ?? d.endBehavior
        trainDwell = (try? c.decode(Double.self, forKey: .trainDwell)) ?? d.trainDwell
        trainSearchRadius = (try? c.decode(Int.self, forKey: .trainSearchRadius)) ?? d.trainSearchRadius
        speedLimits = (try? c.decode(Bool.self, forKey: .speedLimits)) ?? d.speedLimits
        trafficLights = (try? c.decode(Bool.self, forKey: .trafficLights)) ?? d.trafficLights
        trainTimetable = (try? c.decode(Bool.self, forKey: .trainTimetable)) ?? d.trainTimetable
        liveActivity = (try? c.decode(Bool.self, forKey: .liveActivity)) ?? d.liveActivity
        autoVPN = (try? c.decode(Bool.self, forKey: .autoVPN)) ?? d.autoVPN
        autoMountDDI = (try? c.decode(Bool.self, forKey: .autoMountDDI)) ?? d.autoMountDDI
        speeds = (try? c.decode([String: Double].self, forKey: .speeds)) ?? d.speeds
    }
}

/// Stores the pairing with this iPhone inside the app's Documents folder.
enum PairingStore {
    private static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static let url = folder.appendingPathComponent("pairingFile.plist")
    /// Written by earlier versions, which could switch between two pairings.
    private static let oldBackup = folder.appendingPathComponent("pairingFile.backup.plist")

    /// nil when not paired, or when the file is one that is no longer supported.
    static func load() -> Data? {
        guard let data = try? Data(contentsOf: url), (try? validate(data)) != nil else { return nil }
        return data
    }

    static var exists: Bool { load() != nil }
    static var fileExists: Bool { FileManager.default.fileExists(atPath: url.path) }
    /// There is one, but iOS does not hand it out before the first unlock.
    static var isUnreadable: Bool { fileExists && (try? Data(contentsOf: url)) == nil }

    static func save(_ data: Data) throws {
        try validate(data)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func validate(_ data: Data) throws {
        try DeviceLink.call { err, len in
            data.withUnsafeBytes { rs_pairing_check($0.bindMemory(to: UInt8.self).baseAddress, $0.count, err, len) }
        }
    }

    static func remove() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: oldBackup)
    }
}

/// What should be running; saved so the app can resume after iOS restarted it.
struct SimulationIntent: Codable {
    enum Kind: String, Codable { case fixed, route }
    var kind: Kind
    var fixed: Coordinate?
    var plan: RoutePlan?
    /// The route that follows after this one (the way to the station comes first).
    var next: RoutePlan?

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

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        Progress.clear()
    }

    /// Where on the route. On its own, because it changes all the time and the route does not.
    /// New fields have to be optional: what an older version saved must stay readable.
    struct Progress: Codable, Equatable {
        var fraction = 0.0
        /// Where the iPhone drives to by itself within `coast` seconds after `at`.
        var end = 0.0
        var coast = 0.0
        var at = Date()
        var returning = false
        var paused = false

        /// Where the iPhone is standing now.
        var current: Double {
            guard coast > 0, end > fraction else { return fraction }
            return fraction + (end - fraction) * min(1, max(0, Date().timeIntervalSince(at) / coast))
        }

        private static let key = "routesim.progress.v1"

        static func load() -> Progress {
            // Versions before 1.4 kept it together with the route. First, because after going back
            // to such a version the other one is out of date.
            struct Old: Codable { var progress: Double? }
            let old = UserDefaults.standard.data(forKey: SimulationIntent.key).flatMap { try? JSONDecoder().decode(Old.self, from: $0) }
            if let fraction = old?.progress { return Progress(fraction: fraction) }
            return UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Progress.self, from: $0) } ?? Progress()
        }

        func save() {
            if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
        }

        static func clear() { UserDefaults.standard.removeObject(forKey: key) }
    }

    // MARK: Signs of life

    private static let aliveKey = "routesim.alive", clearKey = "routesim.clearNeeded"

    static var lastAlive: Date? {
        get { UserDefaults.standard.object(forKey: aliveKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: aliveKey) }
    }

    /// Stopped, but the iPhone has not confirmed yet that the real location is back.
    static var clearNeeded: Bool {
        get { UserDefaults.standard.bool(forKey: clearKey) }
        set { UserDefaults.standard.set(newValue, forKey: clearKey) }
    }

    /// After a restart of the iPhone nothing stored can be read until it is unlocked once. iOS
    /// may still start RouteSim in the background; it would then see empty settings.
    @MainActor static var storageIsLocked: Bool {
        !UIApplication.shared.isProtectedDataAvailable && PairingStore.isUnreadable
    }
}
