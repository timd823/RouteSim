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
    /// What is being set up on the iPhone right now, e.g. the developer disk image.
    @Published private(set) var setup: String?
    /// Expected arrival at the destination and the next station.
    @Published private(set) var arrival: Date?
    @Published private(set) var nextArrival: Date?
    @Published var braking = false {
        didSet {
            simulator?.userBrake = braking
            updateLiveActivity()
        }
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
    private let live = DriveLiveActivity()
    private var times: TravelTimes?
    /// The way `times` belongs to.
    private var timesPlan: Polyline?
    private var timesTask: Task<Void, Never>?
    private var mounting = false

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
            if p != sim.profile {
                sim.update(profile: p)
                recomputeTimes()
            }
            sim.endBehavior = new.endBehavior
            if !new.trainTimetable { sim.leaveTimetable() }
        }
        startLiveActivityIfNeeded()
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
        live.end()
        recomputeTimes()
        SimulationIntent(kind: .fixed, fixed: c, plan: nil).save()
        append(String(format: "Fester Standort %.5f, %.5f", c.latitude, c.longitude))
        ensureLoop()
    }

    func startRoute(_ rawPlan: RoutePlan, progress: Double = 0) {
        var newPlan = settings.applied(to: rawPlan)
        guard newPlan.path.points.count >= 2 else { return }
        // A train from the history that has long arrived: same journey, starting now.
        if progress == 0, let t = newPlan.timetable, t.arrival < Date() { newPlan = newPlan.departing(at: Date()) }
        let sim = MotionSimulator(plan: newPlan, profile: settings.profile(for: newPlan),
                                  endBehavior: settings.endBehavior, followTimetable: settings.trainTimetable)
        // On the timetable the clock says where the train is.
        if progress > 0 && !sim.followsTimetable { sim.seek(fraction: progress) }
        braking = false
        simulator = sim
        plan = newPlan
        fixed = nil
        resetMotion()
        sample = sim.currentSample()
        activity = .route(newPlan.name)
        lastStep = Date()
        SimulationIntent(kind: .route, fixed: nil, plan: newPlan, progress: progress).save()
        append("Route gestartet: \(newPlan.name) (\(String(format: "%.1f", newPlan.length / 1000)) km, \(newPlan.stations.count) Halte, \(newPlan.signalCount) Ampeln\(sim.followsTimetable ? ", nach Fahrplan" : ""))")
        live.end()
        recomputeTimes()
        startLiveActivityIfNeeded()
        ensureLoop()
    }

    /// Speed limits that finished loading after the start.
    func adopt(_ rawPlan: RoutePlan) {
        let new = settings.applied(to: rawPlan)
        guard let sim = simulator, plan?.path == new.path, sim.adopt(new) else { return }
        plan = new
        sim.update(profile: settings.profile(for: new))
        append("Tempolimits übernommen (\(new.speedZones?.count ?? 0) Abschnitte, \(new.signalCount) Ampeln)")
        recomputeTimes()
    }

    /// Does not wait for the departure: the whole timetable moves, the train stays as fast as the real one.
    func departNow() {
        guard let plan, simulator?.followsTimetable == true else { return }
        startRoute(plan.departing(at: Date()))
    }

    func setCruise(_ kmh: Double) {
        guard let sim = simulator else { return }
        var p = sim.profile
        p.cruiseKmh = kmh
        sim.update(profile: p)
        recomputeTimes()
    }

    // MARK: - Arrival times and Live Activity

    private func recomputeTimes() {
        timesTask?.cancel()
        // After a change of speed the old times stay visible until the new ones are ready.
        if timesPlan != plan?.path {
            timesPlan = plan?.path
            times = nil
            arrival = nil
            nextArrival = nil
        }
        guard let plan, let profile = simulator?.profile else { return }
        timesTask = Task { [weak self] in
            // The speed slider changes many times in a row.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { TravelTimes(plan: plan, profile: profile) }.value
            guard !Task.isCancelled, let self else { return }
            self.times = result
            self.updateArrival()
            self.updateLiveActivity()
        }
    }

    /// Next real station; traffic lights are not worth mentioning.
    var nextStation: RouteStop? {
        guard let s = sample else { return nil }
        if let next = s.nextStop, !next.isSignal { return next }
        guard s.lap == 0 else { return nil }
        return plan?.stations.first { $0.distance > s.distanceTravelled + 1 }
    }

    /// Standing at a red light, not at a station.
    var isAtSignal: Bool {
        guard let s = sample, s.phase == .dwelling else { return false }
        return plan?.stops.contains { $0.isSignal && abs($0.distance - s.distanceTravelled) < 10 } ?? false
    }

    private func updateArrival() {
        guard let s = sample, let plan, s.phase != .finished, s.lap == 0 else {
            if arrival != nil { arrival = nil }
            if nextArrival != nil { nextArrival = nil }
            return
        }
        var end: Date?, next: Date?
        if simulator?.followsTimetable == true, let t = plan.timetable {
            let delay = simulator?.delay ?? 0
            end = max(t.arrival + delay, Date())
            next = nextStation == nil ? nil : (s.plannedArrival ?? nextStation?.arrival).map { $0 + delay }
        } else if let times {
            let wait = s.phase == .dwelling ? s.dwellRemaining : 0
            end = Date().addingTimeInterval(times.remaining(from: s.distanceTravelled) + wait)
            next = nextStation.map { Date().addingTimeInterval(times.seconds(from: s.distanceTravelled, to: $0.distance) + wait) }
        }
        // Small corrections would make the display restless.
        func settle(_ old: Date?, _ new: Date?) -> Date? {
            if let old, let new, abs(old.timeIntervalSince(new)) < 20 { return old }
            return new
        }
        let a = settle(arrival, end), n = settle(nextArrival, next)
        if a != arrival { arrival = a }
        if n != nextArrival { nextArrival = n }
    }

    private var liveState: DriveActivityAttributes.ContentState? {
        guard let plan, let s = sample else { return nil }
        let total = s.distanceTravelled + s.distanceRemaining
        let status: String
        if connection != .connected { status = connection == .connecting ? "Verbinde…" : "Keine Verbindung" } else {
            switch s.phase {
            case .accelerating, .cruising: status = braking ? "Bremst" : "Fährt"
            case .braking: status = "Bremst"
            case .dwelling:
                if let t = s.plannedDeparture { status = "Ab \(clockTime(t))" } else { status = isAtSignal ? "Rote Ampel" : "Hält" }
            case .stoppedByUser: status = "Angehalten"
            case .finished: status = "Angekommen"
            }
        }
        let limit = s.speedLimit.flatMap { $0 < SpeedZone.unlimited ? Int($0) : nil }
        return .init(speed: Int(s.speedKmh.rounded()), limit: limit, status: status,
                     next: nextStation?.name ?? plan.endName ?? "Ziel", nextArrival: nextStation == nil ? nil : nextArrival,
                     arrival: arrival, progress: total > 0 ? s.distanceTravelled / total : 0,
                     paused: braking, finished: s.phase == .finished)
    }

    /// Only car and train drives. iOS allows starting it only in the foreground.
    func startLiveActivityIfNeeded() {
        guard settings.liveActivity, let plan, plan.mode == .driving || plan.mode == .train, let state = liveState else {
            live.end()
            return
        }
        // Swiped away: do not bring it back during this drive.
        guard !live.isActive, !live.wasDismissed, UIApplication.shared.applicationState != .background else { return }
        live.start(DriveActivityAttributes(isTrain: plan.mode == .train, destination: plan.endName ?? "Ziel"), state: state)
    }

    private func updateLiveActivity() {
        if live.isActive, let state = liveState { live.update(state) }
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
        setup = nil
        live.end()
        recomputeTimes()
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
        // Something new may have been started in the meantime.
        guard !isRunning else { return }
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
                startRoute(p, progress: intent.progress)
            }
        }
    }

    /// Re-establishes the connection right away (e.g. after the app returns to the foreground).
    func nudge() {
        guard isRunning else { return }
        startLiveActivityIfNeeded()
        guard !mounting else { return }
        if connection != .connected {
            // Do not sit out the pause between two attempts.
            loop?.cancel()
            loop = nil
            failures = 0
            link?.stopHeartbeat()
            link?.markDead()
            link = nil
            connection = .connecting
        } else if link?.isDead == true {
            link = nil
        }
        ensureLoop()
    }

    /// Standing somewhere for good: the next drive can start here without stopping first.
    var canContinueFromHere: Bool {
        if case .fixed = activity { return true }
        return sample?.phase == .finished
    }

    /// iOS is still going to ask for the location permission.
    var permissionPending: Bool { keeper.permissionPending }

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

    /// Wi-Fi, mobile data or airplane mode changed. A running connection usually survives that
    /// (it stays inside the iPhone); if it did not, connect again right away.
    func networkChanged(to network: NetworkWatch.Kind, first: Bool) {
        append("Netz: \(network.title)")
        guard !first else { return }
        RemotePairingPort.reset()
        if isRunning && connection != .connected { nudge() }
    }

    /// A different pairing is stored now: reconnect with it if a simulation runs.
    func pairingChanged() {
        RemotePairingPort.reset()
        dropLink(reason: "andere Kopplung")
        failures = 0
        nudge()
    }

    /// First connection with a fresh pairing; returns what to tell the user.
    func connectAfterPairing() async -> String {
        // Let iOS finish saving its side of the pairing.
        await sleep(seconds: 1.5)
        for attempt in 1...3 {
            if var mounted = await checkDDI() {
                if !mounted && settings.autoMountDDI { mounted = await mountDDI { _ in } }
                return mounted
                    ? "Verbindung klappt. Du kannst auf der Karte loslegen."
                    : "Verbindung klappt. Es fehlt noch das Developer Disk Image: im Tab „Verbindung“ auf „Herunterladen & mounten“ tippen."
            }
            if attempt < 3 { await sleep(seconds: 2) }
        }
        return "Gekoppelt, aber die Verbindung klappt noch nicht: \(lastError ?? "unbekannter Fehler"). Ist LocalDevVPN an? Danach „Verbindung testen“ tippen."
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

            updateArrival()
            updateLiveActivity()

            if connection != .connected && !connection.isProblem { connection = .connecting }
            let vpnOff = connection != .connected && LocalDevVPN.isResponsible(for: settings.deviceIP)
                && !LocalDevVPN.isUp(ip: settings.deviceIP)
            do {
                try await send(target, over: link, timeout: failures == 0 && connection == .connected ? 6 : (vpnOff ? 8 : 30))
                guard alive() else { break }
                if connection != .connected {
                    append("Verbunden mit \(settings.deviceIP), Port \(RemotePairingPort.lastDescription)")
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
                if settings.autoMountDDI, !vpnOff, failures == 1 || failures % 6 == 0 {
                    let mounted = await mountIfMissing()
                    guard alive() else { break }
                    if mounted {
                        failures = 0
                        dropLink(reason: "Disk Image ist jetzt gemountet")
                        resetMotion()
                        connection = .connecting
                        continue
                    }
                }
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

    /// True when the image was missing and is mounted now.
    private func mountIfMissing() async -> Bool {
        guard let pairing = PairingStore.load(), !mounting else { return false }
        let ip = settings.deviceIP, rpPort = settings.rpPort
        let status = try? await DeviceLink.bounded(timeout: 20) {
            try DeviceLink.ddiMounted(ip: ip, pairing: pairing, rpPortOverride: rpPort)
        }
        guard status == false, isRunning else { return false }
        setup = "Disk Image wird eingerichtet…"
        connection = .connecting
        let ok = await mountDDI { [weak self] in self?.setup = $0 }
        setup = nil
        return ok
    }

    func mountDDI(progress: @escaping @MainActor (String) -> Void) async -> Bool {
        guard let pairing = PairingStore.load() else { fail("Noch nicht gekoppelt."); return false }
        guard !mounting else { progress("Läuft schon…"); return false }
        mounting = true
        defer { mounting = false }
        let ip = settings.deviceIP, rpPort = settings.rpPort
        // A second try with fresh files, in case the stored ones are too old for this iOS.
        for attempt in 1...2 {
            let cached = DDIDownloader.isCached
            do {
                let files = try await DDIDownloader.ensureFiles(progress: progress)
                progress("Disk Image wird gemountet…")
                try await DeviceLink.bounded(timeout: 300) {
                    try DeviceLink.mountDDI(ip: ip, pairing: pairing, rpPortOverride: rpPort, image: files.image,
                                            trustCache: files.trustCache, manifest: files.manifest)
                }
                append("Developer Disk Image gemountet.")
                return true
            } catch {
                fail(error.localizedDescription)
                guard cached, attempt == 1, (error as? DeviceError)?.code != DeviceError.timeout.code else { return false }
                DDIDownloader.clear()
            }
        }
        return false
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

    static var isCached: Bool {
        names.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    static func clear() {
        for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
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
            progress("Disk Image wird geladen…")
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
