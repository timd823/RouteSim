import XCTest
@testable import RouteSimCore

/// Nothing may jump, run away or get lost, however long it takes.
final class ReliabilityTests: XCTestCase {
    private func straight(_ km: Double, stops: [RouteStop] = [], mode: TravelMode = .cycling) -> RoutePlan {
        let a = Coordinate(latitude: 52.5, longitude: 13.3)
        return RoutePlan(name: "t", mode: mode, path: Polyline([a, Geo.destination(from: a, bearing: 90, distance: km * 1000)]), stops: stops)
    }

    func testResumeOnTheWayBackStaysInPlace() {
        let plan = straight(20), profile = TravelMode.driving.defaultProfile
        let sim = MotionSimulator(plan: plan, profile: profile, endBehavior: .reverse)
        while !(sim.isReturning && sim.currentSample().distanceTravelled > 2000) { sim.step(1) }
        let before = sim.currentSample()
        let again = MotionSimulator(plan: plan, profile: profile, endBehavior: .reverse)
        again.seek(fraction: before.distanceTravelled / sim.routeLength, returning: true)
        XCTAssertLessThan(Geo.distance(before.coordinate, again.currentSample().coordinate), 5)
        // And it goes on towards the start.
        for _ in 0..<60 { again.step(1) }
        XCTAssertLessThan(Geo.distance(again.currentSample().coordinate, plan.path.points[0]),
                          Geo.distance(before.coordinate, plan.path.points[0]) - 300)
    }

    func testAdvanceEqualsSmallSteps() {
        let a = MotionSimulator(plan: straight(5), profile: TravelMode.cycling.defaultProfile)
        let b = MotionSimulator(plan: straight(5), profile: TravelMode.cycling.defaultProfile)
        a.advance(8)
        for _ in 0..<8 { b.step(1) }
        XCTAssertEqual(a.currentSample().distanceTravelled, b.currentSample().distanceTravelled, accuracy: 0.01)
        XCTAssertGreaterThan(a.currentSample().distanceTravelled, 5)
    }

    private func train(stopEvery metres: Double, seconds: Double, count: Int, start: Date) -> RoutePlan {
        var plan = straight(metres * Double(count) / 1000, mode: .train)
        plan.timetable = Timetable(departure: start, arrival: start + seconds * Double(count) - 20)
        plan.stops = (1..<count).map { i in
            RouteStop(id: i, name: "H\(i)", coordinate: plan.path.coordinate(at: Double(i) * metres), distance: Double(i) * metres,
                      arrival: start + Double(i) * seconds - 20, departure: start + Double(i) * seconds)
        }
        return plan
    }

