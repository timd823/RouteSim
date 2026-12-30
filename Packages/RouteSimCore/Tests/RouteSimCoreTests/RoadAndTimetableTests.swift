import XCTest
@testable import RouteSimCore

final class RoadDataTests: XCTestCase {
    private func way(_ id: Int, _ points: [Coordinate], _ tags: [String: String]) -> [String: Any] {
        ["type": "way", "id": id, "tags": tags, "geometry": points.map { ["lat": $0.latitude, "lon": $0.longitude] }]
    }
    private func light(_ id: Int, _ c: Coordinate) -> [String: Any] {
        ["type": "node", "id": id, "lat": c.latitude, "lon": c.longitude, "tags": ["highway": "traffic_signals"]]
    }
    private func json(_ elements: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["elements": elements])
    }
    /// 3 km straight east.
    private var plan: RoutePlan {
        RoutePlan(name: "t", mode: .driving, path: Polyline([TestGeo.p(0, 0), TestGeo.p(3000, 0)]), stops: [])
    }

    func testParsesLimits() {
        XCTAssertEqual(RoadData.parse("50"), 50)
        XCTAssertEqual(RoadData.parse("30 mph"), 48)
        XCTAssertEqual(RoadData.parse("none"), SpeedZone.unlimited)
        XCTAssertEqual(RoadData.parse("DE:urban"), 50)
        XCTAssertEqual(RoadData.parse("DE:zone30"), 30)
        XCTAssertEqual(RoadData.parse("walk"), 7)
        XCTAssertNil(RoadData.parse("fast"))
        XCTAssertNil(RoadData.parse(nil))
    }

    func testZonesFollowTheRoadAndIgnoreCrossings() throws {
        let data = try json([
            way(1, [TestGeo.p(-50, 3), TestGeo.p(1000, 3)], ["highway": "residential", "maxspeed": "30"]),
            way(2, [TestGeo.p(1000, 3), TestGeo.p(3050, 3)], ["highway": "primary", "maxspeed": "50"]),
            way(3, [TestGeo.p(2000, -300), TestGeo.p(2000, 300)], ["highway": "primary", "maxspeed": "100"]),
        ])
        let p = try RoadData.apply([data, data], to: plan, signals: false, seed: 1)
        XCTAssertEqual(p.speedZones?.map(\.kmh), [30, 50])
        XCTAssertEqual(p.speedZones?[1].start ?? 0, 1000, accuracy: 20)
        XCTAssertEqual(p.speedLimit(at: 500), 30)
        XCTAssertEqual(p.speedLimit(at: 2000), 50)
    }

    func testDirectionDependentLimitAndOneway() throws {
        let data = try json([
            way(1, [TestGeo.p(3050, 2), TestGeo.p(-50, 2)], ["highway": "primary", "maxspeed:backward": "70", "maxspeed:forward": "40"]),
            way(2, [TestGeo.p(3050, -1), TestGeo.p(-50, -1)], ["highway": "motorway", "maxspeed": "130"]),
        ])
        let p = try RoadData.apply([data], to: plan, signals: false, seed: 1)
        XCTAssertEqual(p.speedZones?.map(\.kmh), [70])
    }

    func testCarKeepsToTheLimitAndSlowsDownInTime() throws {
        var p = plan
        p.speedZones = [SpeedZone(start: 0, kmh: 80), SpeedZone(start: 1500, kmh: 30)]
        var profile = TravelMode.driving.defaultProfile
        profile.cruiseKmh = 130
        let run = MotionSimulator.simulate(plan: p, profile: profile, dt: 0.5)
        for (_, x) in run {
            XCTAssertLessThanOrEqual(x.speedKmh, x.distanceTravelled < 1505 ? 80.5 : 32, "at \(x.distanceTravelled)")
        }
        XCTAssertGreaterThan(run.map(\.sample.speedKmh).max() ?? 0, 75)
        XCTAssertTrue(run.last!.sample.phase == .finished)
    }

    func testRedLightsMakeShortStops() throws {
        let data = try json([
            way(1, [TestGeo.p(-50, 0), TestGeo.p(3050, 0)], ["highway": "primary", "maxspeed": "50"]),
            light(10, TestGeo.p(1000, 2)), light(11, TestGeo.p(1020, -2)), light(12, TestGeo.p(2000, 2)),
            light(13, TestGeo.p(1500, 60)),
        ])
        let p = try RoadData.apply([data], to: plan, signals: true, seed: 1, chance: 1)
        XCTAssertEqual(p.signalCount, 2)
        XCTAssertTrue(p.stations.isEmpty)
        XCTAssertEqual(try RoadData.apply([data], to: plan, signals: true, seed: 1, chance: 0).signalCount, 0)
        XCTAssertEqual(try RoadData.apply([data], to: plan, signals: false, seed: 1, chance: 1).signalCount, 0)
        let run = MotionSimulator.simulate(plan: p, profile: TravelMode.driving.defaultProfile)
        XCTAssertTrue(run.contains { $0.sample.phase == .dwelling && abs($0.sample.distanceTravelled - 996) < 12 })
    }

    func testLimitsArrivingWhileDriving() {
        var profile = TravelMode.driving.defaultProfile
        profile.cruiseKmh = 100
        let sim = MotionSimulator(plan: plan, profile: profile)
        for _ in 0..<40 { sim.step(1) }
        let before = sim.currentSample()
        XCTAssertGreaterThan(before.speedKmh, 90)
        var p = plan
        p.speedZones = [SpeedZone(start: 0, kmh: 50)]
        let s = before.distanceTravelled
        p.stops = [RouteStop(id: 1, name: "Ampel", coordinate: plan.path.coordinate(at: s + 20), distance: s + 20, dwell: 9, signal: true)]
        XCTAssertTrue(sim.adopt(p))
        XCTAssertEqual(sim.currentSample().distanceTravelled, s, accuracy: 0.1)
        for _ in 0..<10 { sim.step(1) }
        XCTAssertLessThan(sim.currentSample().speedKmh, 51)
        XCTAssertGreaterThan(sim.currentSample().speedKmh, 40, "too close to the light to stop")
        XCTAssertFalse(sim.adopt(RoutePlan(name: "x", mode: .driving, path: TestGeo.straight(10), stops: [])))
    }

    func testNoRoadsLeavesThePlanAlone() throws {
        let p = try RoadData.apply([json([])], to: plan, signals: true, seed: 1)
        XCTAssertNil(p.speedZones)
        XCTAssertThrowsError(try RoadData.apply([Data("<html>".utf8)], to: plan, signals: true, seed: 1))
    }

    func testReversedZones() {
        var p = plan
        p.speedZones = [SpeedZone(start: 0, kmh: 30), SpeedZone(start: 1000, kmh: 50)]
        let r = p.reversed()
        XCTAssertEqual(r.speedZones?.map(\.kmh), [50, 30])
        XCTAssertEqual(r.speedLimit(at: 1900), 50)
        XCTAssertEqual(r.speedLimit(at: 2100), 30)
    }

    func testRedLightsStayRedLightsOnTheWayBack() {
        var p = plan
        p.stops = [RouteStop(id: 0, name: "Rote Ampel", coordinate: p.path.coordinate(at: 500), distance: 500, dwell: 20, signal: true)]
        let r = p.reversed()
        XCTAssertEqual(r.signalCount, 1)
        XCTAssertTrue(r.stations.isEmpty)
        XCTAssertEqual(r.stops[0].distance, p.path.length - 500, accuracy: 0.01)
    }

    func testQueriesStaySmall() {
        let long = Polyline((0...4000).map { TestGeo.p(Double($0) * 25, sin(Double($0) / 9) * 60) })
        let q = RoadData.queries(for: long)
        XCTAssertGreaterThan(q.count, 3)
        XCTAssertLessThan(q.map(\.count).max() ?? 0, 6000)
        XCTAssertEqual(RoadData.queries(for: plan.path).count, 1)
    }

    func testOldPlansStillLoad() throws {
        var o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as! [String: Any]
        o["speedZones"] = nil
        let p = try JSONDecoder().decode(RoutePlan.self, from: JSONSerialization.data(withJSONObject: o))
        XCTAssertNil(p.speedZones)
        XCTAssertNil(p.timetable)
    }
}

