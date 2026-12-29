import XCTest
@testable import RouteSimCore

/// Helpers to build routes in metres around a fixed origin.
enum TestGeo {
    static let origin = Coordinate(latitude: 52.52, longitude: 13.405)

    /// Point x metres east, y metres north of origin.
    static func p(_ x: Double, _ y: Double) -> Coordinate {
        let lat = origin.latitude + (y / Geo.earthRadius) * 180 / .pi
        let lon = origin.longitude + (x / (Geo.earthRadius * cos(origin.latitude * .pi / 180))) * 180 / .pi
        return Coordinate(latitude: lat, longitude: lon)
    }

    static func straight(_ length: Double) -> Polyline { Polyline([p(0, 0), p(length, 0)]) }
}

final class GeoTests: XCTestCase {
    func testDistanceBerlinHamburg() {
        let berlin = Coordinate(latitude: 52.5251, longitude: 13.3694)
        let hamburg = Coordinate(latitude: 53.5528, longitude: 10.0067)
        XCTAssertEqual(Geo.distance(berlin, hamburg), 255_000, accuracy: 3_000)
    }

    func testBearing() {
        XCTAssertEqual(Geo.bearing(TestGeo.p(0, 0), TestGeo.p(0, 100)), 0, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(TestGeo.p(0, 0), TestGeo.p(100, 0)), 90, accuracy: 0.5)
    }

    func testCircumradius() {
        // Points on a circle of radius 100 m.
        let r = Geo.circumradius(TestGeo.p(100, 0), TestGeo.p(0, 100), TestGeo.p(-100, 0))
        XCTAssertEqual(r, 100, accuracy: 1)
        XCTAssertEqual(Geo.circumradius(TestGeo.p(0, 0), TestGeo.p(50, 0), TestGeo.p(100, 0)), .infinity)
    }

    func testPolylineBasics() {
        let line = Polyline([TestGeo.p(0, 0), TestGeo.p(0, 0), TestGeo.p(1000, 0), TestGeo.p(1000, 1000)])
        XCTAssertEqual(line.points.count, 3, "duplicate removed")
        XCTAssertEqual(line.length, 2000, accuracy: 2)
        let r = line.resampled(spacing: 10)
        XCTAssertEqual(r.length, line.length, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(r.points.count, 200)
        let mid = line.coordinate(at: 1500)
        XCTAssertEqual(Geo.distance(mid, TestGeo.p(1000, 500)), 0, accuracy: 1)
        let proj = line.project(TestGeo.p(1010, 300))
        XCTAssertEqual(proj.s, 1300, accuracy: 2)
        XCTAssertEqual(proj.offset, 10, accuracy: 1)
        let slice = line.slice(from: 500, to: 1500)
        XCTAssertEqual(slice.length, 1000, accuracy: 2)
        XCTAssertEqual(line.reversed().length, line.length, accuracy: 0.01)
    }

    func testInvalidPointsDropped() {
        let line = Polyline([Coordinate(latitude: .nan, longitude: 0), TestGeo.p(0, 0), TestGeo.p(10, 0)])
        XCTAssertEqual(line.points.count, 2)
    }
}

final class MotionTests: XCTestCase {
    func run(_ sim: MotionSimulator, dt: Double = 0.5, max: Double = 20_000) -> [MotionSample] {
        var out: [MotionSample] = []
        var t = 0.0
        while !sim.isFinished && t < max {
            out.append(sim.step(dt))
            t += dt
        }
        return out
    }

