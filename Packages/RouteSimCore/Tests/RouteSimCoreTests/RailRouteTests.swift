import XCTest
@testable import RouteSimCore

/// Builds Overpass-like JSON for a synthetic line A - B - C - D running east.
enum RailFixture {
    static func json(reverseSecondWay: Bool = true, includeBackRoute: Bool = true, unnamedStop: Bool = false) -> Data {
        let p = TestGeo.p
        let w1 = [p(0, 0), p(2000, 0), p(4000, 50)]
        var w2 = [p(4000, 50), p(6000, 200), p(8000, 200)]
        if reverseSecondWay { w2.reverse() }
        let w3 = [p(8000, 200), p(10_000, 200), p(12_000, 0)]

        func geom(_ pts: [Coordinate]) -> [[String: Double]] { pts.map { ["lat": $0.latitude, "lon": $0.longitude] } }
        let stopCoords = [p(100, 5), p(4000, 60), p(8000, 205), p(11_900, 3)]
        let names = ["Alpha", unnamedStop ? nil : "Bravo", "Charlie", "Delta"]

        var elements: [[String: Any]] = []
        func relation(id: Int, ways: [[Coordinate]], stopOrder: [Int], name: String, route: String) -> [String: Any] {
            var members: [[String: Any]] = []
            for i in stopOrder {
                members.append(["type": "node", "ref": 100 + i, "role": "stop",
                                "lat": stopCoords[i].latitude, "lon": stopCoords[i].longitude])
            }
            members.append(["type": "node", "ref": 200 + stopOrder[1], "role": "platform",
                            "lat": stopCoords[stopOrder[1]].latitude, "lon": stopCoords[stopOrder[1]].longitude])
            for (k, w) in ways.enumerated() {
                members.append(["type": "way", "ref": 300 + k, "role": "", "geometry": geom(w)])
            }
            return ["type": "relation", "id": id, "members": members,
                    "tags": ["type": "route", "route": route, "ref": name, "name": "\(name) line"]]
        }
        elements.append(relation(id: 1, ways: [w1, w2, w3], stopOrder: [0, 1, 2, 3], name: "RE 1", route: "train"))
        if includeBackRoute {
            elements.append(relation(id: 2, ways: [w3.reversed(), w2.reversed(), w1.reversed()],
                                     stopOrder: [3, 2, 1, 0], name: "RE 1", route: "train"))
        }
        for (i, c) in stopCoords.enumerated() {
            var tags: [String: String] = ["public_transport": "stop_position"]
            if let n = names[i] { tags["name"] = n }
            elements.append(["type": "node", "id": 100 + i, "lat": c.latitude, "lon": c.longitude, "tags": tags])
        }
        // Named platform next to Bravo.
        elements.append(["type": "node", "id": 201, "lat": stopCoords[1].latitude, "lon": stopCoords[1].longitude,
                         "tags": ["public_transport": "platform", "name": "Bravo Bf"]])
        return try! JSONSerialization.data(withJSONObject: ["elements": elements])
    }
}

final class RailRouteTests: XCTestCase {
    func testFindsLineWithIntermediateStopsInDirection() throws {
        let from = TestGeo.p(50, 30)     // near Alpha
        let to = TestGeo.p(11_950, 20)   // near Delta
        let cands = try RailRoute.candidates(from: RailFixture.json(), from: from, to: to)
        XCTAssertEqual(cands.first?.id, 1, "picks the eastbound relation")
        let plan = try XCTUnwrap(cands.first?.plan)
        XCTAssertEqual(plan.mode, .train)
        XCTAssertEqual(plan.startName, "Alpha")
        XCTAssertEqual(plan.endName, "Delta")
        XCTAssertEqual(plan.stops.map(\.name), ["Bravo", "Charlie"])
        XCTAssertGreaterThan(plan.length, 11_000)
        XCTAssertLessThan(plan.length, 13_000)
        XCTAssertEqual(cands.first?.gapCount, 0, "reversed way is joined correctly")
        // Stops lie on increasing distances.
        XCTAssertLessThan(plan.stops[0].distance, plan.stops[1].distance)
        XCTAssertEqual(plan.stops[0].distance, 4000, accuracy: 150)
    }

