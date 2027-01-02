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
        case .reconnecting(let n, _): return "Keine Verbindung – neuer Versuch \(n)"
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
            if let simulator { saveProgress(simulator) }
        }
    }
    /// The route that starts by itself after this one.
    @Published private(set) var next: RoutePlan?
    /// Help with connecting over mobile data.
    @Published private(set) var mobileStep: MobileDataGuide.Step?
    /// After Stop: the iPhone has not confirmed that the real location is back.
    @Published private(set) var clearProblem = false
    @Published private(set) var permissionDenied = false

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
        guard let r = reported, r.speed >= 0, steadyTime() - reportedAt < 15 else { return nil }
        return r.speed * 3.6
    }

    private(set) var settings: AppSettings
    private let keeper = BackgroundKeeper()
    private let journal = Journal()
    /// Pairing needs the app awake in the background as well, with or without a simulation.
    private var backgroundHeld = false
    private var link: DeviceLink?
    private var loop: Task<Void, Never>?
    private var loopID = 0
    private var attemptSince = 0.0
    /// The current wait of the loop, and whether to skip the next one.
    private var pause: Task<Void, Never>?
    private var woken = false
    /// Setting back the real location after Stop. Nothing new is sent before that is over.
    private var clearing: Task<Void, Never>?
    private var simulator: MotionSimulator?
    private var fixed: Coordinate?
    private var failures = 0
    /// The last attempt did not even get a tunnel (and not just an answer of a service).
    private var tunnelFailed = false
    private var unanswered = 0
    private var vpnWaits = 0
    private var lostSince: Double?
    private var notifiedLoss = false
    private var savedProgress: SimulationIntent.Progress?
    private var progressSavedAt = 0.0
    private var guide = MobileDataGuide()
    private var network = NetworkWatch.Kind.unknown

    // Every time below is steadyTime().
    private var lastStep = 0.0
    private var lastTurn = 0.0
    /// Seconds that the iPhone still drives on by itself after the connection was lost.
    private var coastLeft = 0.0
    private var silentSince: Double?
    private var showsReal = false
    /// After several crashes in a row: time to reach the Stop button before connecting.
    private var holdUntil = 0.0
    private let launchedAt = steadyTime()
    private static let startsKey = "routesim.quickStarts"
    private var lastSent = 0.0
    private var lastCheck = 0.0
    private var reportedAt = -Double.infinity
    private var finishedAt: Double?
    /// Sends this often soon after a new connection: the end of the old one may arrive late.
    private var settling = 0

    // Sending the speed (see MotionFeed).
    private var feed = MotionFeed()
    private var motionFailures = 0
    /// Until then it goes on without speed because the iPhone did not accept or apply it.
    private var motionOffUntil = -Double.infinity
    /// A location for good goes through the plain service; the lasting one was not applied.
    private var plainOnly = false
    /// The location stays on the iPhone without an open connection.
    private var isLasting = false
    private var unconfirmedSince: Double?
    private var mismatches = 0

    private let live = DriveLiveActivity()
    private var times: TravelTimes?
    /// The way `times` belongs to.
    private var timesPlan: Polyline?
    private var timesTask: Task<Void, Never>?
    private var mounting = false

    init(settings: AppSettings) {
        self.settings = settings
        log = journal.load()
        permissionDenied = keeper.permissionDenied
        keeper.onReportedLocation = { [weak self] loc in
            Task { @MainActor in self?.received(loc) }
        }
        keeper.onPermission = { [weak self] in
            Task { @MainActor in self?.permissionDenied = self?.keeper.permissionDenied ?? false }
        }
        keeper.onLog = { [weak self] msg in
            Task { @MainActor in self?.append(msg) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.terminating() }
        }
    }

    /// The intent stays saved, so the next launch continues.
    private func terminating() {
        UserDefaults.standard.removeObject(forKey: Self.startsKey)
        guard isRunning else { return }
        if let simulator { saveProgress(simulator, always: true) }
        append("RouteSim wird beendet")
        if settings.notifyOnConnectionLoss { Sentinel.fire() }
    }

    private func received(_ location: CLLocation) {
        reported = location
        reportedAt = steadyTime()
        // Driving, iOS is often behind; then only a place that is not simulated at all counts.
        let real = location.sourceInformation?.isSimulatedBySoftware == false && !isConfirmed
        if !real { showsReal = false }
        guard isRunning, connection == .connected, stands || real, !isConfirmed, location.horizontalAccuracy >= 0,
              location.horizontalAccuracy < 200, steadyTime() - lastSent > 2 else { return }
        if real {
            if !showsReal { append("iOS zeigt den echten Standort, setze den simulierten sofort neu") }
            showsReal = true
            feed.reset()
        }
        // iOS shows another place although ours was accepted: send it again right away.
        wake()
    }

    func apply(settings new: AppSettings) {
        let audioChanged = new.backgroundAudio != settings.backgroundAudio
        let ipChanged = new.deviceIP != settings.deviceIP
        let motionChanged = new.sendSpeed != settings.sendSpeed || new.updateInterval != settings.updateInterval
        settings = new
        if motionChanged { resetMotion() }
        if audioChanged { keeper.setAudio(new.backgroundAudio || backgroundHeld) }
        if ipChanged { dropLink(reason: "Geräte-IP geändert") }
        if !new.notifyOnConnectionLoss { Sentinel.off() }
        if let sim = simulator, let mode = plan?.mode {
            var p = new.profile(for: mode)
            p.cruiseKmh = sim.profile.cruiseKmh
            if p != sim.profile {
                sim.update(profile: p)
                recomputeTimes()
            }
            sim.endBehavior = next == nil ? new.endBehavior : .stay
            if !new.trainTimetable { sim.leaveTimetable() }
        }
        startLiveActivityIfNeeded()
    }

    func append(_ line: String) {
        log.append(journal.add(line))
        if log.count > Journal.limit { log.removeFirst(log.count - Journal.limit) }
    }

    // MARK: - Control

    func startFixed(_ c: Coordinate) {
        guard c.isValid else { return }
        simulator = nil
        plan = nil
        sample = nil
        braking = false
        next = nil
        fixed = c
        activity = .fixed(c)
        live.end()
        recomputeTimes()
        resetMotion()
        SimulationIntent.clearNeeded = false
        clearProblem = false
        SimulationIntent(kind: .fixed, fixed: c).save()
        append(String(format: "Fester Standort %.5f, %.5f", c.latitude, c.longitude))
        ensureLoop()
    }

    /// `then`: a route that follows by itself, so that nothing jumps (first to the station, then
    /// the train). `progress`: goes on after a restart of the app.
    func startRoute(_ rawPlan: RoutePlan, then following: RoutePlan? = nil, progress: SimulationIntent.Progress? = nil) {
        var newPlan = settings.applied(to: rawPlan)
        guard newPlan.path.points.count >= 2 else { return }
        // A train from the history that has long arrived: same journey, starting now.
        if progress == nil, let t = newPlan.timetable, t.arrival < Date() { newPlan = newPlan.departing(at: Date()) }
        let sim = MotionSimulator(plan: newPlan, profile: settings.profile(for: newPlan),
                                  endBehavior: following == nil ? settings.endBehavior : .stay,
                                  followTimetable: settings.trainTimetable)
        // Goes on exactly where the iPhone stands. A train is late then, but it does not jump.
        if let progress {
            sim.seek(fraction: progress.current, returning: progress.returning, keepTimetable: true)
            // It had arrived and stayed. What the settings say by now is for the next drive.
            if progress.fraction >= 1 {
                sim.endBehavior = .stay
                sim.advance(1)
            }
        }
        simulator = nil
        braking = progress?.paused ?? false
        sim.userBrake = braking
        simulator = sim
        plan = newPlan
        next = following
        fixed = nil
        resetMotion()
        sample = sim.currentSample()
        finishedAt = nil
        activity = .route(newPlan.name)
        lastStep = steadyTime()
        SimulationIntent.clearNeeded = false
        clearProblem = false
        SimulationIntent(kind: .route, plan: newPlan, next: following).save()
        saveProgress(sim, always: true)
        append("Route gestartet: \(newPlan.name) (\(String(format: "%.1f", newPlan.length / 1000)) km, \(newPlan.stations.count) Halte, \(newPlan.signalCount) Ampeln\(sim.followsTimetable ? ", nach Fahrplan" : ""))")
        if progress == nil { live.end() }
        recomputeTimes()
        startLiveActivityIfNeeded()
        ensureLoop()
    }

    /// Speed limits that finished loading after the start.
    func adopt(_ rawPlan: RoutePlan) {
        let new = settings.applied(to: rawPlan)
        guard let sim = simulator, plan?.path == new.path, sim.adopt(new) else { return }
        plan = new
        SimulationIntent(kind: .route, plan: new, next: next).save()
        sim.update(profile: settings.profile(for: new))
        append("Tempolimits übernommen (\(new.speedZones?.count ?? 0) Abschnitte, \(new.signalCount) Ampeln)")
        recomputeTimes()
    }

    /// Does not wait for the departure: the whole timetable moves, the train stays as fast as the real one.
    func departNow() {
        guard let plan, simulator?.followsTimetable == true else { return }
        startRoute(plan.departing(at: Date()), then: next)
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
        return simulator?.plan.stops.contains { $0.isSignal && abs($0.distance - s.distanceTravelled) < 10 } ?? false
    }

    /// Where it is going; on the way back that is the start.
    var destinationName: String? { simulator?.isReturning == true ? plan?.startName ?? "Start" : plan?.endName }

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
        guard plan != nil, let s = sample else { return nil }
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
                     next: nextStation?.name ?? destinationName ?? "Ziel", nextArrival: nextStation == nil ? nil : nextArrival,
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
        guard !live.isActive, !live.wasDismissed else { return }
        let attributes = DriveActivityAttributes(isTrain: plan.mode == .train, destination: plan.endName ?? "Ziel")
        if live.adopt(attributes) { return live.update(state) }
        guard UIApplication.shared.applicationState != .background else { return }
        live.start(attributes, state: state)
    }

    private func updateLiveActivity() {
        if live.isActive, let state = liveState { live.update(state) }
    }

    /// The only way a session ends: clears the simulated location and disconnects.
    func stop() async {
        loop?.cancel()
        loop = nil
        loopID += 1
        pause?.cancel()
        let old = link
        link = nil
        activity = .idle
        connection = .idle
        simulator = nil
        plan = nil
        next = nil
        sample = nil
        fixed = nil
        braking = false
        setup = nil
        failures = 0
        tunnelFailed = false
        lostSince = nil
        notifiedLoss = false
        updateGuide()
        live.end()
        recomputeTimes()
        SimulationIntent.clear()
        SimulationIntent.lastAlive = nil
        SimulationIntent.clearNeeded = true
        Sentinel.off()
        await clear(using: old)
    }

    /// Sets back the real location. A start in the meantime waits for it, otherwise the late
    /// answer could hit the new location.
    private func clear(using old: DeviceLink?) async {
        let previous = clearing
        let task = Task {
            await previous?.value
            var cleared = false
            if let old {
                if old.hasTunnel { cleared = (try? await old.perform(timeout: 40) { try $0.clearLocation() }) != nil }
                old.giveUp()
            }
            if !cleared, !isRunning, LocalDevVPN.isUp(ip: settings.deviceIP) || !LocalDevVPN.isResponsible(for: settings.deviceIP),
               let fresh = newLink() {
                // Fresh connection just for clearing, so the real location really comes back.
                cleared = (try? await fresh.perform(timeout: 45) { try $0.clearLocation() }) != nil
                fresh.giveUp()
            }
            finishClearing(cleared)
        }
        clearing = task
        await task.value
        if clearing == task { clearing = nil }
    }

    private func finishClearing(_ cleared: Bool) {
        // Something new may have been started in the meantime.
        guard !isRunning else { return }
        if cleared { SimulationIntent.clearNeeded = false }
        clearProblem = !cleared
        simulated = nil
        if !backgroundHeld { keeper.stop() }
        append(cleared ? "Gestoppt – echter Standort ist zurück."
                       : "Gestoppt – Zurücksetzen nicht bestätigt (LocalDevVPN an?). RouteSim versucht es weiter, sobald es geht.")
        lastError = cleared ? nil : "Echter Standort nicht bestätigt zurückgesetzt."
    }

    /// Also for the button "Echten Standort wiederherstellen".
    func restoreRealLocation() async {
        guard !isRunning else { return }
        SimulationIntent.clear()
        SimulationIntent.clearNeeded = true
        await clear(using: nil)
    }

    /// After a Stop that the iPhone could not confirm: try again when something has changed.
    private func retryClearing() {
        guard !isRunning, clearing == nil, SimulationIntent.clearNeeded else { return }
        clearProblem = true
        guard LocalDevVPN.isUp(ip: settings.deviceIP) || !LocalDevVPN.isResponsible(for: settings.deviceIP) else { return }
        Task { await clear(using: nil) }
    }

    /// Called at launch: continue whatever was running before iOS ended the app.
    func resumeIfNeeded() {
        if let alive = SimulationIntent.lastAlive, SimulationIntent.load() != nil {
            append("RouteSim war beendet, zuletzt aktiv \(alive.formatted(date: .abbreviated, time: .standard))")
        }
        guard !isRunning else { return }
        guard let intent = SimulationIntent.load() else { return retryClearing() }
        guard settings.autoResume else {
            // The iPhone may still hold the location; the map offers to set it back.
            Sentinel.off()
            keeper.stop()
            clearProblem = true
            return
        }
        let starts = UserDefaults.standard.integer(forKey: Self.startsKey) + 1
        UserDefaults.standard.set(starts, forKey: Self.startsKey)
        if starts > 3 {
            append("RouteSim wurde mehrmals kurz nach dem Start beendet, verbinde erst in 15 s")
            holdUntil = steadyTime() + 15
        }
        switch intent.kind {
        case .fixed:
            if let c = intent.fixed { append("Setze letzte Sitzung fort"); startFixed(c) }
        case .route:
            if let p = intent.plan {
                append("Setze letzte Route fort")
                startRoute(p, then: intent.next, progress: SimulationIntent.Progress.load())
            }
        }
    }

    /// Something has changed (the app is in front again, the VPN came up): do not wait any longer.
    /// `restart` also gives up an attempt that is still waiting for an answer.
    func nudge(restart: Bool = false) {
        guard isRunning else { return retryClearing() }
        startLiveActivityIfNeeded()
        guard !mounting else { return }
        if connection != .connected {
            failures = 0
            vpnWaits = 0
            if restart, link?.hasTunnel != true, steadyTime() - attemptSince > 2 {
                loop?.cancel()
                loop = nil
                pause?.cancel()
                link?.giveUp()
                link = nil
                connection = .connecting
            }
        }
        ensureLoop()
    }

    /// Standing somewhere for good: the next drive can start here without stopping first.
    var canContinueFromHere: Bool {
        if case .fixed = activity { return true }
        return sample?.phase == .finished && next == nil
    }

    /// Where the iPhone is or will be as soon as it is connected.
    var place: Coordinate? { fixed ?? sample?.coordinate ?? simulated }

    /// Stands at one place until the user does something else.
    private var stands: Bool {
        guard simulator != nil else { return true }
        // The last piece of the route is over by now.
        return next == nil && finishedAt.map { steadyTime() - $0 > feed.lookahead + 2 } ?? false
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
        self.network = network
        updateGuide()
        prefetchDDI()
        guard !first else { return }
        RemotePairingPort.reset()
        if connection != .connected { nudge(restart: true) }
    }

    private func updateGuide() {
        let kind: MobileDataGuide.Network = network == .cellular ? .cellular : (network == .wifi ? .wifi : .none)
        let vpn = !LocalDevVPN.isResponsible(for: settings.deviceIP) || LocalDevVPN.isUp(ip: settings.deviceIP)
        // The tunnel is what has to be opened without mobile data. Everything else, like getting
        // the disk image ready, runs inside it and may even need the internet.
        let stands = connection == .connected || link?.hasTunnel == true
        guard guide.update(running: isRunning && (vpn || network != .cellular), connected: stands, tried: tunnelFailed && vpn, network: kind) else { return }
        mobileStep = guide.step
        switch guide.step {
        case .switchOn:
            append("Verbunden – mobile Daten können wieder an")
            notify(title: "RouteSim ist verbunden", body: "Du kannst die mobilen Daten jetzt wieder einschalten.", onlyInBackground: true)
        case .done:
            append("Mobile Daten sind wieder an, die Verbindung steht")
            Task {
                try? await Task.sleep(for: .seconds(6))
                guide.finish()
                mobileStep = guide.step
            }
        default: break
        }
    }

    /// A different pairing is stored now: reconnect with it if a simulation runs.
    func pairingChanged() {
        RemotePairingPort.reset()
        // A standing connection is not affected, and a new one may be impossible (mobile data).
        if connection != .connected { dropLink(reason: "andere Kopplung") }
        nudge(restart: true)
    }

    /// First connection with a fresh pairing; returns what to tell the user.
    func connectAfterPairing() async -> String {
        // Let iOS finish saving its side of the pairing.
        try? await Task.sleep(for: .seconds(1.5))
        for attempt in 1...3 {
            if var mounted = await checkDDI() {
                if !mounted && settings.autoMountDDI { mounted = await mountDDI { _ in } }
                return mounted
                    ? "Verbindung klappt. Du kannst auf der Karte loslegen."
                    : "Verbindung klappt. Es fehlt noch das Developer Disk Image: im Tab „Verbindung“ auf „Disk Image jetzt mounten“ tippen."
            }
            if attempt < 3 { try? await Task.sleep(for: .seconds(2)) }
        }
        if network == .cellular {
            return "Gekoppelt. Zum Verbinden die mobilen Daten kurz ausschalten: Setz auf der Karte einen Standort, RouteSim zeigt dir dann jeden Schritt."
        }
        return "Gekoppelt, aber die Verbindung klappt noch nicht: \(lastError ?? "unbekannter Fehler"). Ist LocalDevVPN an? Danach „Verbindung testen“ tippen."
    }

    // MARK: - Loop

    private func ensureLoop() {
        keeper.start(audio: settings.backgroundAudio || backgroundHeld)
        guard loop == nil else { return wake() }
        loopID += 1
        let id = loopID
        loop = Task { [weak self] in await self?.run(id: id) }
    }

    /// Waits, unless something happens before.
    private func sleep(seconds: Double) async {
        if woken || Task.isCancelled { woken = false; return }
        #if targetEnvironment(simulator)
        let wait = max(0, seconds) / SimulatedPhone.timeLapse
        #else
        let wait = max(0, seconds)
        #endif
        let task = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
        pause = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if pause == task { pause = nil }
        woken = false
    }

    private func wake() {
        woken = true
        pause?.cancel()
    }

    private func resetMotion() {
        feed = MotionFeed(lookahead: max(8, settings.updateInterval * 2 + 2))
        coastLeft = 0
        motionFailures = 0
        motionOffUntil = -.infinity
        plainOnly = false
        unconfirmedSince = nil
        mismatches = 0
    }

    private func disableMotion(_ reason: String, forGood: Bool = false) {
        motionOffUntil = forGood ? .infinity : steadyTime() + 300
        motionFailures = 0
        feed.reset()
        append("Tempo wird \(forGood ? "" : "vorerst ")nicht mitgesendet: \(reason). Der Standort läuft normal weiter.")
    }

    /// Sends where the device should be. On a route iOS also gets the speed, if it can take it.
    /// Returns false when it has to be tried again with the current position.
    private func send(_ target: Coordinate, over link: DeviceLink, timeout: TimeInterval) async throws -> Bool {
        try await link.perform(timeout: timeout) { try $0.openIfNeeded() }
        // Connecting took a while; the iPhone may have driven on meanwhile.
        let target = coastAlong() ?? target
        var giveUp: (reason: String, forGood: Bool)?
        if let sim = simulator, settings.sendSpeed, !stands, steadyTime() >= motionOffUntil {
            let now = steadyTime()
            let current = sim.currentSample()
            if connection == .connected && !feed.needsLeg(for: current, at: now) { return true }
            let leg = sim.leg(seconds: feed.lookahead)
            do {
                try await link.perform(timeout: 30) { try $0.play(leg) }
                motionFailures = 0
                isLasting = false
                lastSent = steadyTime()
                // A new route may have been started during the request.
                if sim === simulator {
                    feed.markSent(current, at: now)
                    saveProgress(sim, always: true, ahead: leg.isStandstill ? 0 : Polyline(leg.points).length)
                }
                return true
            } catch {
                guard !Task.isCancelled, link.hasTunnel else { throw error }
                motionFailures += 1
                if (error as? DeviceError)?.code == DeviceError.noMotionCode {
                    giveUp = ("dieses iPhone bietet den Dienst nicht an (iOS 27 und ein aktuelles Developer Disk Image nötig)", true)
                } else if motionFailures >= 4 {
                    giveUp = (error.localizedDescription, false)
                } else if motionFailures % 2 == 1, connection == .connected {
                    // The device still drives the last piece. Time has passed, so send a new one.
                    return false
                }
                // The location itself matters more than the speed: send it the plain way.
            }
        }
        // The plain service only holds the location while its connection lives: with the next drop
        // the real one would show for a moment. So only when iOS ignores the other one.
        let lasting = !plainOnly
        isLasting = try await link.perform(timeout: 90) { try $0.setLocation(target.latitude, target.longitude, lasting: lasting) }
        lastSent = steadyTime()
        // The iPhone stands there now. Not earlier: if this fails it still drives the last piece.
        feed.reset()
        // Only now is it clear that the connection is fine and just the speed is the problem.
        if let giveUp { disableMotion(giveUp.reason, forGood: giveUp.forGood) }
        return true
    }

    /// Follows the iPhone along the piece it drives without a connection. Returns the new place.
    @discardableResult
    private func coastAlong() -> Coordinate? {
        guard connection != .connected, coastLeft > 0, let sim = simulator else { return nil }
        let now = steadyTime()
        let dt = min(max(0, now - lastStep), coastLeft)
        lastStep = now
        coastLeft -= dt
        // The iPhone knows nothing of a break that began meanwhile.
        sim.userBrake = false
        let s = sim.advance(dt)
        sim.userBrake = braking
        sample = s
        return s.coordinate
    }

    /// Accepted by the iPhone but not visible to apps? Then try another way, in the same tunnel.
    private func checkArrives(over link: DeviceLink) {
        #if targetEnvironment(simulator)
        // The simulator is too slow to follow a time-lapse.
        if SimulatedPhone.timeLapse > 1 { return }
        #endif
        guard !isConfirmed, let r = reported, r.horizontalAccuracy >= 0, r.horizontalAccuracy < 200, // not "approximate"
              steadyTime() - reportedAt < 5 else {
            unconfirmedSince = nil
            if isConfirmed { mismatches = 0 }
            return
        }
        let since = unconfirmedSince ?? steadyTime()
        unconfirmedSince = since
        // A simulated place is probably ours and just late. Changing the service for that would
        // risk the location with the next lost connection.
        let late = r.sourceInformation?.isSimulatedBySoftware == true
        guard steadyTime() - since > (late ? 90 : 20) else { return }
        unconfirmedSince = nil
        mismatches += 1
        if simulator != nil, settings.sendSpeed, !stands, steadyTime() >= motionOffUntil {
            disableMotion("iOS hat die Fahrt nicht übernommen")
        } else if isLasting {
            plainOnly = true
            append("iOS zeigt einen anderen Standort, nehme den einfachen Dienst")
        } else if mismatches % 4 != 0 || network == .cellular {
            append("iOS zeigt einen anderen Standort, öffne den Dienst neu")
            Task { try? await link.perform(timeout: 30, fatal: false) { $0.resetServices() } }
        } else {
            dropLink(reason: "iOS übernimmt den Standort nicht")
        }
        wake()
    }

    private func dropLink(reason: String?) {
        link?.giveUp()
        link = nil
        isLasting = false
        guard isRunning else { return }
        if let reason { append("Verbindung neu aufbauen: \(reason)") }
        if connection == .connected { connection = .connecting }
    }

    private func newLink() -> DeviceLink? {
        guard let pairing = PairingStore.load() else { return nil }
        let l = DeviceLink(ip: settings.deviceIP, pairing: pairing, rpPortOverride: settings.rpPort)
        l.onLog = { [weak self] msg in Task { @MainActor in self?.append(msg) } }
        return l
    }

    private func currentLink() -> DeviceLink? {
        if let l = link, !l.isDead { return l }
        link = newLink()
        return link
    }

    private func run(id: Int) async {
        defer { if loopID == id { loop = nil } }
        // A stopped loop must never touch state again, even if a newer loop runs.
        func alive() -> Bool { !Task.isCancelled && loopID == id && isRunning }
        while let clearing, alive() { await clearing.value; if self.clearing == clearing { self.clearing = nil } }
        lastTurn = steadyTime()
        lastStep = steadyTime()
        while alive() {
            let started = steadyTime()
            housekeeping(at: started)
            if mounting {
                // The button in the tab "Verbindung" mounts right now, in the tunnel this loop
                // needs as well. The route waits.
                coastAlong()
                lastStep = max(lastStep, started)
                if connection == .idle { connection = .connecting }
                await sleep(seconds: 1)
                continue
            }
            if started < holdUntil {
                lastStep = started
                await sleep(seconds: 1)
                continue
            }

            // Where should the device be now?
            let target: Coordinate
            if let sim = simulator {
                // After a pause of the app go along as far as the device has driven on its own, no
                // further. The same goes for a lost connection, so that the route does not jump.
                coastAlong()
                let dt = connection == .connected ? min(started - lastStep, max(2, settings.updateInterval * 2, feed.coasting(at: lastStep))) : 0
                lastStep = max(lastStep, started)
                let s = dt > 0 ? sim.advance(dt) : sim.currentSample()
                sample = s
                target = s.coordinate
                if !sim.isFinished { finishedAt = nil } else if finishedAt == nil { finishedAt = started }
                saveProgress(sim)
                if sim.isFinished, let following = next {
                    // Too late for the train: take it as if it left now, so that nothing jumps.
                    let late = following.timetable.map { $0.departure < Date() } ?? false
                    startRoute(late ? following.departing(at: Date()) : following)
                    continue
                }
            } else if let f = fixed {
                target = f
            } else {
                break
            }

            updateArrival()
            updateLiveActivity()

            guard let link = currentLink() else {
                fail("Noch nicht gekoppelt (Tab „Verbindung“).")
                await sleep(seconds: 3)
                continue
            }
            if connection != .connected && !connection.isProblem { connection = .connecting }
            let vpnOff = connection != .connected && LocalDevVPN.isResponsible(for: settings.deviceIP)
                && !LocalDevVPN.isUp(ip: settings.deviceIP)
            if vpnOff, vpnWaits % 15 != 14 {
                // Nothing to connect to. Just look often whether it is back.
                vpnWaits += 1
                fail("LocalDevVPN ist aus.")
                updateGuide()
                noteLoss()
                await sleep(seconds: 2)
                continue
            }
            vpnWaits = vpnOff ? vpnWaits + 1 : 0
            attemptSince = started
            let sent: Bool
            do {
                sent = try await send(target, over: link, timeout: vpnOff ? 10 : 60)
                guard alive() else { break }
            } catch {
                guard alive() else { break }
                await failed(error, over: link, alive: alive)
                continue
            }
            unanswered = 0
            if sent { succeeded(at: target, over: link) }

            let interval: Double
            if !sent {
                interval = 0.1
            } else if settling > 0, stands {
                settling -= 1
                interval = 1.5
            } else if stands {
                // Held by the iPhone itself: asking rarely saves battery.
                interval = isLasting && isConfirmed ? max(8, settings.keepAliveInterval) : settings.keepAliveInterval
            } else {
                interval = settings.updateInterval
            }
            await sleep(seconds: min(interval, max(0.05, interval - (steadyTime() - started))))
        }
    }

    private func succeeded(at target: Coordinate, over link: DeviceLink) {
        if connection != .connected {
            append("Verbunden mit \(settings.deviceIP), Port \(RemotePairingPort.lastDescription), \(network.title)")
            if notifiedLoss { notify(title: "RouteSim wieder verbunden", body: "Der simulierte Standort ist wieder aktiv.") }
            settling = 3
            lastStep = steadyTime()
            coastLeft = 0
            connection = .connected
        }
        link.startHeartbeat()
        // A new start during the request: its own turn follows right away.
        if simulated != target { simulated = target }
        checkArrives(over: link)
        silentSince = nil
        failures = 0
        tunnelFailed = false
        lostSince = nil
        notifiedLoss = false
        if lastError != nil { lastError = nil }
        updateGuide()
    }

    private func failed(_ error: Error, over link: DeviceLink, alive: () -> Bool) async {
        let wasConnected = connection == .connected
        let silent = (error as? DeviceError)?.isSilence == true
        if !silent { silentSince = nil } else if silentSince == nil { silentSince = steadyTime() }
        if wasConnected, (error as? DeviceError)?.isHarmless == true {
            unanswered += 1
            if unanswered == 1 { append("Der iPhone-Dienst antwortet gerade nicht, frage weiter nach") }
            await sleep(seconds: 1)
            return
        }
        // Without us the iPhone drives on to the end of the last leg; go along, so that the
        // position does not jump after the reconnect, however long that takes.
        if wasConnected, simulator != nil { coastLeft = feed.coasting(at: lastStep) }
        feed.reset()
        failures += 1
        let msg = error.localizedDescription
        let tunnel = link.hasTunnel
        fail(msg)
        // Only the first time, otherwise nothing else is left in the log of a night.
        // Meanwhile another link may have taken over (mounting); that one stays.
        // Over mobile data a new tunnel may be impossible, so a standing one is kept.
        // Silence may end, so wait for some minutes before asking for a new one.
        let hopeless = silent ? steadyTime() - (silentSince ?? 0) > 240 : failures % 5 == 0 && network != .cellular && !mounting
        tunnelFailed = !tunnel || (silent && hopeless)
        if !tunnel || hopeless, self.link == nil || self.link === link {
            dropLink(reason: failures == 1 ? msg : nil)
        }
        connection = .reconnecting(attempt: failures, reason: msg)
        updateGuide()
        noteLoss()
        // The services are missing without the disk image. Ask in the tunnel that is there.
        if settings.autoMountDDI, tunnel, !silent, self.link === link, failures % 3 == 1 {
            let mounted = await mountIfMissing(over: link)
            guard alive() else { return }
            if mounted {
                failures = 0
                // The same tunnel goes on; a new one may be impossible on mobile data.
                append("Disk Image ist jetzt gemountet")
                resetMotion()
                connection = .connecting
                return
            }
        }
        // At once the first time, then more and more slowly, never giving up.
        await sleep(seconds: wasConnected ? 0.2 : min(10, pow(1.6, Double(min(failures, 8)))))
    }

    /// Tells the user after a while without a connection.
    private func noteLoss() {
        let now = steadyTime()
        let since = lostSince ?? now
        lostSince = since
        guard now - since > 15, !notifiedLoss, settings.notifyOnConnectionLoss else { return }
        notifiedLoss = true
        let vpn = LocalDevVPN.isUp(ip: settings.deviceIP) || !LocalDevVPN.isResponsible(for: settings.deviceIP)
        let help = !vpn ? "LocalDevVPN ist aus, bitte einschalten."
            : network == .cellular && tunnelFailed ? "Schalte die mobilen Daten kurz aus und wieder an, dann verbindet sich RouteSim neu."
            : "RouteSim versucht es weiter, bis du in der App auf Stopp tippst."
        notify(title: "RouteSim: Verbindung verloren", body: help)
    }

    /// Runs with every turn of the loop, does something only now and then.
    private func housekeeping(at now: Double) {
        if now - lastTurn > 90 {
            append("iOS hatte RouteSim \(Int(now - lastTurn)) s lang angehalten")
        }
        lastTurn = now
        guard now - lastCheck > 45 else { return }
        lastCheck = now
        if now - launchedAt > 60 { UserDefaults.standard.removeObject(forKey: Self.startsKey) }
        SimulationIntent.lastAlive = Date()
        keeper.check(locationIsStale: now - reportedAt > 120)
        if settings.notifyOnConnectionLoss { Sentinel.extend() }
    }

    /// `ahead`: metres that the iPhone goes on by itself from here.
    private func saveProgress(_ sim: MotionSimulator, always: Bool = false, ahead: Double? = nil) {
        // Pausing has to be saved at once. While a piece is being driven, it was saved with it.
        guard always || braking != savedProgress?.paused || steadyTime() - progressSavedAt > 10 else { return }
        if ahead == nil, coastLeft > 0 || feed.coasting(at: steadyTime()) > 0, var last = savedProgress {
            // The iPhone goes on to the end of its piece, whatever happens to the app.
            guard last.paused != braking else { return }
            last.paused = braking
            savedProgress = last
            last.save()
            return
        }
        let s = sim.currentSample(), length = max(sim.routeLength, 1)
        if ahead == nil, let last = savedProgress, !always, last.paused == braking, last.fraction == s.distanceTravelled / length { return }
        let new = SimulationIntent.Progress(fraction: s.distanceTravelled / length, end: (s.distanceTravelled + (ahead ?? 0)) / length,
                                            coast: ahead == nil ? 0 : feed.lookahead, at: Date(),
                                            returning: sim.isReturning, paused: braking)
        savedProgress = new
        progressSavedAt = steadyTime()
        new.save()
    }

    private func fail(_ msg: String) {
        if lastError != msg { append("Fehler: \(msg)") }
        lastError = msg
    }

    private func notify(title: String, body: String, onlyInBackground: Bool = false) {
        if onlyInBackground, UIApplication.shared.applicationState == .active { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // One place for all of them, otherwise they pile up over night.
        let req = UNNotificationRequest(identifier: "routesim.connection", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Developer disk image

    /// Work in the running tunnel if there is one; a second may be impossible on mobile data.
    private func withLink<T>(timeout: TimeInterval, _ work: @escaping (DeviceLink) throws -> T) async throws -> T {
        if let link, link.hasTunnel { return try await link.perform(timeout: timeout, fatal: false, work) }
        guard let own = newLink() else { throw DeviceError(message: "Noch nicht gekoppelt.", code: -3) }
        defer { own.giveUp() }
        try await own.perform(timeout: 45) { try $0.openIfNeeded() }
        return try await own.perform(timeout: timeout, work)
    }

    func checkDDI() async -> Bool? {
        do {
            let mounted = try await withLink(timeout: 30) { try $0.imageMounted() }
            if !isRunning { lastError = nil }
            append(mounted ? "Developer Disk Image ist gemountet." : "Developer Disk Image ist NICHT gemountet.")
            return mounted
        } catch {
            fail(error.localizedDescription)
            return nil
        }
    }

    /// True when the image was missing and is mounted now.
    private func mountIfMissing(over link: DeviceLink) async -> Bool {
        guard !mounting else { return false }
        let status = try? await link.perform(timeout: 30, fatal: false) { try $0.imageMounted() }
        guard status == false, isRunning else { return false }
        connection = .connecting
        return await mountDDI { _ in }
    }

    private var isOnline: Bool { network != .offline }

    /// The tunnel that is there, or a new one. Says so when mobile data is in the way.
    private func tunnelForMounting(progress: @escaping @MainActor (String) -> Void) async throws -> DeviceLink {
        if let link, link.hasTunnel { return link }
        if LocalDevVPN.isResponsible(for: settings.deviceIP), !LocalDevVPN.isUp(ip: settings.deviceIP) {
            throw DeviceError(message: "LocalDevVPN ist aus.", code: -4)
        }
        let until = steadyTime() + 180
        var asked = false
        while true {
            guard let new = newLink() else { throw DeviceError(message: "Noch nicht gekoppelt.", code: -3) }
            progress("Verbinde…")
            do {
                try await new.perform(timeout: 60) { try $0.openIfNeeded() }
                if let link, link.hasTunnel {
                    // The loop was faster, and its tunnel may already hold the location.
                    new.giveUp()
                    return link
                }
                if isRunning {
                    // The location goes on in this one.
                    link?.giveUp()
                    link = new
                }
                return new
            } catch {
                new.giveUp()
                guard network == .cellular || asked, steadyTime() < until else { throw error }
                asked = true
                if network == .cellular { progress("Schalte die mobilen Daten kurz aus…") }
                while network == .cellular {
                    guard steadyTime() < until else { throw error }
                    try await Task.sleep(for: .milliseconds(300))
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func waitForInternet(progress: @MainActor (String) -> Void) async throws {
        guard !isOnline else { return }
        progress("Schalte die mobilen Daten wieder ein…")
        let until = steadyTime() + 180
        while !isOnline, steadyTime() < until { try await Task.sleep(for: .milliseconds(300)) }
        try await Task.sleep(for: .seconds(1))
    }

    /// Has the files ready before they are needed: then there may be no internet.
    private func prefetchDDI() {
        guard isOnline, network != .unknown, settings.autoMountDDI, !DDIDownloader.isCached, PairingStore.load() != nil else { return }
        Task { _ = try? await DDIDownloader.ensureFiles { _ in } }
    }

    func mountDDI(progress tell: @escaping @MainActor (String) -> Void) async -> Bool {
        guard connection != .connected else { return true } // works only with the image
        guard !mounting else { tell("Läuft schon…"); return false }
        mounting = true
        setup = "Disk Image wird eingerichtet…"
        // Shown everywhere, because the user has to do something meanwhile.
        let progress: @MainActor (String) -> Void = { [weak self] text in
            self?.setup = text
            tell(text)
        }
        // The loop waits for this; it may take longer than the notification is planned ahead.
        let alive = Task {
            while !Task.isCancelled {
                if isRunning, settings.notifyOnConnectionLoss { Sentinel.extend() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
        defer {
            mounting = false
            setup = nil
            alive.cancel()
        }
        var own: DeviceLink?
        defer {
            if let own, own !== link {
                if isRunning, own.hasTunnel, link?.hasTunnel != true {
                    // Started in the meantime: the location can use this tunnel.
                    link?.giveUp()
                    link = own
                    wake()
                } else {
                    own.giveUp()
                }
            }
        }
        // A second try with fresh files, in case the stored ones are too old for this iOS.
        for attempt in 1...2 {
            let cached = DDIDownloader.isCached
            do {
                // While there is internet: for the tunnel it may have to go away for a moment.
                if !cached, isOnline { _ = try await DDIDownloader.ensureFiles(progress: progress) }
                let used: DeviceLink
                if let own, own.hasTunnel { used = own } else { used = try await tunnelForMounting(progress: progress) }
                own = used
                used.startHeartbeat()
                updateGuide()
                if try await !used.perform(timeout: 30, fatal: false, { try $0.imageMounted() }) {
                    if !DDIDownloader.isCached { try await waitForInternet(progress: progress) }
                    let files = try await DDIDownloader.ensureFiles(progress: progress)
                    let mount = { (link: DeviceLink) in
                        try link.mount(image: files.image, trustCache: files.trustCache, manifest: files.manifest)
                    }
                    progress("Disk Image wird gemountet…")
                    let wasOnline = isOnline
                    do {
                        try await used.perform(timeout: 300, mount)
                    } catch {
                        // Apple has to sign the image for this iPhone once, over the internet.
                        guard !wasOnline || !isOnline, used.hasTunnel else { throw error }
                        try await waitForInternet(progress: progress)
                        progress("Disk Image wird gemountet…")
                        try await used.perform(timeout: 300, mount)
                    }
                }
                append("Developer Disk Image gemountet.")
                return true
            } catch {
                if Task.isCancelled { return false }
                fail(error.localizedDescription)
                // Only when the iPhone itself turned the image down. Without internet the stored
                // one is the only one there is. 1 and 109 are connection errors.
                guard cached, attempt == 1, let e = error as? DeviceError, e.code > 1, e.code != 109,
                      await DDIDownloader.canDownload() else { return false }
                DDIDownloader.clear()
            }
        }
        return false
    }
}