    func testStraightDriveReachesCruiseAndStopsAtEnd() {
        var profile = TravelMode.driving.defaultProfile
        profile.speedVariation = 0
        profile.cruiseKmh = 72 // 20 m/s
        let plan = RoutePlan(name: "t", mode: .driving, path: TestGeo.straight(3000))
        let sim = MotionSimulator(plan: plan, profile: profile)
        let samples = run(sim)
        XCTAssertTrue(sim.isFinished)
        let maxV = samples.map(\.speed).max() ?? 0
        XCTAssertEqual(maxV, 20, accuracy: 0.01, "reaches but never exceeds cruise")
        XCTAssertEqual(samples.last?.speed, 0)
        XCTAssertEqual(samples.last?.distanceRemaining ?? 99, 0, accuracy: 0.01)
        // Accelerating from 0 at 2 m/s² must take ~10 s to reach 20 m/s.
        let firstCruise = samples.firstIndex { $0.speed >= 19.99 }!
        XCTAssertEqual(Double(firstCruise + 1) * 0.5, 10, accuracy: 1)
        // Distance is monotonic.
        for (a, b) in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.distanceTravelled + 1e-9, a.distanceTravelled)
        }
    }

    func testTrainStopsAtEveryStationThenAccelerates() {
        var profile = TravelMode.train.defaultProfile
        profile.speedVariation = 0
        profile.stopDwell = 30
        let path = TestGeo.straight(12_000)
        let stops = [3000.0, 6500, 9000].enumerated().map { i, d in
            RouteStop(id: i, name: "S\(i)", coordinate: path.coordinate(at: d), distance: d)
        }
        let plan = RoutePlan(name: "train", mode: .train, path: path, stops: stops)
        let sim = MotionSimulator(plan: plan, profile: profile)
        let dt = 0.5
        let samples = run(sim, dt: dt)
        XCTAssertTrue(sim.isFinished)

        for stop in stops {
            // There is a run of dwelling samples at the stop with speed 0.
            let atStop = samples.filter { $0.phase == .dwelling && abs($0.distanceTravelled - stop.distance) < profile.spacing }
            XCTAssertFalse(atStop.isEmpty, "stops at \(stop.name)")
            XCTAssertTrue(atStop.allSatisfy { $0.speed == 0 })
            XCTAssertEqual(Double(atStop.count) * dt, 30, accuracy: 1.5, "dwells ~30 s at \(stop.name)")
            // Shortly before: braking. Shortly after: accelerating.
            let before = samples.last { $0.distanceTravelled < stop.distance - 200 && $0.distanceTravelled > stop.distance - 400 }
            XCTAssertNotNil(before)
            XCTAssertLessThan(before!.speed, profile.cruise, "slows before \(stop.name)")
            let after = samples.first { $0.distanceTravelled > stop.distance + 50 }
            XCTAssertEqual(after?.phase, .accelerating)
        }
        // Never brakes harder than ~1.4 × service braking, never accelerates harder than allowed.
        for (a, b) in zip(samples, samples.dropFirst()) where ![.dwelling, .finished].contains(b.phase) && a.phase != .dwelling {
            let acc = (b.speed - a.speed) / dt
            XCTAssertLessThanOrEqual(acc, profile.acceleration + 1e-6)
            XCTAssertGreaterThanOrEqual(acc, -profile.deceleration * 1.4 - 1e-6)
        }
        // Gets reasonably close to the 120 km/h cruise between far apart stops.
        XCTAssertGreaterThan(samples.map(\.speedKmh).max()!, 110)
    }

    func testSlowsDownInSharpCurve() {
        var profile = TravelMode.driving.defaultProfile
        profile.speedVariation = 0
        profile.cruiseKmh = 80
        // 1 km east, then a 90° corner, then 1 km north.
        let path = Polyline([TestGeo.p(0, 0), TestGeo.p(1000, 0), TestGeo.p(1000, 1000)])
        let plan = RoutePlan(name: "corner", mode: .driving, path: path)
        let sim = MotionSimulator(plan: plan, profile: profile)
        let samples = run(sim, dt: 0.25)
        let nearCorner = samples.filter { abs($0.distanceTravelled - 1000) < 8 }
        XCTAssertFalse(nearCorner.isEmpty)
        let cornerSpeed = nearCorner.map(\.speedKmh).min()!
        XCTAssertLessThan(cornerSpeed, 40, "brakes for the corner")
        XCTAssertGreaterThan(cornerSpeed, 5, "but does not stop")
        let straight = samples.filter { $0.distanceTravelled > 300 && $0.distanceTravelled < 600 }
        XCTAssertEqual(straight.map(\.speedKmh).max()!, 80, accuracy: 0.5)
    }

    func testGentleCurveKeepsSpeed() {
        var profile = TravelMode.train.defaultProfile
        profile.speedVariation = 0
        // Arc with 2 km radius: allowed sqrt(0.65*2000)=36 m/s = 130 km/h > 120.
        var pts: [Coordinate] = []
        for k in 0...60 {
            let a = Double(k) / 60 * (.pi / 2)
            pts.append(TestGeo.p(2000 * sin(a), 2000 - 2000 * cos(a)))
        }
        let sim = MotionSimulator(plan: RoutePlan(name: "arc", mode: .train, path: Polyline(pts)), profile: profile)
        let samples = run(sim)
        let middle = samples.filter { $0.distanceTravelled > 1200 && $0.distanceTravelled < 1800 }
        XCTAssertGreaterThan(middle.map(\.speedKmh).min()!, 115)
    }

    func testUserBrakeStopsAndResumes() {
        var profile = TravelMode.driving.defaultProfile
        profile.speedVariation = 0
        let sim = MotionSimulator(plan: RoutePlan(name: "b", mode: .driving, path: TestGeo.straight(5000)), profile: profile)
        for _ in 0..<40 { sim.step(0.5) }
        XCTAssertGreaterThan(sim.currentSpeed, 10)
        sim.userBrake = true
        for _ in 0..<40 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSpeed, 0)
        XCTAssertEqual(sim.currentSample().phase, .stoppedByUser)
        let held = sim.currentSample().distanceTravelled
        for _ in 0..<10 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSample().distanceTravelled, held, "stays put while braked")
        sim.userBrake = false
        sim.step(0.5)
        XCTAssertEqual(sim.currentSample().phase, .accelerating)
        XCTAssertGreaterThan(sim.currentSpeed, 0)
    }

    func testSpeedChangeWhileMoving() {
        var profile = TravelMode.driving.defaultProfile
        profile.speedVariation = 0
        profile.cruiseKmh = 36
        let sim = MotionSimulator(plan: RoutePlan(name: "c", mode: .driving, path: TestGeo.straight(10_000)), profile: profile)
        for _ in 0..<60 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSpeed, 10, accuracy: 0.01)
        profile.cruiseKmh = 108
        sim.update(profile: profile)
        for _ in 0..<60 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSpeed, 30, accuracy: 0.01)
        profile.cruiseKmh = 18
        profile.deceleration = 4 // forces envelope rebuild
        sim.update(profile: profile)
        let before = sim.currentSample().distanceTravelled
        for _ in 0..<60 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSpeed, 5, accuracy: 0.01)
        XCTAssertGreaterThan(sim.currentSample().distanceTravelled, before)
    }

    func testReverseGoesBackAndForth() {
        var profile = TravelMode.walking.defaultProfile
        profile.speedVariation = 0
        profile.cruiseKmh = 7.2
        let plan = RoutePlan(name: "r", mode: .walking, path: TestGeo.straight(100), startName: "A", endName: "B")
        let sim = MotionSimulator(plan: plan, profile: profile, endBehavior: .reverse)
        var maxLap = 0
        var farthestEast = 0.0
        for _ in 0..<600 {
            let s = sim.step(0.5)
            maxLap = max(maxLap, s.lap)
            farthestEast = max(farthestEast, Geo.distance(TestGeo.origin, s.coordinate))
        }
        XCTAssertFalse(sim.isFinished)
        XCTAssertGreaterThanOrEqual(maxLap, 2)
        XCTAssertEqual(farthestEast, 100, accuracy: 2)
        XCTAssertEqual(sim.plan.startName == "A" || sim.plan.startName == "B", true)
    }

    func testDegenerateInputsDoNotCrash() {
        let empty = MotionSimulator(plan: RoutePlan(name: "e", mode: .walking, path: Polyline([])),
                                    profile: TravelMode.walking.defaultProfile)
        _ = empty.step(1)
        _ = empty.currentSample()
        let one = MotionSimulator(plan: RoutePlan(name: "o", mode: .walking, path: Polyline([TestGeo.origin])),
                                  profile: TravelMode.walking.defaultProfile)
        _ = one.step(1)
        var bad = TravelMode.driving.defaultProfile
        bad.cruiseKmh = .nan
        bad.acceleration = -5
        bad.deceleration = 0
        let sim = MotionSimulator(plan: RoutePlan(name: "x", mode: .driving, path: TestGeo.straight(200)), profile: bad)
        _ = run(sim)
        XCTAssertTrue(sim.isFinished)
        _ = sim.step(.infinity)
    }

    func testStopsOutsideRouteIgnored() {
        let path = TestGeo.straight(1000)
        let stops = [RouteStop(id: 0, name: "start", coordinate: path.coordinate(at: 0), distance: 0),
                     RouteStop(id: 1, name: "past", coordinate: path.coordinate(at: 1000), distance: 5000),
                     RouteStop(id: 2, name: "mid", coordinate: path.coordinate(at: 500), distance: 500)]
        let plan = RoutePlan(name: "s", mode: .train, path: path, stops: stops)
        XCTAssertEqual(plan.stops.map(\.name), ["mid"])
    }

    func testGPXRoundTrip() throws {
        var profile = TravelMode.cycling.defaultProfile
        profile.speedVariation = 0
        let path = Polyline([TestGeo.p(0, 0), TestGeo.p(500, 0), TestGeo.p(500, 500)])
        let stop = RouteStop(id: 0, name: "Café & <Bar>", coordinate: path.coordinate(at: 500), distance: 500)
        let plan = RoutePlan(name: "Tour", mode: .cycling, path: path, stops: [stop])
        let xml = GPX.export(plan: plan, profile: profile, start: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(xml.contains("Café &amp; &lt;Bar&gt;"))
        let parsed = try GPX.parse(Data(xml.utf8))
        XCTAssertEqual(parsed.name, "Tour")
        XCTAssertGreaterThan(parsed.points.count, 100)
        XCTAssertEqual(parsed.waypoints.first?.name, "Café & <Bar>")
        XCTAssertEqual(Polyline(parsed.points).length, 1000, accuracy: 15)
    }

    func testGPXRejectsGarbage() {
        XCTAssertThrowsError(try GPX.parse(Data("not xml".utf8)))
        XCTAssertThrowsError(try GPX.parse(Data("<gpx></gpx>".utf8)))
    }
}

