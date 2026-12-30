import XCTest
@testable import RouteSimCore

final class TransitRouteTests: XCTestCase {
    private func encode(_ pts: [Coordinate]) -> String {
        var out = "", last = (0, 0)
        func put(_ v: Int) {
            var n = v < 0 ? ~(v << 1) : v << 1
            while n >= 0x20 { out.unicodeScalars.append(Unicode.Scalar(UInt8((n & 0x1f | 0x20) + 63))); n >>= 5 }
            out.unicodeScalars.append(Unicode.Scalar(UInt8(n + 63)))
        }
        for p in pts {
            let now = (Int((p.latitude * 1e6).rounded()), Int((p.longitude * 1e6).rounded()))
            put(now.0 - last.0)
            put(now.1 - last.1)
            last = now
        }
        return out
    }

    private func stop(_ name: String, _ c: Coordinate) -> [String: Any] { ["name": name, "lat": c.latitude, "lon": c.longitude] }

    /// A train running east from x0 to x1 (metres), halting at `halts`.
    private func train(_ name: String, _ x0: Double, _ x1: Double, halts: [Double] = [], mode: String = "REGIONAL_RAIL",
                       spacing: Double = 500, extra: [String: Any] = [:]) -> [String: Any] {
        let shape = Array(stride(from: x0, to: x1, by: spacing)) + [x1]
        var leg: [String: Any] = [
            "mode": mode, "displayName": name, "agencyName": "Testbahn",
            "from": stop("S\(Int(x0))", TestGeo.p(x0, 10)), "to": stop("S\(Int(x1))", TestGeo.p(x1, 10)),
            "intermediateStops": halts.map { stop("H\(Int($0))", TestGeo.p($0, 20)) },
            "legGeometry": ["points": encode(shape.map { TestGeo.p($0, 0) }), "precision": 6, "length": shape.count],
        ]
        leg.merge(extra) { $1 }
        return leg
    }

    private var walk: [String: Any] {
        ["mode": "WALK", "from": stop("START", TestGeo.p(0, 4000)), "to": stop("x", TestGeo.p(0, 0)),
         "legGeometry": ["points": "", "precision": 6]]
    }

    private func parse(_ itineraries: [[[String: Any]]]) throws -> TransitRoute.Result {
        try TransitRoute.candidates(from: JSONSerialization.data(withJSONObject: ["itineraries": itineraries.map { ["legs": $0] }]))
    }

    func testDirectTrainWithHalts() throws {
        let r = try parse([[walk, train("RE15 (90267)", 0, 30_000, halts: [10_000, 20_000]), walk]])
        let c = try XCTUnwrap(r.exact.first)
        XCTAssertEqual(c.title, "RE15 · Testbahn")
        XCTAssertEqual(c.plan.mode, .train)
        XCTAssertEqual(c.plan.startName, "S0", "the walk to the station is not part of the ride")
        XCTAssertEqual(c.plan.length, 30_000, accuracy: 50)
        XCTAssertEqual(c.plan.stops.map(\.name), ["H10000", "H20000"])
        XCTAssertEqual(c.plan.stops[1].distance, 20_000, accuracy: 50)
    }

    func testChangeOfTrainsBecomesAStop() throws {
        let r = try parse([[train("RE1", 0, 10_000, halts: [5000]), walk, train("IC 7", 10_100, 30_000, halts: [20_000], mode: "LONG_DISTANCE")]])
        let c = try XCTUnwrap(r.exact.first)
        XCTAssertEqual(c.title, "RE1 + IC 7")
        XCTAssertEqual(c.plan.stops.map(\.name), ["H5000", "S10100 (Umstieg)", "H20000"])
        XCTAssertEqual(c.plan.stops[1].distance, 10_000, accuracy: 20)
        XCTAssertEqual(c.plan.stops[2].distance, 20_000, accuracy: 50)
        XCTAssertEqual(c.plan.length, 30_000, accuracy: 50)
        XCTAssertTrue(c.subtitle.contains("2 Zwischenhalte · 1 Umstieg"))
    }

