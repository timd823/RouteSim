import Foundation
import RouteSimCore

struct DeviceError: LocalizedError {
    let message: String
    let code: Int32

    static let timeout = DeviceError(message: "Zeitüberschreitung – keine Antwort vom iPhone (LocalDevVPN an?)", code: -100)
    /// The iPhone has no service that takes a speed.
    static let noMotionCode: Int32 = RS_ERR_NO_MOTION
    static let closed = DeviceError(message: "Verbindung geschlossen", code: -101)

    var errorDescription: String? { message }

    /// Nothing is lost: the location stays as it was, just ask again.
    var isHarmless: Bool { code == RS_ERR_NO_ANSWER }
    /// Silence in a tunnel that cannot be replaced right now.
    var isSilence: Bool { code == RS_ERR_SILENT }
}

/// Resumes a continuation exactly once, whichever of work/timeout finishes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Seconds that only move forward, also when somebody sets the clock.
func steadyTime() -> Double {
    let seconds = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
    #if targetEnvironment(simulator)
    return seconds * SimulatedPhone.timeLapse
    #else
    return seconds
    #endif
}

/// One connection to the device. Everything runs inside this one tunnel, because a second one
/// may be impossible to open (mobile data).
///
/// Every blocking C call runs on this link's private serial queue. If a call hangs
/// (for example LocalDevVPN was switched off mid-request) the caller gets a timeout,
/// the link is marked dead and a fresh link with a fresh queue is used next time.
final class DeviceLink: @unchecked Sendable {
    let ip: String
    private let pairing: Data
    /// Manual remotepairing port from the settings (0 = find it via Bonjour).
    private let rpPortOverride: UInt16
    private let queue: DispatchQueue
    private var session: OpaquePointer?
    private let stateLock = NSLock()
    private var dead = false
    private var open = false
    /// The tunnel was there after the last call.
    var hasTunnel: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return open && !dead
    }
    var isDead: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return dead
    }

    private var heartbeatThread: Thread?
    private let heartbeatLock = NSLock()
    private var heartbeatStop = false
    var onLog: (@Sendable (String) -> Void)?

    init(ip: String, pairing: Data, rpPortOverride: UInt16 = 0) {
        self.ip = ip
        self.pairing = pairing
        self.rpPortOverride = rpPortOverride
        self.queue = DispatchQueue(label: "routesim.device.\(UUID().uuidString.prefix(6))", qos: .userInitiated)
        rs_bridge_init(10)
    }

    deinit {
        stopHeartbeat()
        let s = session
        session = nil
        if let s { queue.async { rs_session_close(s) } }
    }

    // MARK: - C helpers

    static func call(_ body: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        var buf = [CChar](repeating: 0, count: 512)
        let rc = buf.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
        if rc != 0 {
            let msg = String(cString: buf)
            throw DeviceError(message: msg.isEmpty ? "Fehler \(rc)" : msg, code: rc)
        }
    }

    static func withPairing<T>(_ data: Data, _ body: (UnsafePointer<UInt8>, Int) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            return try body(p.baseAddress!, p.count)
        }
    }

    /// Runs blocking work on the link queue with a timeout. `fatal`: the link is useless if it
    /// passes. Questions on the side must not cost the tunnel, there may be no other.
    func perform<T>(timeout: TimeInterval, fatal: Bool = true, _ work: @escaping (DeviceLink) throws -> T) async throws -> T {
        if isDead { throw DeviceError.closed }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = Once()
            queue.async { [self] in
                let result = Result { try work(self) }
                if once.claim() { cont.resume(with: result) }
            }
            expire(after: timeout, again: true) { [weak self] in
                if once.claim() {
                    if fatal { self?.markDead() }
                    cont.resume(throwing: DeviceError.timeout)
                }
            }
        }
    }

    /// When iOS stops the app for a while, the time is up as soon as it goes on, before the
    /// answer could be read. So if the clock fires much too late it gets one more chance.
    private func expire(after seconds: TimeInterval, again: Bool, _ action: @escaping () -> Void) {
        func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }
        let due = now() + seconds
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            if again, now() - due > 5, let self {
                self.expire(after: 30, again: false, action)
            } else {
                action()
            }
        }
    }

    // MARK: - Operations (called on the link queue through perform)

    func openIfNeeded() throws {
        if isDead { closeSession(); throw DeviceError.closed }
        if session != nil { return }
        var out: OpaquePointer?
        let port = RemotePairingPort.resolve(ip: ip, manual: rpPortOverride)
        do {
            try Self.withPairing(pairing) { p, n in
                try Self.call { err, len in rs_session_open(ip, port, p, n, &out, err, len) }
            }
        } catch {
            // Look the port up again next time.
            RemotePairingPort.invalidate(failed: port)
            throw error
        }
        RemotePairingPort.confirm(port)
        session = out
        setOpen(true)
        // Given up on while connecting: the location belongs to another link now.
        if isDead { closeSession(); throw DeviceError.closed }
    }

    /// Runs a call on the open session. A lost tunnel closes it, everything else keeps it.
    private func onSession(_ body: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        // A link given up on must not move the device any more (e.g. after Stop).
        try openIfNeeded()
        do {
            try Self.call(body)
        } catch {
            if (error as? DeviceError)?.code == RS_ERR_TUNNEL { closeSession() }
            throw error
        }
    }

    /// `lasting`: prefer the service that keeps the location without us. Returns whether it is used.
    func setLocation(_ lat: Double, _ lon: Double, lasting: Bool) throws -> Bool {
        try onSession { err, len in rs_session_set_location(session, lat, lon, lasting ? 1 : 0, err, len) }
        return rs_session_is_lasting(session) != 0
    }

    /// Lets the device drive a piece of the route itself, so apps also get speed and direction.
    func play(_ leg: MotionLeg) throws {
        let coordinates = leg.points.flatMap { [$0.latitude, $0.longitude] }
        try onSession { err, len in
            rs_session_play(session, coordinates, leg.points.count, leg.speed, leg.step, err, len)
        }
    }

    /// New connections to the location services, inside the same tunnel.
    func resetServices() {
        if let session, !isDead { rs_session_reset_services(session) }
    }

    func imageMounted() throws -> Bool {
        var mounted: Int32 = 0
        try onSession { err, len in rs_session_image_mounted(session, &mounted, err, len) }
        return mounted != 0
    }

    func mount(image: Data, trustCache: Data, manifest: Data) throws {
        rs_bridge_init(60)
        defer { rs_bridge_init(10) }
        do {
            try Self.withPairing(image) { ip, iN in
                try Self.withPairing(trustCache) { tp, tN in
                    try Self.withPairing(manifest) { mp, mN in
                        try onSession { err, len in rs_session_mount_image(session, ip, iN, tp, tN, mp, mN, err, len) }
                    }
                }
            }
        } catch {
            // Was it the image or just the connection?
            if let session, rs_session_alive(session) == 0 {
                closeSession()
                throw DeviceError(message: "Verbindung beim Mounten abgebrochen", code: RS_ERR_TUNNEL)
            }
            throw error
        }
    }

    func clearLocation() throws {
        try openIfNeeded()
        defer { closeSession() }
        try Self.call { err, len in rs_session_clear_location(session, err, len) }
    }

    private func setOpen(_ on: Bool) {
        stateLock.lock(); open = on; stateLock.unlock()
    }

    func closeSession() {
        if let s = session {
            rs_session_close(s)
            session = nil
            setOpen(false)
        }
    }

    func markDead() {
        stateLock.lock(); dead = true; stateLock.unlock()
    }

    // MARK: - Heartbeat (own thread, same tunnel)

    /// Its failures never end the link; the location requests notice a dead tunnel themselves.
    func startHeartbeat() {
        heartbeatLock.lock(); defer { heartbeatLock.unlock() }
        guard heartbeatThread == nil else { return }
        heartbeatStop = false
        let t = Thread { [weak self] in
            var failures = 0
            while self?.shouldRunHeartbeat() == true {
                if let current = self?.newHeartbeat() {
                    var interval: UInt64 = 15
                    do {
                        while self?.shouldRunHeartbeat() == true {
                            try Self.call { err, len in rs_heartbeat_tick(current, &interval, err, len) }
                            failures = 0
                        }
                    } catch {
                        failures += 1
                        if failures == 1 { self?.onLog?("Heartbeat: \(error.localizedDescription)") }
                    }
                    rs_heartbeat_close(current)
                } else {
                    failures += 1
                }
                // Back off but keep trying for as long as the link lives.
                let wait = min(60.0, Double(failures) * 5)
                var waited = 0.0
                while waited < wait, self?.shouldRunHeartbeat() == true {
                    Thread.sleep(forTimeInterval: 0.5)
                    waited += 0.5
                }
            }
        }
        t.name = "RouteSim heartbeat"
        t.qualityOfService = .utility
        heartbeatThread = t
        t.start()
    }

    private func newHeartbeat() -> OpaquePointer? {
        queue.sync {
            guard let session, !isDead else { return nil }
            var hb: OpaquePointer?
            try? Self.call { err, len in rs_session_heartbeat(session, &hb, err, len) }
            return hb
        }
    }

    private func shouldRunHeartbeat() -> Bool {
        heartbeatLock.lock(); defer { heartbeatLock.unlock() }
        return !heartbeatStop && !isDead
    }

    func stopHeartbeat() {
        heartbeatLock.lock()
        heartbeatStop = true
        heartbeatThread = nil
        heartbeatLock.unlock()
    }

    /// Ends this link for good. The session closes once the running call is back.
    func giveUp() {
        stopHeartbeat()
        markDead()
        queue.async { [self] in closeSession() }
    }
}