final class CodableTests: XCTestCase {
    func testPlanRoundTrip() throws {
        let path = TestGeo.straight(1000)
        let plan = RoutePlan(name: "p", mode: .train, path: path,
                             stops: [RouteStop(id: 0, name: "m", coordinate: path.coordinate(at: 500), distance: 500)],
                             startName: "A", endName: "B")
        let data = try JSONEncoder().encode(plan)
        let back = try JSONDecoder().decode(RoutePlan.self, from: data)
        XCTAssertEqual(back.stops.map(\.name), ["m"])
        XCTAssertEqual(back.length, plan.length, accuracy: 0.01)
        XCTAssertEqual(back.startName, "A")
    }

    func testBrakeAtStationThenContinue() {
        var profile = TravelMode.train.defaultProfile
        profile.speedVariation = 0
        profile.stopDwell = 5
        let path = TestGeo.straight(4000)
        let plan = RoutePlan(name: "b", mode: .train, path: path,
                             stops: [RouteStop(id: 0, name: "X", coordinate: path.coordinate(at: 2000), distance: 2000)])
        let sim = MotionSimulator(plan: plan, profile: profile)
        // Run until dwelling at X, brake during dwell, then release.
        var guardSteps = 0
        while sim.currentSample().phase != .dwelling && guardSteps < 10_000 { sim.step(0.5); guardSteps += 1 }
        sim.userBrake = true
        for _ in 0..<40 { sim.step(0.5) }
        XCTAssertEqual(sim.currentSpeed, 0)
        sim.userBrake = false
        for _ in 0..<2000 where !sim.isFinished { sim.step(0.5) }
        XCTAssertTrue(sim.isFinished, "continues after brake at a station")
    }
}
