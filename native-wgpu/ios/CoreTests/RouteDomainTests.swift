import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// RouteDomainTest.kt, ported (the same golden data).
final class RouteDomainTests: XCTestCase {
    private func point(_ a: JSONArray) throws -> Coordinate { Coordinate(try a.getDouble(0), try a.getDouble(1)) }
    func testReferenceLengthsLocationsSamplesAndTotals() throws {
        let data = try JSONObject(try Fixtures.fixture("route-goldens.json"))
        let cases = try data.getJSONArray("cases")
        for i in 0..<cases.length() {
            let c = try cases.getJSONObject(i)
            let rows = try c.getJSONArray("points")
            let points = try (0..<rows.length()).map { try point(try rows.getJSONArray($0)) }
            XCTAssertEqual(try c.getDouble("length"), NativeGeo.length(points), accuracy: 1e-6)
            let locator = NativeGeo.Locator(points)
            let locations = try c.getJSONArray("locations")
            for j in 0..<locations.length() {
                let row = try locations.getJSONObject(j)
                let expected = try point(try row.getJSONArray("point"))
                let actual = locator.at(try row.getDouble("distance"))!
                XCTAssertEqual(expected.longitude, actual.longitude, accuracy: 1e-10)
                XCTAssertEqual(expected.latitude, actual.latitude, accuracy: 1e-10)
            }
            let heights = try c.getJSONArray("heights")
            let actual = NativeGeo.totals(try (0..<heights.length()).map { heights.isNull($0) ? nil : try heights.getDouble($0) })
            let expected = try c.getJSONObject("totals")
            XCTAssertEqual(try expected.getDouble("gain"), actual.ascent, accuracy: 1e-8)
            XCTAssertEqual(try expected.getDouble("loss"), actual.descent, accuracy: 1e-8)
            XCTAssertEqual(try expected.getBoolean("complete"), actual.complete)
            if expected.isNull("high") { XCTAssertNil(actual.high) } else { XCTAssertEqual(try expected.getDouble("high"), actual.high!, accuracy: 1e-8) }
            let samples = NativeGeo.samples(points, limit: 25, spacing: 10000.0)
            let es = try c.getJSONArray("samples")
            XCTAssertEqual(es.length(), samples.count)
            for j in samples.indices {
                let e = try es.getJSONObject(j)
                let p = try point(try e.getJSONArray("p"))
                XCTAssertEqual(try e.getDouble("d"), samples[j].distance, accuracy: 1e-6)
                XCTAssertEqual(p.longitude, samples[j].point.longitude, accuracy: 1e-10)
                XCTAssertEqual(p.latitude, samples[j].point.latitude, accuracy: 1e-10)
            }
        }
        let rounded = try data.getJSONArray("rounded")
        for i in 0..<rounded.length() {
            let r = try rounded.getJSONObject(i)
            let value = try r.getDouble("value")
            XCTAssertEqual(try r.getDouble("result"), Coordinate(value, -43.0).rounded().longitude, "rounding \(value)")
        }
    }
    func testDragHasSingleUndoAndCancellationRestoresExactState() {
        let a = Coordinate(170.0, -43.0), b = Coordinate(170.01, -43.01), c = Coordinate(170.02, -43.02)
        let editor = RouteEditor(); editor.reset([a, b])
        XCTAssertTrue(editor.beginDrag(1)); XCTAssertTrue(editor.previewDrag(c)); XCTAssertFalse(editor.canUndo)
        XCTAssertTrue(editor.cancelDrag()); XCTAssertEqual([a, b], editor.points); XCTAssertFalse(editor.canUndo)
        XCTAssertTrue(editor.beginDrag(1))
        for i in 0..<20 { editor.previewDrag(Coordinate(170.02 + Double(i) * 0.000001, -43.02)) }
        XCTAssertTrue(editor.commitDrag()); XCTAssertTrue(editor.undo())
        XCTAssertEqual([a, b], editor.points); XCTAssertEqual(1, editor.selected); XCTAssertFalse(editor.canUndo)
    }
    func testEditLimitsAndWaypointPrecision() {
        let editor = RouteEditor(); let p = Coordinate(170.0, -43.0)
        XCTAssertEqual(.changed, editor.append(p)); XCTAssertEqual(.tooClose, editor.append(p)); XCTAssertEqual(.outsideNz, editor.append(Coordinate(164.0, -43.0)))
        XCTAssertEqual(.changed, editor.append(Coordinate(170.1, -43.1)))
        let inserted = Coordinate(170.050000123, -43.05)
        XCTAssertEqual(.changed, editor.insertAfter(0, inserted)); XCTAssertEqual(inserted, editor.points[1])
        XCTAssertTrue(editor.deleteSelected()); XCTAssertTrue(editor.undo()); XCTAssertEqual(1, editor.selected)
        editor.reset([Coordinate](repeating: p, count: 2000)); XCTAssertEqual(.limit, editor.append(p))
    }
    func testCombinesInOrderAndReversesWithoutDuplicatingJoin() throws {
        let a = Coordinate(170.0, -43.0), b = Coordinate(170.1, -43.1), c = Coordinate(170.2, -43.2)
        XCTAssertEqual([a, b, c], try NativeGeo.combine([([a, b], false), ([c, b], true)]))
        XCTAssertThrowsError(try NativeGeo.combine([((0..<1100).map { $0 % 2 == 0 ? a : b }, false), ((0..<1100).map { $0 % 2 == 0 ? b : c }, false)]))
    }
}
