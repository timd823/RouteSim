import Foundation
import RouteSimCore

/// User settings, persisted as JSON in UserDefaults.
struct AppSettings: Codable, Equatable {
    var deviceIP = "10.7.0.1"
    /// Port of the remotepairing service for StikDebug pairing files; 0 = automatic.
    var remotePairingPort: Int = 0
    var rpPort: UInt16 { UInt16(clamping: max(0, remotePairingPort)) }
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
        remotePairingPort = (try? c.decode(Int.self, forKey: .remotePairingPort)) ?? d.remotePairingPort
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
    private static let vault = PairingVault(
        directory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    static var url: URL { vault.current }

    /// The stored file, normalized for idevice (older imports are fixed on the fly).
    static func load() -> Data? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        return (try? PairingFileNormalizer.normalize(raw)) ?? raw
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// "Per Code gekoppelt", "StikDebug (RemotePairing)", "Klassisch (Lockdown)" or nil.
    static var kindDescription: String? { describe(url) }
    /// The same for the backup copy; nil when there is none.
    static var backupDescription: String? { describe(vault.backup) }

    private static func describe(_ file: URL) -> String? {
        guard let raw = try? Data(contentsOf: file) else { return nil }
        if PairingVault.isOwn(raw) { return "Per Code gekoppelt" }
        switch PairingFileNormalizer.kind(of: raw) {
        case .remote: return "StikDebug (RemotePairing)"
        case .lockdown: return "Klassisch (Lockdown)"
        case nil: return "Unbekannt"
        }
    }

    static var isRemote: Bool {
        guard let raw = try? Data(contentsOf: url) else { return false }
        return PairingFileNormalizer.kind(of: raw) == .remote
    }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        let normalized = try validate(data)
        try normalized.write(to: url, options: writeOptions)
    }

    /// Stores the result of pairing by code; the previous file is kept as backup.
    static func storePaired(_ data: Data) throws {
        try vault.replace(with: try validate(data), options: writeOptions)
    }

    static func switchToBackup() throws { try vault.swap(options: writeOptions) }

    /// Normalizes the file and lets idevice itself parse it, so a bad file is
    /// rejected at import with a clear message instead of failing on connect.
    @discardableResult
    static func validate(_ data: Data) throws -> Data {
        let normalized: Data
        do {
            normalized = try PairingFileNormalizer.normalize(data)
        } catch {
            throw DeviceError(message: String(describing: error), code: -1)
        }
        var err = [CChar](repeating: 0, count: 512)
        let rc = normalized.withUnsafeBytes { buf in
            rs_pairing_check(buf.bindMemory(to: UInt8.self).baseAddress, buf.count, &err, err.count)
        }
        if rc != 0 {
            throw DeviceError(message: "Pairing-Datei wird nicht akzeptiert: \(String(cString: err))", code: rc)
        }
        return normalized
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