    func testShortHopsKeepTheTimetable() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = train(stopEvery: 1200, seconds: 120, count: 15, start: clock + 5)
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { clock })
        while !sim.isFinished, clock < plan.timetable!.arrival + 3600 {
            clock += 1
            sim.step(1)
        }
        XCTAssertLessThan(clock.timeIntervalSince(plan.timetable!.arrival), 40)
    }

    func testLateTrainStaysReasonable() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = train(stopEvery: 15_000, seconds: 720, count: 4, start: clock + 5)
        let sim = MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { clock })
        var top = 0.0, t = 0
        while !sim.isFinished, t < 20_000 {
            t += 1
            clock += 1
            sim.userBrake = (200..<800).contains(t)
            top = max(top, sim.step(1).speedKmh)
        }
        XCTAssertTrue(sim.isFinished)
        XCTAssertLessThan(top, 170)
    }

    func testTrainResumesWhereItWas() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = train(stopEvery: 15_000, seconds: 720, count: 4, start: clock + 60)
        func new() -> MotionSimulator {
            MotionSimulator(plan: plan, profile: TravelMode.train.defaultProfile, followTimetable: true, now: { clock })
        }
        // Waiting at the first station.
        var sim = new()
        sim.seek(fraction: 0, keepTimetable: true)
        sim.advance(30)
        XCTAssertEqual(sim.currentSample().distanceTravelled, 0)
        XCTAssertEqual(sim.currentSample().plannedDeparture, clock + 60)
        // The app was gone for five minutes: late, but at the same place and under way.
        clock += 60 + 720 + 300
        sim = new()
        sim.seek(fraction: 20_000 / plan.length, keepTimetable: true)
        XCTAssertEqual(sim.currentSample().distanceTravelled, 20_000, accuracy: 1)
        XCTAssertTrue(sim.followsTimetable)
        for _ in 0..<60 { clock += 1; sim.step(1) }
        XCTAssertGreaterThan(sim.currentSample().distanceTravelled, 20_500)
        // At a station before its departure.
        clock = plan.timetable!.departure + 720 - 15
        sim = new()
        sim.seek(fraction: 15_000 / plan.length, keepTimetable: true)
        XCTAssertEqual(sim.currentSample().plannedDeparture, plan.stops[0].departure)
    }

    func testTracksWithTheSameEndsStayApart() {
        let p = SavedPlace(name: "GPX", coordinate: Coordinate(latitude: 52, longitude: 13))
        func trip(_ name: String, _ km: Double) -> SavedTrip {
            SavedTrip(name: name, mode: .walking, start: p, destination: p, plan: straight(km), track: true)
        }
        var library = TripLibrary()
        library.setFavorite(true, trip("klein", 2))
        library.use(trip("groß", 9))
        XCTAssertEqual(library.trips.map(\.name), ["klein", "groß"])
        XCTAssertEqual(library.find(trip("x", 2))?.name, "klein")
    }

    func testOldTripsStillLoad() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SavedTrip(name: "alt", mode: nil, start: nil, destination: SavedPlace(name: "a", coordinate: Coordinate(latitude: 1, longitude: 2))))) as! [String: Any]
        json["track"] = nil
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try JSONDecoder().decode(SavedTrip.self, from: data).track)
    }

    func testMissingMapPiecesAreAskedAgain() async throws {
        actor Server {
            var calls: [String: Int] = [:]
            func answer(_ q: String) throws -> Data {
                calls[q, default: 0] += 1
                if q == "always" || (q == "once" && calls[q] == 1) { throw URLError(.timedOut) }
                return Data(q.utf8)
            }
        }
        let server = Server()
        let found = try await RoadData.collect(["a", "once", "b", "c", "always"], pause: 0) { try await server.answer($0) }
        XCTAssertEqual(Set(found.map { String(decoding: $0, as: UTF8.self) }), ["a", "once", "b", "c"])
        do {
            _ = try await RoadData.collect(["always", "always", "a"], pause: 0) { try await server.answer($0) }
            XCTFail("most of it is missing")
        } catch {}
    }

    func testTrainSearchDoesNotWaitForTheMapForever() async throws {
        let path = straight(10, mode: .train)
        let coarse = RailRoute.Candidate(id: 1, title: "RE1", subtitle: "", routeType: "train", plan: path, score: 0, gapCount: 0)
        let found = try await TrainSearch.search(radius: 700, patience: 0.2, timetable: { .init(exact: [], coarse: [coarse]) }, map: { _ in
            try await Task.sleep(nanoseconds: 20_000_000_000)
            return []
        })
        XCTAssertEqual(found.map(\.title), ["RE1"])
    }

    func testMobileDataGuide() {
        var g = MobileDataGuide()
        func step(_ connected: Bool, _ tried: Bool, _ n: MobileDataGuide.Network, running: Bool = true) -> MobileDataGuide.Step? {
            g.update(running: running, connected: connected, tried: tried, network: n)
            return g.step
        }
        XCTAssertNil(step(false, false, .cellular))             // first attempt is running
        XCTAssertEqual(step(false, true, .cellular), .switchOff)
        XCTAssertEqual(step(false, false, .cellular), .switchOff) // next attempt does not hide it
        XCTAssertEqual(step(false, false, .none), .connecting)
        XCTAssertEqual(step(true, false, .none), .switchOn)
        XCTAssertEqual(step(true, false, .cellular), .done)
        XCTAssertEqual(step(true, false, .cellular), .done)
        g.finish()
        XCTAssertNil(g.step)
        XCTAssertNil(step(true, false, .cellular))
        // Connected right away over mobile data, or offline on a plane: nothing to do.
        XCTAssertNil(step(true, false, .none))
        XCTAssertNil(step(false, true, .none))
        XCTAssertNil(step(false, true, .wifi))
        XCTAssertEqual(step(false, true, .cellular), .switchOff)
        XCTAssertNil(step(false, true, .cellular, running: false))
    }
}
