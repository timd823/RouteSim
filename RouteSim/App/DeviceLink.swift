import Foundation

struct DeviceError: LocalizedError {
    let message: String
    let code: Int32

    static let timeout = DeviceError(message: "Zeitüberschreitung – keine Antwort vom iPhone (LocalDevVPN an?)", code: -100)
    static let closed = DeviceError(message: "Verbindung geschlossen", code: -101)

    var errorDescription: String? { message }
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

/// One connection to the device's location simulation service.
///
/// Every blocking C call runs on this link's private serial queue. If a call hangs
/// (for example LocalDevVPN was switched off mid-request) the caller gets a timeout,
/// the link is marked dead and a fresh link with a fresh queue is used next time.
final class DeviceLink: @unchecked Sendable {
    let ip: String
    private let pairing: Data
    private let queue: DispatchQueue
    private var session: OpaquePointer?
    private let stateLock = NSLock()
    private var dead = false
    var isDead: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return dead
    }

    private var heartbeatThread: Thread?
    private let heartbeatLock = NSLock()
    private var heartbeatStop = false
    var onLog: (@Sendable (String) -> Void)?

    init(ip: String, pairing: Data) {
        self.ip = ip
        self.pairing = pairing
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

    /// Runs blocking work on the link queue with a timeout.
    func perform<T>(timeout: TimeInterval, _ work: @escaping (DeviceLink) throws -> T) async throws -> T {
        if isDead { throw DeviceError.closed }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = Once()
            queue.async { [self] in
                let result = Result { try work(self) }
                if once.claim() { cont.resume(with: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.claim() {
                    self?.markDead()
                    cont.resume(throwing: DeviceError.timeout)
                }
            }
        }
    }

    // MARK: - Operations (called on the link queue through perform)

    func openIfNeeded() throws {
        if session != nil { return }
        var out: OpaquePointer?
        let ip = self.ip
        try Self.withPairing(pairing) { p, n in
            try Self.call { err, len in rs_session_open(ip, p, n, &out, err, len) }
        }
        session = out
    }

    func setLocation(_ lat: Double, _ lon: Double) throws {
        // A link given up on must not move the device any more (e.g. after Stop).
        if isDead { closeSession(); throw DeviceError.closed }
        try openIfNeeded()
        do {
            try Self.call { err, len in rs_session_set_location(session, lat, lon, err, len) }
        } catch {
            closeSession()
            throw error
        }
    }

    func clearLocation() throws {
        try openIfNeeded()
        defer { closeSession() }
        try Self.call { err, len in rs_session_clear_location(session, err, len) }
    }

    func closeSession() {
        if let s = session {
            rs_session_close(s)
            session = nil
        }
    }

    func markDead() {
        stateLock.lock(); dead = true; stateLock.unlock()
    }

    // MARK: - Heartbeat (own thread, own connection)

    func startHeartbeat() {
        heartbeatLock.lock(); defer { heartbeatLock.unlock() }
        guard heartbeatThread == nil else { return }
        heartbeatStop = false
        let ip = self.ip, pairing = self.pairing
        let t = Thread { [weak self] in
            var failures = 0
            while self?.shouldRunHeartbeat() == true {
                var hb: OpaquePointer?
                do {
                    try Self.withPairing(pairing) { p, n in
                        try Self.call { err, len in rs_heartbeat_open(ip, p, n, &hb, err, len) }
                    }
                    failures = 0
                    var interval: UInt64 = 15
                    while self?.shouldRunHeartbeat() == true {
                        try Self.call { err, len in rs_heartbeat_tick(hb, &interval, err, len) }
                    }
                } catch {
                    failures += 1
                    self?.onLog?("Heartbeat: \(error.localizedDescription)")
                }
                if let hb { rs_heartbeat_close(hb) }
                // Back off but keep trying for as long as the link lives.
                let wait = min(30.0, Double(failures) * 3)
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

    // MARK: - Developer disk image (one-shot, no session needed)

    static func ddiMounted(ip: String, pairing: Data) throws -> Bool {
        rs_bridge_init(10)
        var mounted: Int32 = 0
        try withPairing(pairing) { p, n in
            try call { err, len in rs_ddi_status(ip, p, n, &mounted, err, len) }
        }
        return mounted != 0
    }

    static func mountDDI(ip: String, pairing: Data, image: Data, trustCache: Data, manifest: Data) throws {
        rs_bridge_init(60)
        defer { rs_bridge_init(10) }
        try withPairing(pairing) { p, n in
            try withPairing(image) { ip_, iN in
                try withPairing(trustCache) { tp, tN in
                    try withPairing(manifest) { mp, mN in
                        try call { err, len in
                            rs_ddi_mount(ip, p, n, ip_, iN, tp, tN, mp, mN, err, len)
                        }
                    }
                }
            }
        }
    }
}
