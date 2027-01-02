import XCTest
@testable import RouteSimCore

final class MotionLegTests: XCTestCase {
    private func plan(stops: [RouteStop] = []) -> RoutePlan {
        RoutePlan(name: "t", mode: .train,
                  path: Polyline([TestGeo.p(0, 0), TestGeo.p(3000, 0), TestGeo.p(3000, 3000)]), stops: stops)
    }

    func testDestination() {
        let p = Geo.destination(from: TestGeo.origin, bearing: 90, distance: 500)
        XCTAssertEqual(Geo.distance(TestGeo.origin, p), 500, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(TestGeo.origin, p), 90, accuracy: 0.1)
    }

    func testLegCarriesSpeedAndNeverPassesAStop() {
        let stop = RouteStop(id: 0, name: "Halt", coordinate: TestGeo.p(2000, 0), distance: 2000, dwell: 20)
        let sim = MotionSimulator(plan: plan(stops: [stop]), profile: TravelMode.train.defaultProfile)
        var sawStandstill = false, sawFast = false
        while !sim.isFinished {
            let sample = sim.step(1)
            let leg = sim.leg(seconds: 8)
            XCTAssertGreaterThanOrEqual(leg.points.count, 2)
            XCTAssertGreaterThan(leg.speed, 0)
            XCTAssertGreaterThan(leg.step, 0)
            XCTAssertLessThan(Geo.distance(leg.points[0], sample.coordinate), 0.1)
            XCTAssertTrue(leg.points.allSatisfy(\.isValid))
            let length = Polyline(leg.points).length
            if sample.speed == 0 {
                sawStandstill = true
                XCTAssertTrue(leg.isStandstill)
            } else {
                XCTAssertEqual(leg.speed, max(sample.speed, MotionLeg.standstillSpeed))
                XCTAssertLessThanOrEqual(length, max(1.1, sample.speed * 8 + 1))
                if let next = sample.nextStop {
                    XCTAssertLessThanOrEqual(sample.distanceTravelled + length, next.distance + 1.1)
                }
            }
            if sample.speed > 25 { sawFast = true }
        }
        XCTAssertTrue(sawStandstill)
        XCTAssertTrue(sawFast)
        XCTAssertTrue(sim.leg(seconds: 8).isStandstill, "at the destination")
    }

    /// Plays the legs like the iPhone does and compares with the simulation.
    func testDeviceStaysCloseToTheSimulation() {
        let stop = RouteStop(id: 0, name: "Halt", coordinate: TestGeo.p(2000, 0), distance: 2000, dwell: 20)
        for mode in TravelMode.allCases {
            let sim = MotionSimulator(plan: plan(stops: [stop]), profile: mode.defaultProfile)
            var feed = MotionFeed()
            var line = Polyline([]), speed = 0.0, sentAt = 0.0, sent = 0, ticks = 0
            var t = 0.0
            while !sim.isFinished {
                let sample = sim.step(1)
                t += 1
                ticks += 1
                if feed.needsLeg(for: sample, at: t) {
                    let leg = sim.leg(seconds: feed.lookahead)
                    (line, speed, sentAt) = (Polyline(leg.points), leg.speed, t)
                    feed.markSent(sample, at: t)
                    sent += 1
                }
                let device = line.coordinate(at: speed * (t - sentAt))
                XCTAssertLessThan(Geo.distance(device, sample.coordinate), max(3, 0.6 * sample.speed + 1), "\(mode)")
                XCTAssertEqual(speed, sample.speed, accuracy: max(0.3, 0.04 * sample.speed + 0.02), "\(mode)")
            }
            XCTAssertLessThan(Double(sent), Double(ticks) * 0.9, "\(mode): steady driving needs few legs")
        }
    }

    func testFeedTimingAndCoasting() {
        let sim = MotionSimulator(plan: plan(), profile: TravelMode.driving.defaultProfile)
        var sample = sim.step(1)
        for _ in 0..<30 { sample = sim.step(1) }
        var feed = MotionFeed(lookahead: 8)
        XCTAssertTrue(feed.needsLeg(for: sample, at: 100))
        feed.markSent(sample, at: 100)
        XCTAssertFalse(feed.needsLeg(for: sample, at: 100))
        XCTAssertTrue(feed.needsLeg(for: sample, at: 104), "refreshed before the leg ends")
        XCTAssertEqual(feed.coasting(at: 103), 5, accuracy: 0.001)
        XCTAssertEqual(feed.coasting(at: 200), 0)
        var standing = sample
        standing.speed = 0
        XCTAssertTrue(feed.needsLeg(for: standing, at: 100.5), "stopping is sent at once")
        feed.reset()
        XCTAssertTrue(feed.needsLeg(for: sample, at: 101))
    }
}