    func testDuplicatesKeepTheBetterTrackAndDirectTrainsComeFirst() throws {
        let r = try parse([
            [train("RE1", 0, 10_000), train("RE2", 10_000, 30_000)],
            [train("RE15", 0, 30_000, halts: [10_000], spacing: 3000)],
            [train("RE15 (90267)", 0, 30_000, halts: [10_000], spacing: 200)],
            [train("ICE 1", 0, 30_000, mode: "HIGHSPEED_RAIL")],
            [train("ICE 2", 0, 30_000, mode: "HIGHSPEED_RAIL")],
        ])
        XCTAssertEqual(r.exact.map(\.title), ["RE15 · Testbahn", "ICE 1 · Testbahn", "RE1 + RE2"])
        XCTAssertGreaterThan(r.exact[0].plan.path.points.count, 100)
        XCTAssertEqual(Set(r.exact.map(\.id)).count, 3)
    }

    func testStraightLinesAreMarkedAndCancelledTrainsSkipped() throws {
        let r = try parse([
            [train("IC 1", 0, 60_000, halts: [30_000], mode: "LONG_DISTANCE", spacing: 30_000)],
            [train("RE1", 0, 30_000, extra: ["cancelled": true])],
        ])
        XCTAssertTrue(r.exact.isEmpty)
        XCTAssertEqual(r.coarse.count, 1)
        XCTAssertTrue(r.coarse[0].subtitle.contains("vereinfacht"))
    }

    func testDamagedShapeFallsBackToStations() throws {
        let r = try parse([[train("RB 1", 0, 8000, halts: [4000], extra: ["legGeometry": ["points": "", "precision": 6]])]])
        XCTAssertEqual(try XCTUnwrap(r.exact.first).plan.length, 8000, accuracy: 50)
        XCTAssertThrowsError(try TransitRoute.candidates(from: Data("{}".utf8)))
    }

    func testDecodesReferencePolyline() {
        let pts = TransitRoute.decode(polyline: "_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5)
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[2].latitude, 43.252, accuracy: 1e-9)
        XCTAssertEqual(pts[2].longitude, -126.453, accuracy: 1e-9)
    }

    func testLineNames() throws {
        for (raw, name) in [("GX030600", "GX"), ("RE1 (4411)", "RE1"), ("ICE 1704", "ICE 1704"), ("12345", "12345")] {
            XCTAssertEqual(try parse([[train(raw, 0, 5000)]]).exact.first?.title, "\(name) · Testbahn")
        }
    }

    func testURL() {
        let u = TransitRoute.url(from: Coordinate(latitude: 53.05, longitude: 7.33), to: Coordinate(latitude: 52.79, longitude: 7.24)).absoluteString
        XCTAssertTrue(u.contains("fromPlace=53.050000,7.330000"), u)
        XCTAssertTrue(u.contains("transitModes=RAIL"))
    }

    // MARK: Fallback

    private func result(coarse: Bool = false) throws -> TransitRoute.Result {
        try parse([[train("RE1", 0, 30_000, spacing: coarse ? 30_000 : 500)]])
    }

    func testTimetableHitNeedsNoMap() async throws {
        let hit = try result()
        let found = try await TrainSearch.search(radius: 700, timetable: { hit }, map: { _ in XCTFail("not needed"); return [] })
        XCTAssertEqual(found.count, 1)
    }

    func testWidensRadiusWhenTimetableIsDown() async throws {
        let hit = try result().exact
        var asked: [Int] = []
        let found = try await TrainSearch.search(radius: 700, timetable: { throw URLError(.timedOut) }, map: { r in
            asked.append(r)
            if r < 8000 { throw RailRoute.RailError.noRoutes }
            return hit
        })
        XCTAssertEqual(asked, [700, 2500, 8000])
        XCTAssertEqual(found.count, 1)
    }

    func testCoarseConnectionIsBetterThanNothing() async throws {
        let coarse = try result(coarse: true)
        XCTAssertTrue(coarse.exact.isEmpty)
        let found = try await TrainSearch.search(radius: 700, timetable: { coarse }, map: { _ in throw URLError(.timedOut) })
        XCTAssertEqual(found.count, 1)
    }

    func testErrors() async {
        func error(_ timetable: @escaping () async throws -> TransitRoute.Result) async -> RailRoute.RailError? {
            do {
                _ = try await TrainSearch.search(radius: 700, timetable: timetable, map: { _ in throw RailRoute.RailError.network("x") })
                return nil
            } catch { return error as? RailRoute.RailError }
        }
        let empty = await error { TransitRoute.Result() }
        XCTAssertEqual(empty, .noRoutes, "the timetable did answer: there is no train")
        let down = await error { throw URLError(.timedOut) }
        XCTAssertEqual(down, .network("x"))
    }
}
