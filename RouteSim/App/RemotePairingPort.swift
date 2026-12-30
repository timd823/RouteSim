import Foundation
import Network

/// Finds the port of the iPhone's own `_remotepairing._tcp` service, which StikDebug-style
/// (RemotePairing) pairing files connect to. The port changes now and then, so it is
/// looked up via Bonjour, cached, and looked up again after a failed connection.
/// Falls back to 49152 when nothing is found, like StikDebug.
final class RemotePairingPort: @unchecked Sendable {
    static let fallback: UInt16 = UInt16(RS_RP_DEFAULT_PORT)

    private static let cacheLock = NSLock()
    private static var cached: UInt16?
    private static var lastSource = "noch nicht gesucht"

    /// Description of the last choice, for the log ("49153 (Bonjour)").
    static var lastDescription: String {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return lastSource
    }

    /// Blocking; call from a background queue. `manual` > 0 wins.
    static func resolve(manual: UInt16, timeout: TimeInterval = 4) -> UInt16 {
        if manual > 0 {
            record(manual, "manuell", cache: false)
            return manual
        }
        cacheLock.lock()
        if let c = cached { cacheLock.unlock(); return c }
        cacheLock.unlock()

        let worker = RemotePairingPort()
        let port = worker.discover(timeout: timeout)
        if let port {
            record(port, "Bonjour", cache: true)
            return port
        }
        record(fallback, "Standard", cache: false)
        return fallback
    }

    /// Forget the cached port so the next connection looks it up again.
    static func invalidate() {
        cacheLock.lock(); cached = nil; cacheLock.unlock()
    }

    private static func record(_ port: UInt16, _ source: String, cache: Bool) {
        cacheLock.lock()
        if cache { cached = port }
        lastSource = "\(port) (\(source))"
        cacheLock.unlock()
    }

    // MARK: - Discovery

    private let queue = DispatchQueue(label: "routesim.remotepairing.discovery")
    private let done = DispatchSemaphore(value: 0)
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var selectedLoopback = false
    private var hasSelection = false
    private var port: UInt16?
    private var finished = false

    private func discover(timeout: TimeInterval) -> UInt16? {
        queue.async { self.start() }
        _ = done.wait(timeout: .now() + timeout)
        return queue.sync {
            finish()
            return port
        }
    }

    private func start() {
        guard !finished else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.finished else { return }
            let candidates: [(NWEndpoint, Bool)] = results.compactMap { result in
                guard case .service = result.endpoint else { return nil }
                return (result.endpoint, result.interfaces.contains { $0.name.hasPrefix("lo") })
            }
            // Prefer the iPhone's own service on the loopback interface.
            guard let pick = candidates.first(where: { $0.1 }) ?? candidates.first else { return }
            if self.hasSelection && (self.selectedLoopback || !pick.1) { return }
            self.hasSelection = true
            self.selectedLoopback = pick.1
            self.connection?.cancel()
            let connection = NWConnection(to: pick.0, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                switch state {
                case .ready, .waiting: self.takePort(from: connection)
                case .failed: self.finish()
                default: break
                }
            }
            connection.pathUpdateHandler = { [weak self, weak connection] path in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                if path.status == .satisfied { self.takePort(from: connection) }
            }
            connection.start(queue: self.queue)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
        }
        browser.start(queue: queue)
    }

    private func takePort(from connection: NWConnection) {
        guard case .hostPort(_, let p) = connection.currentPath?.remoteEndpoint, p.rawValue != 0 else { return }
        port = p.rawValue
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        connection?.cancel()
        done.signal()
    }
}
