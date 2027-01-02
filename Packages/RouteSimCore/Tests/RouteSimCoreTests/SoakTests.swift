import XCTest
@testable import RouteSimCore

/// Days and weeks of driving in a few minutes, with random routes, clocks and interruptions.
/// Everything is seeded, so a failure can be repeated. Short by default; SOAK=1 runs the long
/// version. Every scenario prints one line starting with "SOAK ".
final class SoakTests: XCTestCase {
    private static let long = ProcessInfo.processInfo.environment["SOAK"] == "1"
    private func n(_ short: Int, _ long: Int) -> ClosedRange<UInt64> { 1...UInt64(Self.long ? long : short) }

    private func report(_ what: String, _ hours: Double, _ result: String) {
        print("SOAK \(what) | \(hours < 100 ? String(format: "%.1f h", hours) : String(format: "%.0f days", hours / 24)) | \(result)")
    }
    private func f(_ x: Double) -> String { String(format: "%.1f", x) }

    // MARK: Random input

    struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 ^ 0xD1B54A32D192ED03 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func d(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &self) }
        mutating func i(_ a: Int, _ b: Int) -> Int { Int.random(in: a...b, using: &self) }
        mutating func chance(_ p: Double) -> Bool { d(0, 1) < p }
        mutating func pick<T>(_ x: [T]) -> T { x[i(0, x.count - 1)] }
    }

    final class Clock { var t = Date(timeIntervalSince1970: 1_800_000_000) }

    /// From centimetres to 180 km, with duplicates, crossings and turns on the spot, also
    /// across the 180th meridian, at the equator and far north.
    private func route(_ r: inout Random) -> Polyline {
        let c = r.pick([(52.5, 13.4), (0.0, 0.0), (-17.0, 179.99), (65.0, -179.995), (-33.0, -70.0), (78.2, 15.6)])
        var p = Coordinate(latitude: c.0, longitude: c.1), b = r.d(0, 360), out = [p]
        let scale = r.pick([0.5, 5, 50, 500, 3000])
        for _ in 0..<r.i(1, 60) {
            switch r.i(0, 9) {
            case 0: out.append(p); continue
            case 1: b += 180
            case 2: b += r.d(-170, 170)
            default: b += r.d(-25, 25)
            }
            p = Geo.destination(from: p, bearing: b, distance: r.d(0.02, 1) * scale)
            out.append(p)
        }
        out.append(Geo.destination(from: p, bearing: b, distance: 1))
        return Polyline(out)
    }

    private func zones(_ r: inout Random, _ length: Double) -> [SpeedZone] {
        var s = 0.0, out: [SpeedZone] = []
        for _ in 0..<r.i(1, 8) { out.append(.init(start: s, kmh: r.pick([7, 30, 50, 100, SpeedZone.unlimited]))); s += r.d(0, length / 3) }
        return out
    }

    private func plan(_ r: inout Random, _ mode: TravelMode? = nil) -> RoutePlan {
        let path = route(&r)
        var stops: [RouteStop] = []
        if r.chance(0.7) {
            for k in 0..<r.i(0, 12) {
                var s = r.d(0, path.length)
                if r.chance(0.1) { s = 0 } else if r.chance(0.1) { s = path.length }
                else if let l = stops.last, r.chance(0.3) { s = l.distance + r.d(0, 3) }
                stops.append(RouteStop(id: k, name: "S\(k)", coordinate: path.coordinate(at: s), distance: s,
                                       dwell: r.chance(0.5) ? r.d(0, 60) : nil, signal: r.chance(0.3) ? true : nil))
            }
        }
        var p = RoutePlan(name: "p", mode: mode ?? r.pick(TravelMode.allCases), path: path, stops: stops)
        if r.chance(0.5) { p.speedZones = zones(&r, path.length) }
        return p
    }

    private func profile(_ r: inout Random, _ mode: TravelMode) -> MotionProfile {
        var p = mode.defaultProfile
        if r.chance(0.5) { p.cruiseKmh = r.d(mode.speedRangeKmh.lowerBound, mode.speedRangeKmh.upperBound) }
        if r.chance(0.3) { p.lateralAcceleration *= r.d(0.5, 2) }
        if r.chance(0.3) { p.speedVariation = 0 }
        if r.chance(0.1) { p.cruiseKmh = r.pick([.nan, -5, 1e9, 0, .infinity]) }
        return p
    }

    private func dt(_ r: inout Random) -> Double {
        if r.chance(0.01) { return r.pick([0, .nan, -3, 1e6, .infinity, -.infinity]) }
        return r.chance(0.2) ? r.d(0.05, 0.3) : r.d(0.3, 5)
    }
    private func real(_ dt: Double) -> Double { dt.isFinite ? min(5, max(0, dt)) : 0 }

    /// Stations in straight line; times in whole minutes like a real timetable.
    private func train(_ r: inout Random, start: Date, gap: ClosedRange<Double>, kmh: ClosedRange<Double>, stations: Int) -> RoutePlan {
        let a = Coordinate(latitude: 52, longitude: 8)
        var s = 0.0, t = start, stops: [RouteStop] = [], points = [a]
        for k in 0...stations {
            let d = r.d(gap.lowerBound, gap.upperBound)
            s += d
            points.append(Geo.destination(from: points[k], bearing: 80, distance: d))
            t = Date(timeIntervalSince1970: ((t.timeIntervalSince1970 + d / (r.d(kmh.lowerBound, kmh.upperBound) / 3.6)) / 60).rounded(.up) * 60)
            if k < stations {
                stops.append(RouteStop(id: k, name: "H\(k)", coordinate: points[k + 1], distance: s, arrival: t, departure: t + Double(r.i(0, 3)) * 60))
                t = stops[k].departure!
            }
        }
        var p = RoutePlan(name: "RE", mode: .train, path: Polyline(points), stops: stops)
        p.timetable = Timetable(departure: start, arrival: t)
        return p
    }

    // MARK: What must always hold

    /// One step: valid, never backwards, never further than the speed allows.
    @discardableResult
    private func step(_ sim: MotionSimulator, _ dt: Double, _ what: @autoclosure () -> String) -> MotionSample {
        let a = sim.currentSample(), b = sim.step(dt), t = real(dt)
        if !(b.coordinate.isValid && b.speed >= 0 && b.speed < 120 && b.course.isFinite && b.distanceTravelled.isFinite
            && b.distanceRemaining.isFinite && b.dwellRemaining.isFinite) { XCTFail("invalid \(b) \(what())") }
        let moved = Geo.distance(a.coordinate, b.coordinate)
        // "Von vorne" jumps back to the start on purpose.
        if !(b.lap != a.lap && sim.endBehavior == .loop), moved > (a.speed + sim.profile.acceleration * t) * t + 0.3 {
            XCTFail("jump of \(moved) m in \(dt) s, \(what())")
        }
        if b.lap == a.lap && b.distanceTravelled < a.distanceTravelled { XCTFail("backwards, \(what())") }
        return b
    }

    // MARK: Scenarios

    func testAnythingCanChangeAtAnyTime() {
        var hours = 0.0, worst = 0.0, resumes = 0
        for seed in n(15, 200) {
            var r = Random(seed)
            let p = plan(&r), now = { Date(timeIntervalSince1970: 1_800_000_000) }
            var sim = MotionSimulator(plan: p, profile: profile(&r, p.mode), endBehavior: r.pick(EndBehavior.allCases), now: now)
            let end = (Self.long ? r.d(24, 72) : 3) * 3600
            var t = 0.0, braked = 0.0
            while t < end {
                if r.chance(0.004) {
                    let before = sim.currentSample()
                    var sought = false
                    switch r.i(0, 7) {
                    case 0: sim.update(profile: profile(&r, p.mode))
                    case 1:
                        var q = RoutePlan(name: p.name, mode: p.mode, path: p.path, stops: p.stops.filter { _ in r.chance(0.8) })
                        q.speedZones = zones(&r, p.length)
                        sim.adopt(q)
                    case 2: sim.leaveTimetable()
                    case 3: sim.userBrake = true; braked = t + r.d(1, 4000)
                    case 4: sim.endBehavior = r.pick(EndBehavior.allCases)
                    case 5:
                        // The app was ended and starts again.
                        let again = MotionSimulator(plan: p, profile: sim.profile, endBehavior: sim.endBehavior, now: now)
                        again.seek(fraction: before.distanceTravelled / sim.routeLength, returning: sim.isReturning, keepTimetable: true)
                        sim = again
                        resumes += 1
                    case 6: sim.advance(r.pick([0, .nan, -5, .infinity, 1.5, 8, 700])); sought = true
                    default: if r.chance(0.3) { sim.seek(fraction: r.pick([0, 1, 0.5, .nan, -1, 7]), returning: r.chance(0.5)); sought = true }
                    }
                    let d = Geo.distance(before.coordinate, sim.currentSample().coordinate)
                    if !sought { worst = max(worst, d) }
                    XCTAssertTrue(sim.currentSample().coordinate.isValid && (sought || d < 0.5), "\(d) m by a change, seed \(seed) t \(t)")
                }
                if sim.userBrake && t > braked { sim.userBrake = false }
                let d = dt(&r)
                step(sim, d, "seed \(seed) t \(t)")
                t += real(d)
            }
            hours += t / 3600
        }
        report("changes and \(resumes) restarts at random moments", hours, "moved by a change: \(f(worst)) m")
    }

    func testEveryStopIsReachedAndEveryRouteEnds() {
        var hours = 0.0, stops = 0
        for seed in n(150, 1500) {
            var r = Random(seed + 1000)
            let p = plan(&r), prof = profile(&r, p.mode).sanitized
            let sim = MotionSimulator(plan: p, profile: prof)
            let limit = 120 + p.length / (min(prof.cruise, 1 / 3.6) * 0.5) + Double(p.stops.count) * 120
            var t = 0.0, still = 0, seen = Set<Int>()
            while !sim.isFinished && t < limit {
                let a = sim.currentSample(), d = dt(&r), b = step(sim, d, "seed \(seed) t \(t)")
                t += real(d)
                if a.phase != .dwelling, b.phase == .dwelling, let s = a.nextStop {
                    seen.insert(s.id)
                    XCTAssertLessThan(Geo.distance(b.coordinate, s.coordinate), prof.spacing / 2 + 1, "wrong place, seed \(seed)")
                }
                still = b.phase != .dwelling && real(d) > 0 && b.distanceTravelled == a.distanceTravelled && !sim.isFinished ? still + 1 : 0
                if still > 3 { XCTFail("stands without a reason, seed \(seed) t \(t) \(b)"); break }
            }
            XCTAssertTrue(sim.isFinished, "never arrives, seed \(seed)")
            // Stops closer than the sampling of the path may fall together with others.
            for s in p.stops where !seen.contains(s.id) && s.distance > prof.spacing && s.distance < p.length - prof.spacing
                && !p.stops.contains(where: { $0.id != s.id && abs($0.distance - s.distance) < prof.spacing }) {
                XCTFail("stop \(s.name) left out, seed \(seed)")
            }
            stops += seen.count
            hours += t / 3600
        }
        report("\(stops) stops, every route to its end", hours, "all reached")
    }

    /// LocationEngine.run() and send(), and an iPhone that plays each leg until the next one comes.
    /// Returns how far it was ahead (`back`: has to jump back) or behind when a new leg began.
    private func play(_ p: RoutePlan, _ prof: MotionProfile, _ end: EndBehavior, every interval: Double, seconds: Double,
                      hiccups: Bool, _ r: inout Random) -> (back: Double, forward: Double, over: Double) {
        let sim = MotionSimulator(plan: p, profile: prof, endBehavior: end)
        var feed = MotionFeed(lookahead: max(8, interval * 2 + 2)), out = (back: 0.0, forward: 0.0, over: 0.0)
        var leg: (line: Polyline, speed: Double, at: Double, from: Double, limit: Double, lap: Int)?
        var t = 0.0, last = 0.0
        while t < seconds {
            let started = t, d = min(t - last, max(2, interval * 2, feed.coasting(at: last)))
            last = t
            let now = d > 0 ? sim.advance(d) : sim.currentSample()
            if feed.needsLeg(for: now, at: t) {
                let new = sim.leg(seconds: feed.lookahead)
                XCTAssertTrue(new.points.count >= 2 && new.speed > 0 && new.step > 0 && new.points.allSatisfy(\.isValid))
                t += r.d(0.005, 0.15)
                if let leg, leg.lap == now.lap {
                    let driven = min(leg.line.length, leg.speed * (t - leg.at))
                    let jump = Geo.distance(leg.line.coordinate(at: driven), new.points[0])
                    if leg.from + driven > now.distanceTravelled { out.back = max(out.back, jump) } else { out.forward = max(out.forward, jump) }
                    out.over = max(out.over, leg.from + driven - leg.limit)
                }
                leg = (Polyline(new.points), new.speed, t, now.distanceTravelled, now.nextStop?.distance ?? sim.routeLength, now.lap)
                feed.markSent(now, at: started)
            }
            t += max(0.05, interval - (t - started)) + r.d(0, 0.03)
            // The app gets no time, or the service answers late.
            if hiccups, r.chance(0.01) { t += r.d(3, 40) }
        }
        return out
    }

    func testIPhoneStaysWithTheSimulation() {
        for mode in TravelMode.allCases {
            var hours = 0.0, text: [String] = []
            for interval in Self.long ? [0.5, 1, 2, 5] : [1] {
                var worst = (0.0, 0.0), top = 0.0
                for seed in n(3, 10) {
                    var r = Random(seed * 77)
                    let p = plan(&r, mode), seconds = Self.long ? 12 * 3600.0 : 3600
                    let x = play(p, mode.defaultProfile, r.pick(EndBehavior.allCases), every: interval, seconds: seconds, hiccups: false, &r)
                    worst = (max(worst.0, x.back), max(worst.1, x.forward))
                    hours += seconds / 3600
                    XCTAssertLessThan(x.over, 1.1, "drives over a stop, \(mode) seed \(seed)")
                    top = max(top, mode.defaultProfile.cruise)
                }
                // A few seconds of braking from full speed are the most that can lie between two legs.
                XCTAssertLessThan(max(worst.0, worst.1), 8 + top * 0.5 * max(1, interval), "\(mode) every \(interval) s")
                text.append("\(f(interval)) s: -\(f(worst.0))/+\(f(worst.1))")
            }
            report("iPhone follows, \(mode)", hours, "correction in m, update every " + text.joined(separator: ", "))
        }
    }

    func testInterruptionsDoNotMakeItJump() {
        var hours = 0.0, text: [String] = []
        for (mode, kmh) in [(TravelMode.walking, 5.0), (.cycling, 30), (.driving, 130), (.train, 300)] {
            var r = Random(5), prof = mode.defaultProfile
            prof.cruiseKmh = kmh
            let p = RoutePlan(name: "", mode: mode, path: Polyline([TestGeo.p(0, 0), TestGeo.p(150_000, 0)])), seconds = Self.long ? 36_000.0 : 1800
            let x = play(p, prof, .reverse, every: 1, seconds: seconds, hiccups: true, &r)
            hours += seconds / 3600
            text.append("\(mode) -\(f(x.back))/+\(f(x.forward))")
            XCTAssertLessThan(max(x.back, x.forward), 5 + kmh / 3.6 * 0.5, "\(mode)")
        }
        report("pauses of 3-40 s in the app", hours, "correction in m: " + text.joined(separator: ", "))
    }

    /// Trains with waiting for days, long brakes, a clock set wrong and the app ended in between.
    func testTrainsArriveWhateverTheClockSays() {
        var hours = 0.0, resumes = 0, worst = 0.0, top = 0.0
        for seed in n(3, 60) {
            var r = Random(seed)
            let clock = Clock(), days = Self.long ? 3.0 : 0.1
            let p = train(&r, start: clock.t + r.d(-3600, days * 86400), gap: 500...(Self.long ? 60_000 : 10_000), kmh: 30...200, stations: r.i(0, Self.long ? 15 : 4))
            let prof = TravelMode.train.defaultProfile, wrongClock = r.chance(0.5)
            func new() -> MotionSimulator { MotionSimulator(plan: p, profile: prof, followTimetable: true, now: { clock.t }) }
            var sim = new(), t = 0.0, brakeUntil = 0.0
            while t < 5 * 86400 && !sim.isFinished {
                let d = dt(&r)
                clock.t += real(d)
                t += real(d)
                if wrongClock, r.chance(0.0002) { clock.t += r.d(-7200, 7200) }
                if r.chance(0.0002) { sim.userBrake = true; brakeUntil = t + r.d(10, 7200) }
                if sim.userBrake && t > brakeUntil { sim.userBrake = false }
                if r.chance(0.0005) {
                    if r.chance(0.5) { clock.t += r.d(1, 900) } // ended for some time
                    let old = sim.currentSample(), paused = sim.userBrake, stillOn = sim.followsTimetable
                    sim = new()
                    sim.seek(fraction: old.distanceTravelled / sim.routeLength, keepTimetable: true)
                    sim.userBrake = paused
                    resumes += 1
                    let moved = Geo.distance(old.coordinate, sim.currentSample().coordinate)
                    worst = max(worst, moved)
                    XCTAssertLessThan(moved, prof.spacing + 0.5, "restart moves the train, seed \(seed)")
                    XCTAssertTrue(sim.followsTimetable || !stillOn || clock.t >= p.timetable!.arrival)
                }
                let x = step(sim, d, "train seed \(seed) t \(t)")
                if sim.followsTimetable {
                    // At most 1.7 x what the timetable needs on average here.
                    let i = x.nextStop.map { s in p.stops.firstIndex { $0.id == s.id }! } ?? p.stops.count
                    let from = i > 0 ? (p.stops[i - 1].distance, p.stops[i - 1].departure!) : (0, p.timetable!.departure)
                    let to = i < p.stops.count ? (p.stops[i].distance, p.stops[i].arrival!) : (p.length, p.timetable!.arrival)
                    let limit = max(80 / 3.6, 1.7 * (to.0 - from.0) / max(60, to.1.timeIntervalSince(from.1))) * 1.02 + 0.5
                    if x.speed > limit { XCTFail("races with \(x.speedKmh) km/h instead of \(limit * 3.6), seed \(seed) t \(t)") }
                }
                top = max(top, x.speedKmh)
            }
            XCTAssertTrue(sim.isFinished, "never arrives, seed \(seed)")
            hours += t / 3600
        }
        report("trains, wrong clocks, brakes, \(resumes) restarts", hours, "all arrive, moved by a restart: \(f(worst)) m, top speed \(f(top)) km/h")
    }

    func testTrainsKeepTheirTimetable() {
        for (name, gap, kmh) in [("long distance", 5_000...60_000.0, 60...140.0), ("S-Bahn", 1_600...4_000.0, 30...50.0), ("tram", 400...1_400.0, 15...30.0)] {
            var worst = 0.0, hidden = 0.0, hours = 0.0
            for seed in n(1, 15) {
                var r = Random(seed)
                let clock = Clock()
                let p = train(&r, start: clock.t + 300, gap: gap, kmh: kmh, stations: Self.long ? 15 : 4)
                let sim = MotionSimulator(plan: p, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { clock.t })
                while !sim.isFinished {
                    let a = sim.currentSample()
                    clock.t += 1
                    hours += 1 / 3600
                    let b = step(sim, 1, "\(name) \(seed)")
                    if b.phase != a.phase, b.phase == .dwelling || b.phase == .finished, let due = a.plannedArrival {
                        worst = max(worst, clock.t.timeIntervalSince(due))
                        hidden = max(hidden, clock.t.timeIntervalSince(due) - sim.delay)
                    }
                }
            }
            XCTAssertLessThan(worst, 45, name)
            report("punctual, \(name)", hours, "latest arrival \(f(worst)) s after the plan")
        }
    }

    func testSavingAgainAndAgain() throws {
        let enc = JSONEncoder(), dec = JSONDecoder(), seeds = n(40, 300)
        for seed in seeds {
            var r = Random(seed)
            let first = plan(&r), once = try dec.decode(RoutePlan.self, from: enc.encode(first))
            var p = once
            for _ in 0..<20 { p = try dec.decode(RoutePlan.self, from: enc.encode(p)) }
            XCTAssertEqual(p, once, "seed \(seed)")
            XCTAssertEqual(p.length, first.length, accuracy: 0.02 * Double(first.path.points.count) + 0.01)
            XCTAssertEqual(p.stops, first.stops)
            let trip = SavedTrip(name: "x", mode: p.mode, start: nil, destination: SavedPlace(name: "z", coordinate: p.path.points.last!), plan: p)
            XCTAssertEqual(try dec.decode(SavedTrip.self, from: enc.encode(trip)).plan, p)
        }
        report("saving \(seeds.count) routes 20 times", 0, "unchanged")
    }

    func testLibraryKeepsItsLimits() throws {
        var r = Random(9), lib = TripLibrary(), stars = Set<UUID>()
        let now = Date(timeIntervalSince1970: 1_800_000_000), count = Self.long ? 20_000 : 2000
        for k in 0..<count {
            let c = Coordinate(latitude: r.d(-89, 89), longitude: r.d(-180, 180))
            let any = lib.trips.randomElement(using: &r)
            switch (r.i(0, 9), any) {
            case (6, let x?): lib.use(x, at: now + Double(k))
            case (7, let x?): if stars.count < 50 { lib.setFavorite(true, x); stars.insert(x.id) }
            case (8, let x?): lib.setFavorite(false, x); stars.remove(x.id)
            case (9, let x?): if r.chance(0.01) { lib.clearHistory() } else { lib.remove(x.id); stars.remove(x.id) }
            default: lib.use(SavedTrip(name: "n\(k)", mode: nil, start: nil, destination: SavedPlace(name: "n", coordinate: c)), at: now + Double(k))
            }
            XCTAssertEqual(Set(lib.trips.filter(\.favorite).map(\.id)), stars)
            XCTAssertLessThanOrEqual(lib.trips.count - stars.count, TripLibrary.historyLimit)
        }
        XCTAssertEqual(try JSONDecoder().decode(TripLibrary.self, from: JSONEncoder().encode(lib)), lib)
        report("library, \(count) changes", 0, "no favourite lost")
    }

    func testTravelTimesMatchTheDrive() {
        var hours = 0.0
        for seed in n(15, 150) {
            var r = Random(seed)
            let p = plan(&r)
            var prof = p.mode.defaultProfile
            prof.speedVariation = 0
            let times = TravelTimes(plan: p, profile: prof), run = MotionSimulator.simulate(plan: p, profile: prof, dt: 0.5)
            hours += run.last!.t / 3600
            XCTAssertEqual(times.total, run.last!.t, accuracy: 10 + 4 * Double(p.stops.count + 1) + 0.03 * run.last!.t, "seed \(seed)")
            var last = Double.infinity
            for (_, x) in run where x.phase != .dwelling {
                let left = times.remaining(from: x.distanceTravelled)
                if !(left >= 0 && left <= last + 1e-6) { XCTFail("arrival time jumps, seed \(seed)"); break }
                last = left
            }
        }
        report("arrival times", hours, "match the drive")
    }

    func testHugeRoute() {
        func ms(_ f: () -> Void) -> Double { let a = DispatchTime.now().uptimeNanoseconds; f(); return Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6 }
        func megabytes() -> Double {
            let s = (try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8))?.split(separator: " ") ?? []
            return s.count > 1 ? (Double(s[1]) ?? 0) * 4096 / 1e6 : 0
        }
        var r = Random(3), p = TestGeo.origin, b = 90.0, points = [p]
        for _ in 0..<20_000 { b += r.d(-20, 20) + (90 - b) * 0.05; p = Geo.destination(from: p, bearing: b, distance: 25); points.append(p) }
        let path = Polyline(points)
        var big = RoutePlan(name: "big", mode: .driving, path: path, stops: (1..<300).map {
            RouteStop(id: $0, name: "S", coordinate: p, distance: path.length * Double($0) / 300, dwell: 5) })
        big.speedZones = (0..<2000).map { SpeedZone(start: path.length * Double($0) / 2000, kmh: [30, 50, 100][$0 % 3]) }
        var prof = TravelMode.driving.defaultProfile
        let sim = MotionSimulator(plan: big, profile: prof, endBehavior: .reverse)
        prof.lateralAcceleration *= 1.1
        let update = ms { sim.update(profile: prof) }, legs = ms { for _ in 0..<100 { sim.step(1); _ = sim.leg(seconds: 8) } } / 100
        let before = megabytes(), seconds = Self.long ? 200_000 : 5000
        for _ in 0..<seconds { step(sim, 1, "big") }
        let more = megabytes() - before
        XCTAssertLessThan(more, 60)
        report("500 km, 20 000 points", Double(seconds) / 3600, "update(profile:) \(f(update)) ms, step and leg \(f(legs)) ms, memory +\(f(more)) MB")
    }

    // MARK: Single cases that went wrong once

    private var outAndBack: RoutePlan {
        RoutePlan(name: "", mode: .driving, path: Polyline([TestGeo.p(0, 0), TestGeo.p(1000, 0), TestGeo.p(0, 0)]))
    }

    /// Out and back on the same road: a leg can end where it begins, but it is not empty.
    func testLegAcrossATurnKeepsItsLength() {
        var shortest = Double.infinity
        for dt in [0.03, 0.04, 0.05, 0.06, 0.07] {
            let sim = MotionSimulator(plan: outAndBack, profile: TravelMode.driving.defaultProfile)
            while sim.currentSample().distanceTravelled < 1100 {
                let x = sim.step(dt)
                if x.speed > 2 { shortest = min(shortest, Polyline(sim.leg(seconds: 8).points).length / (x.speed * 8)) }
            }
        }
        XCTAssertGreaterThan(shortest, 0.95)
    }

    func testTurningRoundOnTheSpotIsSlow() {
        let sim = MotionSimulator(plan: outAndBack, profile: TravelMode.driving.defaultProfile)
        var fastest = 0.0
        while sim.currentSample().distanceTravelled < 1100 {
            let x = sim.step(0.1)
            if abs(x.distanceTravelled - 1000) < 5 { fastest = max(fastest, x.speedKmh) }
        }
        XCTAssertLessThan(fastest, 20)
    }

    /// "Von vorne" chosen on the way back: that ends at the start, so nothing has to jump.
    func testLoopChosenOnTheWayBackDoesNotJump() {
        let sim = MotionSimulator(plan: RoutePlan(name: "", mode: .driving, path: TestGeo.straight(5000)),
                                  profile: TravelMode.driving.defaultProfile, endBehavior: .reverse)
        while !sim.isReturning { sim.step(1) }
        sim.advance(60)
        sim.endBehavior = .loop
        var a = sim.currentSample()
        while sim.currentSample().lap == 1 { a = sim.currentSample(); sim.step(1) }
        XCTAssertLessThan(Geo.distance(a.coordinate, sim.currentSample().coordinate), 60)
    }

    /// A station without times must not slow down the train after it.
    func testStationWithoutTimesDoesNotMakeTheTrainLate() {
        let clock = Clock(), t0 = clock.t, path = TestGeo.straight(100_000)
        var p = RoutePlan(name: "", mode: .train, path: path, stops: [
            RouteStop(id: 0, name: "A", coordinate: path.coordinate(at: 50_000), distance: 50_000, arrival: t0 + 1200, departure: t0 + 1260),
            RouteStop(id: 1, name: "B", coordinate: path.coordinate(at: 67_000), distance: 67_000, dwell: 30)])
        p.timetable = Timetable(departure: t0, arrival: t0 + 2540)
        var prof = TravelMode.train.defaultProfile
        prof.cruiseKmh = 160
        let sim = MotionSimulator(plan: p, profile: prof, followTimetable: true, now: { clock.t })
        while !sim.isFinished { clock.t += 1; sim.step(1) }
        XCTAssertLessThan(clock.t.timeIntervalSince(t0 + 2540), 60)
    }

    func testTravelTimesOfAVeryLongWalk() {
        let p = RoutePlan(name: "", mode: .walking, path: TestGeo.straight(500_000))
        XCTAssertEqual(TravelTimes(plan: p, profile: TravelMode.walking.defaultProfile).total / 3600, 100, accuracy: 3)
    }
}