final class TimetableTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// 30 km; stops at 10 km (min 10-12) and 20 km (min 20-21), arrival min 32.
    private var plan: RoutePlan {
        var p = RoutePlan(name: "t", mode: .train, path: Polyline([TestGeo.p(0, 0), TestGeo.p(30_000, 0)]), stops: [
            RouteStop(id: 0, name: "A", coordinate: TestGeo.p(10_000, 0), distance: 10_000,
                      arrival: t0 + 600, departure: t0 + 720),
            RouteStop(id: 1, name: "B", coordinate: TestGeo.p(20_000, 0), distance: 20_000,
                      arrival: t0 + 1200, departure: t0 + 1260),
        ])
        p.timetable = Timetable(departure: t0, arrival: t0 + 1920)
        return p
    }

    private func run(from start: Double) -> [(t: Double, x: MotionSample)] {
        var t = start
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { self.t0 + t })
        var out = [(t, sim.currentSample())]
        while !sim.isFinished && t < 5000 { t += 1; out.append((t, sim.step(1))) }
        return out
    }

    func testWaitsForDepartureAndIsOnTime() {
        let r = run(from: -90)
        XCTAssertEqual(r.first!.x.phase, .dwelling)
        XCTAssertEqual(r.first!.x.dwellRemaining, 90, accuracy: 1)
        XCTAssertEqual(r.first { $0.x.speed > 0 }!.t, 0, accuracy: 3)
        XCTAssertEqual(r.first { $0.x.distanceTravelled >= 9_999 }!.t, 600, accuracy: 40)
        XCTAssertEqual(r.first { $0.x.distanceTravelled > 10_005 }!.t, 722, accuracy: 12)
        XCTAssertEqual(r.first { $0.x.distanceTravelled >= 19_990 }!.t, 1200, accuracy: 40)
        XCTAssertEqual(r.last!.x.phase, .finished)
        XCTAssertEqual(r.last!.t, 1920, accuracy: 45)
        XCTAssertLessThan(r.map(\.x.speedKmh).max()!, 130)
    }

    func testJoinsARunningTrain() {
        let r = run(from: 900)
        XCTAssertEqual(r.first!.x.distanceTravelled, 13_750, accuracy: 30)
        XCTAssertEqual(r.first!.x.nextStop?.name, "B")
        XCTAssertEqual(r.first { $0.x.distanceTravelled >= 19_990 }!.t, 1200, accuracy: 60)
        let standing = run(from: 660)
        XCTAssertEqual(standing.first!.x.distanceTravelled, 10_000, accuracy: 20)
        XCTAssertEqual(standing.first!.x.dwellRemaining, 60, accuracy: 1)
    }

    func testLeavingTheTimetableDepartsAtOnce() {
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { self.t0 - 3600 })
        XCTAssertGreaterThan(sim.currentSample().dwellRemaining, 3000)
        sim.leaveTimetable()
        for _ in 0..<5 { sim.step(1) }
        XCTAssertGreaterThan(sim.currentSpeed, 0)
    }

    func testTrainsTakeCurvesLikeRealOnes() {
        func limit(radius: Double) -> Double {
            let arc = Polyline((0...60).map { i in
                let a = Double(i) * 50 / radius
                return TestGeo.p(radius * sin(a), radius * (1 - cos(a)))
            })
            let p = TravelMode.train.defaultProfile.sanitized
            let env = SpeedEnvelope(path: arc.resampled(spacing: p.spacing), stops: [], profile: p, stopAtEnd: false)
            return env.allowed(at: 1500) * 3.6
        }
        // A main line for 160 km/h has curves of about 1400 m.
        XCTAssertGreaterThan(limit(radius: 1400), 150)
        // In the tight curves near stations it still slows down.
        XCTAssertLessThan(limit(radius: 300), 85)
    }

    func testDelayAfterALongPause() {
        var t = 0.0
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { self.t0 + t })
        while t < 300 { t += 1; sim.step(1) }
        XCTAssertLessThan(sim.delay, 20)
        sim.userBrake = true
        while t < 1100 { t += 1; sim.step(1) }
        sim.userBrake = false
        while t < 1125 { t += 1; sim.step(1) }
        let expected = 600 + sim.delay
        XCTAssertGreaterThan(sim.delay, 400)
        while sim.currentSample().phase != .dwelling { t += 1; sim.step(1) }
        XCTAssertEqual(t, expected, accuracy: 60)
    }

    func testRoutesAreSavedCompactly() throws {
        let path = Polyline((0..<2000).map { TestGeo.p(Double($0) * 50, Double($0 % 7)) })
        let data = try JSONEncoder().encode(path)
        XCTAssertLessThan(data.count, 25_000)
        let back = try JSONDecoder().decode(Polyline.self, from: data)
        XCTAssertEqual(back.points.count, path.points.count)
        XCTAssertLessThan(zip(back.points, path.points).map { Geo.distance($0, $1) }.max()!, 0.02)
        // Files of older versions.
        let old = Data(#"{"points":[{"latitude":-52.5,"longitude":-13.25},{"latitude":-52.6,"longitude":-13.3}]}"#.utf8)
        let p = try JSONDecoder().decode(Polyline.self, from: old)
        XCTAssertEqual(p.points.map(\.latitude), [-52.5, -52.6])
        XCTAssertEqual(try JSONDecoder().decode(Polyline.self, from: JSONEncoder().encode(p)).points.map(\.longitude), [-13.25, -13.3])
    }

    func testDepartingNowKeepsTheTravelTimes() {
        let early = plan.departing(at: t0 - 3600)
        XCTAssertEqual(early.timetable, Timetable(departure: t0 - 3600, arrival: t0 - 3600 + 1920))
        XCTAssertEqual(early.stops[1].departure, t0 - 3600 + 1260)
        var t = -3600.0
        let sim = MotionSimulator(plan: early, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { self.t0 + t })
        XCTAssertTrue(sim.followsTimetable)
        while !sim.isFinished && t < 0 { t += 1; sim.step(1) }
        XCTAssertEqual(t, -3600 + 1920, accuracy: 45)
        var none = plan
        none.timetable = nil
        XCTAssertEqual(none.departing(at: t0), none)
    }

    func testTravelTimes() {
        var p = plan
        p.timetable = nil
        let x = TravelTimes(plan: p, profile: TravelMode.train.defaultProfile)
        XCTAssertGreaterThan(x.total, 900)
        XCTAssertEqual(x.remaining(from: 0), x.total, accuracy: 3)
        XCTAssertEqual(x.remaining(from: 30_000), 0, accuracy: 3)
        let first = x.seconds(from: 0, to: 10_000)
        XCTAssertEqual(first + 40 + x.remaining(from: 10_008), x.total, accuracy: 8, "the halt itself is 40 s")
    }

    func testFinishedTrainJustDrives() {
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { self.t0 + 9000 })
        XCTAssertFalse(sim.followsTimetable)
        XCTAssertGreaterThan(sim.step(1).speed, 0)
    }

    func testReadsTimesFromTheAnswer() throws {
        func stop(_ n: String, _ x: Double, _ arr: String? = nil, _ dep: String? = nil) -> [String: Any] {
            var o: [String: Any] = ["name": n, "lat": TestGeo.p(x, 0).latitude, "lon": TestGeo.p(x, 0).longitude]
            o["arrival"] = arr; o["departure"] = dep
            return o
        }
        func leg(_ h: String) -> [String: Any] {
            ["mode": "REGIONAL_RAIL", "displayName": "RE1", "startTime": "2027-01-15T\(h):00:00Z", "endTime": "2027-01-15T\(h):20:00Z",
             "from": stop("A", 0), "to": stop("C", 9000),
             "intermediateStops": [stop("B", 4000, "2027-01-15T\(h):09:00Z", "2027-01-15T\(h):10:00Z")]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["itineraries": [["legs": [leg("08")]], ["legs": [leg("09")]]]])
        let r = try TransitRoute.candidates(from: data, byTime: true)
        let all = r.exact + r.coarse
        XCTAssertEqual(all.count, 2, "every departure is offered")
        XCTAssertEqual(all[0].plan.timetable?.arrival.timeIntervalSince(all[0].plan.timetable!.departure), 1200)
        XCTAssertEqual(all[0].plan.stops[0].departure!.timeIntervalSince(all[0].plan.stops[0].arrival!), 60)
        let old = try TransitRoute.candidates(from: data)
        XCTAssertEqual(old.exact.count + old.coarse.count, 1)
    }

    func testRealAnswer() throws {
        guard let path = ProcessInfo.processInfo.environment["REAL_TRANSIT"] else { throw XCTSkip("no recorded answer") }
        let r = try TransitRoute.candidates(from: Data(contentsOf: URL(fileURLWithPath: path)), byTime: true)
        for c in r.exact + r.coarse {
            var t = c.plan.timetable!.departure
            let end = c.plan.timetable!.arrival
            let sim = MotionSimulator(plan: c.plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { t })
            var top = 0.0
            while !sim.isFinished && t < end + 7200 { t += 1; top = max(top, sim.step(1).speedKmh) }
            print("REAL", c.title, c.subtitle, "late", Int(t.timeIntervalSince(end)), "s, top", Int(top))
        }
    }
}

