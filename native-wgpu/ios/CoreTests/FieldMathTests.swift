import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// FieldMathTest, ported; and the avalanche advisory's parsing.
final class FieldMathTests: XCTestCase {
    func testNztmMatchesKnownPositions() {
        // Aoraki/Mount Cook's summit (LINZ: about 1,369,290 E 5,169,140 N).
        let g = NzGrid.nztm(-43.5950, 170.1418)
        XCTAssertEqual(1369289, g.easting, accuracy: 2); XCTAssertEqual(5169138, g.northing, accuracy: 2)
    }
    func testTopo50Sheets() {
        XCTAssertEqual("BX15", NzGrid.sheet(NzGrid.nztm(-43.5950, 170.1418)))
        XCTAssertEqual("BQ31", NzGrid.sheet(NzGrid.nztm(-41.2784, 174.7767)))
        XCTAssertEqual("BJ29", NzGrid.sheet(NzGrid.nztm(-39.2968, 174.0634)))
        XCTAssertEqual(42, NzGrid.ROWS.count); XCTAssertEqual("AS", NzGrid.ROWS.first); XCTAssertEqual("CK", NzGrid.ROWS.last)
        XCTAssertNil(NzGrid.sheet(NzGrid.Grid(easting: 500_000, northing: 5_000_000)))
    }
    func testGridReferenceTo100Metres() {
        XCTAssertEqual("BX15 692 691", NzGrid.topo50(NzGrid.Grid(easting: 1_369_289, northing: 5_169_138)))
        XCTAssertEqual("1369 289 E  5169 138 N", NzGrid.nztmText(NzGrid.Grid(easting: 1_369_289.4, northing: 5_169_138.9)))
    }
    func testBearingsAndDistances() {
        let a = Coordinate(170.0, -43.0), b = Coordinate(170.0, -42.99)
        XCTAssertEqual(0, FieldGeo.bearing(a, b), accuracy: 0.01); XCTAssertEqual(1112, FieldGeo.meters(a, b), accuracy: 2)
        XCTAssertEqual(90, FieldGeo.bearing(Coordinate(170.0, -43.0), Coordinate(170.01, -43.0)), accuracy: 0.1)
        XCTAssertEqual("1.11 km", FieldGeo.distance(1112)); XCTAssertEqual("640 m", FieldGeo.distance(640.2))
        XCTAssertEqual("1:24:05", FieldGeo.duration(5045_000)); XCTAssertEqual("24:05", FieldGeo.duration(1445_000))
        XCTAssertEqual("2,345 m", FieldGeo.height(2345.4)); XCTAssertEqual("−640 m", FieldGeo.signedHeight(-640))
        XCTAssertEqual("359°", FieldGeo.degrees(-1)); XCTAssertEqual("0°", FieldGeo.degrees(359.7))
    }
    func testWaypointsRoundTripAndGpx() {
        let w = Waypoint(id: "a", name: "Hut <A> & co", kind: 1, note: "", point: Coordinate(170.1, -43.5), height: 812.25, created: 5)
        let back = WaypointStore.parse(WaypointStore.encode([w]))
        XCTAssertEqual([w], back)
        let gpx = String(decoding: WaypointStore.gpx([w]), as: UTF8.self)
        XCTAssertTrue(gpx.contains("<name>Hut &lt;A&gt; &amp; co</name>")); XCTAssertTrue(gpx.contains("<ele>812.2</ele>") || gpx.contains("<ele>812.3</ele>"))
        XCTAssertTrue(gpx.contains("<sym>Drinking Water</sym>"))
    }
    func testAvalancheRegionsAndForecasts() {
        let geometry = "{\\\"layers\\\":[{\\\"geometry\\\":{\\\"type\\\":\\\"Polygon\\\",\\\"coordinates\\\":[[[170,-43],[171,-43],[171,-44],[170,-44],[170,-43]]]}}]}"
        let regions = Avalanche.regions("{\"regions\":[{\"id\":3,\"title\":\"Aoraki\",\"urlSegment\":\"aoraki-mt-cook\",\"geometry\":\"\(geometry)\"},{\"id\":14,\"title\":\"None\",\"geometry\":null}]}")
        XCTAssertEqual(1, regions.count); XCTAssertTrue(regions[0].contains(Coordinate(170.5, -43.5))); XCTAssertFalse(regions[0].contains(Coordinate(172, -43.5)))
        XCTAssertEqual("https://www.avalanche.net.nz/region/aoraki-mt-cook", regions[0].page)
        let f = Avalanche.forecasts("""
        {"forecasts":[{"regionId":3,"lastEdited":"2026-07-01 07:00:00","altitudeDanger":[{"rating":2,"altitudeFrom":2000,"altitudeTo":null},{"rating":3,"altitudeFrom":1500,"altitudeTo":2000},{"rating":-2,"altitudeFrom":1500}],"avalancheDangers":[{"description":"<p>Wind slab</p>"}],"importantInformation":""},
        {"regionId":3,"lastEdited":"2026-06-30 07:00:00","altitudeDanger":[]}]}
        """)
        let a = f[3]!
        XCTAssertEqual(3, a.rating); XCTAssertEqual(["Wind slab"], a.dangers); XCTAssertEqual(0, a.bands[2].rating)
        XCTAssertEqual("Above 2,000 m", a.bands[0].label(0)); XCTAssertEqual("1,500–2,000 m", a.bands[1].label(1)); XCTAssertEqual("Below 1,500 m", a.bands[2].label(2))
        XCTAssertEqual(0, Avalanche.bandAt(a, 2100)); XCTAssertEqual(1, Avalanche.bandAt(a, 1600)); XCTAssertEqual(2, Avalanche.bandAt(a, 900))
    }
}
