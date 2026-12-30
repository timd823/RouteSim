import CoreLocation
import Foundation
import RouteSimCore
import UIKit
import UserNotifications

enum ConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case reconnecting(attempt: Int, reason: String)

    var title: String {
        switch self {
        case .idle: return "Nicht verbunden"
        case .connecting: return "Verbinde…"
        case .connected: return "Verbunden"
        case .reconnecting(let n, _): return "Verbindung verloren – neuer Versuch \(n)"
        }
    }

    var isProblem: Bool {
        if case .reconnecting = self { return true }
        return false
    }
}

enum Activity: Equatable {
    case idle
    case fixed(Coordinate)
    case route(String)
}

/// Runs the simulation: steps the route, sends positions, keeps the connection alive
/// and reconnects forever until the user presses Stop. Nothing else ends a session.
@MainActor
final class LocationEngine: ObservableObject {
    @Published private(set) var connection: ConnectionState = .idle
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var sample: MotionSample?
    @Published private(set) var simulated: Coordinate?
    @Published private(set) var reported: CLLocation?
    @Published private(set) var lastError: String?
    @Published private(set) var log: [String] = []
    @Published private(set) var plan: RoutePlan?
    @Published var braking = false {
        didSet { simulator?.userBrake = braking }
    }

    var isRunning: Bool { activity != .idle }

    /// True when what iOS reports matches what we set (within 60 m).
    var isConfirmed: Bool {
        guard let r = reported, let s = simulated else { return false }
        // At high speed the report is a few seconds, and so a longer way, behind.
        let tolerance = 60 + 3 * (sample?.speed ?? 0)
        return Geo.distance(Coordinate(latitude: r.coordinate.latitude, longitude: r.coordinate.longitude), s) < tolerance
    }

    /// Speed in km/h that iOS hands to apps right now; nil when it reports none.
    var reportedSpeedKmh: Double? {
        guard let r = reported, r.speed >= 0, Date().timeIntervalSince(reportedAt) < 15 else { return nil }
        return r.speed * 3.6
    }

    private(set) var settings: AppSettings
    private let keeper = BackgroundKeeper()
    /// Pairing needs the app awake in the background as well, with or without a simulation.
    private var backgroundHeld = false
    private var link: DeviceLink?
    private var loop: Task<Void, Never>?
    private var loopID = 0
    private var simulator: MotionSimulator?
    private var fixed: Coordinate?
    private var failures = 0
    private var lostSince: Date?
    private var notifiedLoss = false
    private var lastIntentSave = Date.distantPast
    private var lastStep = Date()
    private var reportedAt = Date.distantPast
    // Sending the speed (see MotionFeed).
    private var feed = MotionFeed()
    private var motionFailures = 0
    /// This run goes on without speed because the iPhone did not accept or apply it.
    private var motionOff = false
    private var unconfirmedSince: Date?