final class LibraryTests: XCTestCase {
    private func place(_ n: String, _ x: Double) -> SavedPlace { SavedPlace(name: n, coordinate: TestGeo.p(x, 0)) }

    func testRepeatedTripMovesUpAndKeepsNameAndStar() {
        var l = TripLibrary()
        let a = SavedTrip(name: "A", mode: nil, start: nil, destination: place("A", 0))
        let b = SavedTrip(name: "B", mode: .driving, start: place("A", 0), destination: place("B", 900))
        l.use(a, at: Date(timeIntervalSince1970: 1))
        l.use(b, at: Date(timeIntervalSince1970: 2))
        l.setFavorite(true, a)
        l.rename(a.id, to: " Zuhause ")
        l.use(SavedTrip(name: "A2", mode: nil, start: nil, destination: place("A2", 5)), at: Date(timeIntervalSince1970: 3))
        XCTAssertEqual(l.trips.count, 2)
        XCTAssertEqual(l.history.first?.name, "Zuhause")
        XCTAssertEqual(l.favorites.map(\.id), [a.id])
        l.clearHistory()
        XCTAssertEqual(l.trips.count, 1)
    }

    func testHistoryIsLimitedButFavoritesStay() throws {
        var l = TripLibrary()
        l.setFavorite(true, SavedTrip(name: "F", mode: nil, start: nil, destination: place("F", -9000), lastUsed: .distantPast))
        for i in 0..<50 { l.use(SavedTrip(name: "\(i)", mode: nil, start: nil, destination: place("\(i)", Double(i) * 100))) }
        XCTAssertEqual(l.trips.count, TripLibrary.historyLimit + 1)
        XCTAssertEqual(l.favorites.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(TripLibrary.self, from: JSONEncoder().encode(l)), l)
    }
}