    func testOppositeDirectionUsesBackRelation() throws {
        let cands = try RailRoute.candidates(from: RailFixture.json(), from: TestGeo.p(11_950, 20), to: TestGeo.p(4000, 70))
        let plan = try XCTUnwrap(cands.first?.plan)
        XCTAssertEqual(cands.first?.id, 2)
        XCTAssertEqual(plan.startName, "Delta")
        XCTAssertEqual(plan.endName, "Bravo")
        XCTAssertEqual(plan.stops.map(\.name), ["Charlie"])
    }

    func testOnlyOneDirectionMappedFailsBackwards() {
        let data = RailFixture.json(includeBackRoute: false)
        XCTAssertThrowsError(try RailRoute.candidates(from: data, from: TestGeo.p(11_950, 20), to: TestGeo.p(50, 30))) {
            XCTAssertEqual($0 as? RailRoute.RailError, .noRoutes)
        }
    }

    func testUnnamedStopTakesPlatformName() throws {
        let cands = try RailRoute.candidates(from: RailFixture.json(unnamedStop: true),
                                             from: TestGeo.p(50, 30), to: TestGeo.p(11_950, 20))
        XCTAssertEqual(cands.first?.plan.stops.first?.name, "Bravo Bf")
    }

    func testTooFarAwayFails() {
        XCTAssertThrowsError(try RailRoute.candidates(from: RailFixture.json(), from: TestGeo.p(0, 5000), to: TestGeo.p(12_000, 5000)))
    }

    func testBadJSON() {
        XCTAssertThrowsError(try RailRoute.candidates(from: Data("{}".utf8), from: TestGeo.origin, to: TestGeo.origin))
        XCTAssertThrowsError(try RailRoute.candidates(from: Data("{\"elements\":[]}".utf8), from: TestGeo.origin, to: TestGeo.origin)) {
            XCTAssertEqual($0 as? RailRoute.RailError, .noRoutes)
        }
    }

    func testQueryMentionsBothPlaces() {
        let q = RailRoute.query(from: Coordinate(latitude: 53.55, longitude: 10.0), to: Coordinate(latitude: 52.52, longitude: 13.37))
        XCTAssertTrue(q.contains("53.550000,10.000000"))
        XCTAssertTrue(q.contains("52.520000,13.370000"))
        XCTAssertTrue(q.contains("rel.ra.rb"))
        XCTAssertTrue(q.contains("out geom"))
    }

    func testAssembleHandlesFirstWayBackwards() {
        let p = TestGeo.p
        let (pts, gaps) = RailRoute.assemble(ways: [[p(100, 0), p(0, 0)], [p(100, 0), p(200, 0)]])
        XCTAssertEqual(gaps, 0)
        XCTAssertEqual(Polyline(pts).length, 200, accuracy: 1)
        XCTAssertEqual(Geo.distance(pts.first!, p(0, 0)), 0, accuracy: 0.5)
    }

    func testTrainSimulationOnFoundRoute() throws {
        let plan = try XCTUnwrap(RailRoute.candidates(from: RailFixture.json(), from: TestGeo.p(50, 30), to: TestGeo.p(11_950, 20)).first?.plan)
        var profile = TravelMode.train.defaultProfile
        profile.speedVariation = 0
        let run = MotionSimulator.simulate(plan: plan, profile: profile, dt: 1)
        let dwellSeconds = run.filter { $0.sample.phase == .dwelling }.count
        XCTAssertEqual(Double(dwellSeconds), 2 * profile.stopDwell, accuracy: 3)
        XCTAssertEqual(run.last?.sample.phase, .finished)
    }
}