    init(settings: AppSettings) {
        self.settings = settings
        keeper.onReportedLocation = { [weak self] loc in
            Task { @MainActor in
                self?.reported = loc
                self?.reportedAt = Date()
            }
        }
        keeper.onLog = { [weak self] msg in
            Task { @MainActor in self?.append(msg) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // The intent stays saved, so the next launch can resume it.
        }
    }

    func apply(settings new: AppSettings) {
        let audioChanged = new.backgroundAudio != settings.backgroundAudio
        let ipChanged = new.deviceIP != settings.deviceIP
        let motionChanged = new.sendSpeed != settings.sendSpeed || new.updateInterval != settings.updateInterval
        settings = new
        if motionChanged { resetMotion() }
        if audioChanged { keeper.setAudio(new.backgroundAudio || backgroundHeld) }
        if ipChanged { dropLink(reason: "Geräte-IP geändert") }
        if let sim = simulator, let mode = plan?.mode {
            var p = new.profile(for: mode)
            p.cruiseKmh = sim.profile.cruiseKmh
            sim.update(profile: p)
            sim.endBehavior = new.endBehavior
        }
    }

    func append(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        log.append("\(f.string(from: Date()))  \(line)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    // MARK: - Control

    func startFixed(_ c: Coordinate) {
        guard c.isValid else { return }
        simulator = nil
        plan = nil
        sample = nil
        braking = false
        fixed = c
        activity = .fixed(c)
        SimulationIntent(kind: .fixed, fixed: c, plan: nil).save()
        append(String(format: "Fester Standort %.5f, %.5f", c.latitude, c.longitude))
        ensureLoop()
    }

    func startRoute(_ newPlan: RoutePlan, cruiseKmh: Double, progress: Double = 0) {
        guard newPlan.path.points.count >= 2 else { return }
        var profile = settings.profile(for: newPlan.mode)
        profile.cruiseKmh = cruiseKmh
        let sim = MotionSimulator(plan: newPlan, profile: profile, endBehavior: settings.endBehavior)
        if progress > 0 { sim.seek(fraction: progress) }
        braking = false
        simulator = sim
        plan = newPlan
        fixed = nil
        resetMotion()
        sample = sim.currentSample()
        activity = .route(newPlan.name)
        lastStep = Date()
        SimulationIntent(kind: .route, fixed: nil, plan: newPlan, progress: progress).save()
        append("Route gestartet: \(newPlan.name) (\(String(format: "%.1f", newPlan.length / 1000)) km, \(newPlan.stops.count) Halte)")
        ensureLoop()
    }

    func setCruise(_ kmh: Double) {
        guard let sim = simulator else { return }
        var p = sim.profile
        p.cruiseKmh = kmh
        sim.update(profile: p)
    }

    /// The only way a session ends: clears the simulated location and disconnects.
    func stop() async {
        loop?.cancel()
        loop = nil
        loopID += 1
        let old = link
        link = nil
        activity = .idle
        simulator = nil
        plan = nil
        sample = nil
        fixed = nil
        braking = false
        SimulationIntent.clear()
        if !backgroundHeld { keeper.stop() }
        var cleared = false
        if let old {
            old.stopHeartbeat()
            cleared = (try? await old.perform(timeout: 15) { try $0.clearLocation() }) != nil
            old.markDead()
        }
        if !cleared, let pairing = PairingStore.load() {
            // Fresh connection just for clearing, so the real location really comes back.
            let fresh = DeviceLink(ip: settings.deviceIP, pairing: pairing, rpPortOverride: settings.rpPort)
            cleared = (try? await fresh.perform(timeout: 25) { try $0.clearLocation() }) != nil
            fresh.markDead()
        }
        simulated = nil
        connection = .idle
        lostSince = nil
        append(cleared ? "Gestoppt – echter Standort ist zurück." : "Gestoppt – Zurücksetzen nicht bestätigt (LocalDevVPN an?). Starte das iPhone notfalls neu.")
        lastError = cleared ? nil : "Echter Standort nicht bestätigt zurückgesetzt."
    }

    /// Called at launch: continue whatever was running before iOS ended the app.
    func resumeIfNeeded() {
        guard settings.autoResume, !isRunning, let intent = SimulationIntent.load() else { return }
        switch intent.kind {
        case .fixed:
            if let c = intent.fixed { append("Setze letzte Sitzung fort"); startFixed(c) }
        case .route:
            if let p = intent.plan {
                append("Setze letzte Route fort")
                startRoute(p, cruiseKmh: settings.speed(for: p.mode), progress: intent.progress)
            }
        }
    }

    /// Re-establishes the connection right away (e.g. after the app returns to the foreground).
    func nudge() {
        guard isRunning else { return }
        if link?.isDead == true { link = nil }
        ensureLoop()
    }

    func holdBackground(_ hold: Bool) {
        backgroundHeld = hold
        if hold {
            keeper.start(audio: true)
        } else if isRunning {
            keeper.start(audio: settings.backgroundAudio)
        } else {
            keeper.stop()
        }
    }

    /// A different pairing is stored now: reconnect with it if a simulation runs.
    func pairingChanged() {
        RemotePairingPort.invalidate()
        dropLink(reason: "andere Kopplung")
        failures = 0
        nudge()
    }

    /// First connection with a fresh pairing; returns what to tell the user.
    func connectAfterPairing() async -> String {
        // Let iOS finish saving its side of the pairing.
        await sleep(seconds: 1.5)
        for attempt in 1...3 {
            if let mounted = await checkDDI() {
                return mounted
                    ? "Verbindung klappt. Du kannst auf der Karte loslegen."
                    : "Verbindung klappt. Es fehlt noch das Developer Disk Image: im Tab „Verbindung“ auf „Herunterladen & mounten“ tippen."
            }
            if attempt < 3 { await sleep(seconds: 2) }
        }
        return "Gekoppelt, aber die Verbindung klappt noch nicht: \(lastError ?? "unbekannter Fehler"). Ist LocalDevVPN an? Danach „Status prüfen“ tippen."
    }

    // MARK: - Loop

    private func ensureLoop() {
        keeper.start(audio: settings.backgroundAudio || backgroundHeld)
        if loop == nil {
            loopID += 1
            let id = loopID
            loop = Task { [weak self] in await self?.run(id: id) }
        }
    }

    private func resetMotion() {
        feed = MotionFeed(lookahead: max(8, settings.updateInterval * 2 + 2))
        motionFailures = 0
        motionOff = false
        unconfirmedSince = nil
    }

    private func disableMotion(_ reason: String) {
        motionOff = true
        feed.reset()
        append("Tempo wird nicht mitgesendet: \(reason). Der Standort läuft normal weiter.")
    }

    /// Sends where the device should be. On a route iOS also gets the speed, if it can take it.
    private func send(_ target: Coordinate, over link: DeviceLink, timeout: TimeInterval) async throws {
        var giveUp: String?
        if let sim = simulator, settings.sendSpeed, !motionOff {
            let now = Date().timeIntervalSinceReferenceDate
            let current = sim.currentSample()
            if connection == .connected && !feed.needsLeg(for: current, at: now) { return }
            let leg = sim.leg(seconds: feed.lookahead)
            do {
                try await link.perform(timeout: max(timeout, 12)) { try $0.play(leg) }
                motionFailures = 0
                feed.markSent(current, at: now)
                return
            } catch {
                guard !Task.isCancelled else { throw error }
                motionFailures += 1
                if link.isDead { throw error }
                feed.reset()
                if (error as? DeviceError)?.code == DeviceError.noMotionCode {
                    giveUp = "dieses iPhone bietet den Dienst nicht an (iOS 27 und ein aktuelles Developer Disk Image nötig)"
                } else if motionFailures >= 3 {
                    giveUp = error.localizedDescription
                }
                // The location itself matters more than the speed: send it the plain way.
            }
        }
        try await link.perform(timeout: max(timeout, 8)) { try $0.setLocation(target.latitude, target.longitude) }
        // Only now is it clear that the connection is fine and just the speed is the problem.
        if let giveUp { disableMotion(giveUp) }
    }

    /// Accepted by the iPhone but not visible to apps? Then go back to the plain way.
    private func checkMotionArrives() {
        guard simulator != nil, settings.sendSpeed, !motionOff, !isConfirmed,
              let r = reported, r.horizontalAccuracy >= 0, r.horizontalAccuracy < 200, // not "approximate"
              Date().timeIntervalSince(reportedAt) < 5 else {
            unconfirmedSince = nil
            return
        }
        let since = unconfirmedSince ?? Date()
        unconfirmedSince = since
        if Date().timeIntervalSince(since) > 20 {
            unconfirmedSince = nil
            disableMotion("iOS hat die Fahrt nicht übernommen")
            // A new connection starts with the plain service again.
            dropLink(reason: "Standort ohne Tempo senden")
            connection = .connecting
        }
    }

    private func dropLink(reason: String) {
        link?.stopHeartbeat()
        link?.markDead()
        link = nil
        if isRunning { append("Verbindung neu aufbauen: \(reason)") }
    }

    private func currentLink() -> DeviceLink? {
        if let l = link, !l.isDead { return l }
        guard let pairing = PairingStore.load() else { return nil }
        let l = DeviceLink(ip: settings.deviceIP, pairing: pairing, rpPortOverride: settings.rpPort)
        l.onLog = { [weak self] msg in Task { @MainActor in self?.append(msg) } }
        link = l
        return l
    }

    private func run(id: Int) async {
        defer { if loopID == id { loop = nil } }
        // A stopped loop must never touch state again, even if a newer loop runs.
        func alive() -> Bool { !Task.isCancelled && loopID == id && isRunning }
        while alive() {
            let started = Date()
            guard let link = currentLink() else {
                fail("Noch nicht gekoppelt (Tab „Verbindung“).")
                await sleep(seconds: 3)
                continue
            }

            // Where should the device be now?
            let target: Coordinate
            if let sim = simulator {
                // Only advance while connected, so a dropout does not make the route jump.
                let now = Date()
                let dt = connection == .connected ? min(now.timeIntervalSince(lastStep), max(2, settings.updateInterval * 2)) : 0
                lastStep = now
                let s = dt > 0 ? sim.step(dt) : sim.currentSample()
                sample = s
                target = s.coordinate
                saveProgress(sim)
            } else if let f = fixed {
                target = f
            } else {
                break
            }

            if connection != .connected && !connection.isProblem { connection = .connecting }
            do {
                try await send(target, over: link, timeout: failures == 0 && connection == .connected ? 6 : 30)
                guard alive() else { break }
                if connection != .connected {
                    append("Verbunden mit \(settings.deviceIP)")
                    if notifiedLoss { notify(title: "RouteSim wieder verbunden", body: "Der simulierte Standort ist wieder aktiv.") }
                }
                connection = .connected
                link.startHeartbeat()
                simulated = target
                checkMotionArrives()
                failures = 0
                lostSince = nil
                notifiedLoss = false
                lastError = nil
            } catch {
                guard alive() else { break }
                if connection == .connected, let sim = simulator {
                    // Without us the iPhone drives on to the end of the last leg; go along, so
                    // the position does not jump back after the reconnect.
                    let coast = feed.coasting(at: started.timeIntervalSinceReferenceDate)
                    if coast > 0 { sample = sim.step(coast) }
                }
                feed.reset()
                failures += 1
                let msg = error.localizedDescription
                fail(msg)
                if (error as? DeviceError)?.code == DeviceError.timeout.code || failures >= 2 {
                    dropLink(reason: msg)
                }
                connection = .reconnecting(attempt: failures, reason: msg)
                if lostSince == nil { lostSince = Date() }
                if let since = lostSince, Date().timeIntervalSince(since) > 15, !notifiedLoss, settings.notifyOnConnectionLoss {
                    notifiedLoss = true
                    notify(title: "RouteSim: Verbindung verloren",
                           body: "Ist LocalDevVPN an? RouteSim versucht es weiter, bis du in der App auf Stopp tippst.")
                }
                // Exponential backoff, capped, never giving up.
                await sleep(seconds: min(10, pow(1.6, Double(min(failures, 8)))))
                continue
            }

            let interval: Double
            if let sim = simulator {
                interval = sim.isFinished ? settings.keepAliveInterval : settings.updateInterval
            } else {
                interval = settings.keepAliveInterval
            }
            let spent = Date().timeIntervalSince(started)
            await sleep(seconds: max(0.05, interval - spent))
        }
    }

    private func saveProgress(_ sim: MotionSimulator) {
        guard Date().timeIntervalSince(lastIntentSave) > 10, let p = plan else { return }
        lastIntentSave = Date()
        let fraction = sim.routeLength > 0 ? (sim.currentSample().distanceTravelled / sim.routeLength) : 0
        SimulationIntent(kind: .route, fixed: nil, plan: p, progress: fraction).save()
    }

    private func fail(_ msg: String) {
        if lastError != msg { append("Fehler: \(msg)") }
        lastError = msg
    }

    private func sleep(seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Developer disk image

    func checkDDI() async -> Bool? {
        guard let pairing = PairingStore.load() else { fail("Noch nicht gekoppelt."); return nil }
        let ip = settings.deviceIP, rpPort = settings.rpPort
        do {
            let mounted = try await DeviceLink.bounded(timeout: 45) {
                try DeviceLink.ddiMounted(ip: ip, pairing: pairing, rpPortOverride: rpPort)
            }
            if !isRunning { lastError = nil }
            append(mounted ? "Developer Disk Image ist gemountet." : "Developer Disk Image ist NICHT gemountet.")
            return mounted
        } catch {
            fail(error.localizedDescription)
            return nil
        }
    }

    func mountDDI(progress: @escaping @MainActor (String) -> Void) async -> Bool {
        guard let pairing = PairingStore.load() else { fail("Noch nicht gekoppelt."); return false }
        let ip = settings.deviceIP, rpPort = settings.rpPort
        do {
            let files = try await DDIDownloader.ensureFiles(progress: progress)
            progress("Mounte Image (kann eine Minute dauern)…")
            try await DeviceLink.bounded(timeout: 300) {
                try DeviceLink.mountDDI(ip: ip, pairing: pairing, rpPortOverride: rpPort, image: files.image,
                                        trustCache: files.trustCache, manifest: files.manifest)
            }
            append("Developer Disk Image gemountet.")
            return true
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }
}

/// Downloads the personalized developer disk image once and caches it.
enum DDIDownloader {
    static let base = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/")!
    static let names = ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"]

    struct Files { let image: Data; let trustCache: Data; let manifest: Data }

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DDI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    static func ensureFiles(progress: @escaping @MainActor (String) -> Void) async throws -> Files {
        var out: [Data] = []
        for name in names {
            let local = folder.appendingPathComponent(name)
            if let d = try? Data(contentsOf: local), d.count > 100 {
                out.append(d)
                continue
            }
            progress("Lade \(name)…")
            let (tmp, resp) = try await URLSession.shared.download(from: base.appendingPathComponent(name))
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                throw DeviceError(message: "Download von \(name) fehlgeschlagen (HTTP \(http.statusCode))", code: -2)
            }
            try? FileManager.default.removeItem(at: local)
            try FileManager.default.moveItem(at: tmp, to: local)
            out.append(try Data(contentsOf: local))
        }
        return Files(image: out[0], trustCache: out[1], manifest: out[2])
    }
}
