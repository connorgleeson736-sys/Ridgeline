import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// GpxCodecTest, MagneticModelTest, RouteHutsTest, TrackHitsTest, ported; and the Java helpers.
final class GpxCodecTests: XCTestCase {
    private let points = [Coordinate(170.14219572, -43.5955671), Coordinate(170.15, -43.59)]
    func testFullPrecisionUnicodeNameRoundTrip() throws {
        let name = "Aoraki & <Tititea> ‘route’"
        let result = try GpxCodec.decode(try GpxCodec.encode(name, points), "ignored.gpx")
        XCTAssertEqual(name, result.name); XCTAssertEqual(points, result.points)
    }
    func testRejectsOversizeInvalidAndForeignCoordinates() {
        func reject(_ body: String) { XCTAssertThrowsError(try GpxCodec.decode(Data(body.utf8), "route.gpx"), body) }
        reject("<gpx><trk><trkseg/><trkseg/></trk></gpx>"); reject("<gpx><rte/><rte/></gpx>")
        reject("<gpx><trkpt lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
        reject("<gpx><trkpt lon='NaN' lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
        reject("<gpx><trkpt lon='160' lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
        reject("<!DOCTYPE gpx [<!ENTITY e SYSTEM 'file:///nonexistent'>]><gpx>&e;</gpx>")
        XCTAssertThrowsError(try GpxCodec.decode(Data(count: GpxCodec.MAX_BYTES + 1), "big.gpx"))
    }
    func testSegmentsAndTracksAreJoinedAndForeignPointsLeftOut() throws {
        let xml = "<gpx><metadata><name>File</name></metadata><wpt lon='170' lat='-43'><name>Hut</name></wpt><trk><name>Day 1</name><trkseg><trkpt lon='0' lat='0'/><trkpt lon='170.1' lat='-43.6'/></trkseg><trkseg><trkpt lon='170.2' lat='-43.6'/></trkseg></trk><trk><name>Day 2</name><trkseg><trkpt lon='170.3' lat='-43.6'/></trkseg></trk></gpx>"
        let r = try GpxCodec.decode(Data(xml.utf8), "x.gpx")
        XCTAssertEqual("Day 1", r.name); XCTAssertEqual([170.1, 170.2, 170.3], r.points.map { $0.longitude })
    }
    func testALongTrackIsThinned() throws {
        var xml = "<gpx><trk><trkseg>"
        for i in 0..<20_000 { let t = Double(i); xml += "<trkpt lon='\(170.0 + t * 0.00001)' lat='\(-43.6 + 0.002 * sin(t / 40))'><ele>1</ele></trkpt>" }
        let r = try GpxCodec.decode(Data((xml + "</trkseg></trk></gpx>").utf8), "Long.gpx")
        XCTAssertEqual("Long", r.name); XCTAssertTrue((500...2000).contains(r.points.count), "\(r.points.count)")
    }
    func testRouteAndWaypointFallbackNamespaces() throws {
        for tag in ["rtept", "wpt"] {
            let xml = "<g:gpx xmlns:g='http://www.topografix.com/GPX/1/1'><g:\(tag) lon='170.14219572' lat='-43.5955671'/><g:\(tag) lon='170.15' lat='-43.59'/></g:gpx>"
            let result = try GpxCodec.decode(Data(xml.utf8), "Trail.GPX")
            XCTAssertEqual("Trail", result.name); XCTAssertEqual(points, result.points)
        }
        XCTAssertEqual("Mueller-Hut-route-.gpx", GpxCodec.exportName(" Mueller Hut (route) "))
    }
}

final class MagneticModelTests: XCTestCase {
    private let model = MagneticModel(String(decoding: try! Fixtures.asset("wmm/WMM2025.COF"), as: UTF8.self))
    func testMatchesNoaaTestValues() throws {
        let ws = JRegex("\\s+")
        let rows = try Fixtures.fixture("WMM2025_TestValues.txt").split(separator: "\n").map(String.init).filter { !$0.isBlank && !$0.hasPrefix("#") }.map { ws.split($0.ktrim).map { Double($0)! } }
        XCTAssertGreaterThanOrEqual(rows.count, 10)
        for v in rows { XCTAssertEqual(v[4], model.declination(v[2], v[3], v[0], v[1]), accuracy: 0.011, "year \(v[0]) alt \(v[1]) at \(v[2]),\(v[3])") }
    }
    func testNewZealandDeclinationIsAbout20To26DegreesEast() {
        let auckland = model.declination(-36.85, 174.76, 2026.9), invercargill = model.declination(-46.41, 168.35, 2026.9)
        XCTAssertTrue((17.0...23.0).contains(auckland)); XCTAssertTrue((22.0...28.0).contains(invercargill)); XCTAssertGreaterThan(invercargill, auckland)
        XCTAssertEqual(2026.0, MagneticModel.year(1767225600000), accuracy: 1e-9) // 2026-01-01T00:00Z
    }
}

final class RouteHutsTests: XCTestCase {
    private func place(_ kind: String, _ name: String, _ lon: Double, _ lat: Double) -> PlaceSearch.Place { PlaceSearch.Place(kind: kind, name: name, alternatives: [], latitude: lat, longitude: lon, rank: 0, detail: "", link: "") }
    private lazy var places = [place("hut", "Liverpool Hut", 168.6000, -44.5000), place("hut", "Aspiring Hut", 168.7000, -44.4000), place("peak", "Mt Liverpool", 168.6005, -44.5003),
                               place("hut", "Halfway Hut", 168.6500, -44.4505), place("hut", "Far Hut", 168.6500, -44.4700)]
    private func within(_ b: [Double]) -> [PlaceSearch.Place] { places.filter { $0.longitude >= b[0] && $0.longitude <= b[2] && $0.latitude >= b[1] && $0.latitude <= b[3] } }
    private func profile(_ from: Coordinate, _ to: Coordinate) -> [NativeGeo.ProfilePoint] {
        let total = DocTracks.meters(from, to), n = max(1, Int(total / 100))
        return (0...n).map { let t = Double($0) / Double(n); return NativeGeo.ProfilePoint(point: Coordinate(from.longitude + (to.longitude - from.longitude) * t, from.latitude + (to.latitude - from.latitude) * t), distance: total * t) }
    }
    func testHutsAtTheEndsAndOnTheWayAreMarkedWhereTheyAre() {
        let p = profile(Coordinate(168.6007, -44.5002), Coordinate(168.6994, -44.4004)), total = p.last!.distance
        let marks = RouteHuts.along(p, within)
        XCTAssertEqual(["Liverpool Hut", "Halfway Hut", "Aspiring Hut"], marks.map { $0.1 })
        XCTAssertEqual(0.0, marks[0].0, accuracy: 100); XCTAssertEqual(total / 2, marks[1].0, accuracy: 300); XCTAssertEqual(total, marks[2].0, accuracy: 100)
    }
    func testHutsFarFromTheLineAndOtherPlacesAreNot() {
        let p = profile(Coordinate(168.6007, -44.5002), Coordinate(168.6994, -44.4004))
        XCTAssertFalse(RouteHuts.along(p, within).contains { $0.1 == "Far Hut" || $0.1 == "Mt Liverpool" })
        XCTAssertTrue(RouteHuts.along(profile(Coordinate(168.62, -44.52), Coordinate(168.63, -44.53)), within).isEmpty)
    }
}

final class TrackHitsTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> VectorTile.Point { VectorTile.Point(x, y) }
    func testNearestPointOnTheLine() {
        let line = [p(0, 0), p(10, 0), p(10, 10)]
        XCTAssertEqual(2.0, TrackHits.distance(line, 5, 2), accuracy: 1e-12)
        XCTAssertEqual(3.0, TrackHits.distance(line, 13, 5), accuracy: 1e-12)
        XCTAssertEqual(5.0, TrackHits.distance(line, -3, 4), accuracy: 1e-12)
    }
    func testDegenerateLines() {
        XCTAssertTrue(TrackHits.distance([], 0, 0).isInfinite)
        XCTAssertEqual(5.0, TrackHits.distance([p(0, 0)], 3, 4), accuracy: 1e-12)
        XCTAssertEqual(5.0, TrackHits.distance([p(0, 0), p(0, 0)], 3, 4), accuracy: 1e-12)
    }
    func testBoundaryClipKeepsTheInsidePieces() {
        let box = [0.0, 0.0, 1.0, 1.0]
        let parts = BoundaryIndex.clip([p(-1, 0.5), p(0.5, 0.5), p(0.5, 2), p(0.8, 2), p(0.8, 0.2)], box)
        XCTAssertEqual(2, parts.count)
        XCTAssertEqual([p(0, 0.5), p(0.5, 0.5), p(0.5, 1)], parts[0])
        XCTAssertEqual(p(0.8, 1), parts[1][0]); XCTAssertEqual(0.2, parts[1][1].y, accuracy: 1e-15)
    }
}

final class JavaHelpersTests: XCTestCase {
    func testFixedFormattingRoundsTheShortestDecimalHalfUp() {
        XCTAssertEqual("168.656166", javaFixed(168.656166, 6))
        XCTAssertEqual("0.000001", javaFixed(0.0000005, 6))
        XCTAssertEqual("-45.500000", javaFixed(-45.5, 6))
        XCTAssertEqual("1.000000", javaFixed(0.9999999, 6))
        XCTAssertEqual("12", javaFixed(11.5, 0))
        XCTAssertEqual("0.13", javaFixed(0.125, 2))
        XCTAssertEqual("-0.000000", javaFixed(-0.0000001, 6))
        XCTAssertEqual("12345678901.000000", javaFixed(12345678901, 6))
    }
    func testRoundingAndConversions() {
        XCTAssertEqual(3, jround(2.5)); XCTAssertEqual(-2, jround(-2.5)); XCTAssertEqual(0, jround(0.49999999999999994)); XCTAssertEqual(0, jround(.nan))
        XCTAssertEqual(Int(Int32.max), jint(1e20)); XCTAssertEqual(-3, jint(-3.9))
        XCTAssertEqual("Mount%20Iron%20Track%27s", javaUrlEncode("Mount Iron Track's").replacingOccurrences(of: "+", with: "%20"))
        XCTAssertEqual("a*b.c-d_e%C4%81", javaUrlEncode("a*b.c-d_eā"))
    }
    func testRegexesActAsKotlins() {
        XCTAssertEqual(["a", "b", "", "c", ""], JRegex(",").split("a,b,,c,"))
        XCTAssertEqual("Mount Iron Track", JRegex("\\bMt\\.?(?= )").replace("Mt. Iron Track", "Mount"))
        XCTAssertTrue(JRegex("\\bdays?\\b", ignoreCase: true).containsMatchIn("3-4 Days"))
        XCTAssertEqual(DocTracks.names("Mt  Iron Track"), ["Mt Iron Track", "Mount Iron Track", "Mt Iron Tracks", "Mount Iron Tracks"])
        XCTAssertEqual("c073dc44-e9aa-4c36-9b8a-75cb8365f047", DocTracks.guidOf("https://www.doc.govt.nz/link/c073dc44e9aa4c369b8a75cb8365f047.aspx"))
        XCTAssertEqual("South Ohau Hut", DocTracks.hutName("T3: South Ohau Hut"))
        XCTAssertEqual("Pinnacles Hut", DocTracks.hutName("Pinnacles Hut (Mt Somers Track)"))
        XCTAssertEqual("Old Hut (Historic 1949)", DocTracks.hutName("Old Hut (Historic 1949)"))
        XCTAssertEqual("Iron Gate Hut", DocTracks.hutName("Iron Gate Hut - 2019"))
        XCTAssertEqual("Top Crooked Hut", DocTracks.hutName("Top Crooked Hut 3PM"))
        XCTAssertEqual("siberia", DocTracks.hutKey("Siberia Hut "))
        XCTAssertEqual("x biv", DocTracks.hutKey("X Bivouac"))
    }
    func testInflatesGzip() {
        // "hello hello hello\n" three times and bytes 0-255 four times, gzipped (Python's gzip).
        let gz: [UInt8] = [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x90, 0x5c, 0x19, 0x44, 0x88, 0x30, 0x30, 0x32, 0x31, 0xb3, 0xb0, 0xb2, 0xb1, 0x73, 0x70, 0x72, 0x71, 0xf3, 0xf0, 0xf2, 0xf1, 0x0b, 0x08, 0x0a, 0x09, 0x8b, 0x88, 0x8a, 0x89, 0x4b, 0x48, 0x4a, 0x49, 0xcb, 0xc8, 0xca, 0xc9, 0x2b, 0x28, 0x2a, 0x29, 0xab, 0xa8, 0xaa, 0xa9, 0x6b, 0x68, 0x6a, 0x69, 0xeb, 0xe8, 0xea, 0xe9, 0x1b, 0x18, 0x1a, 0x19, 0x9b, 0x98, 0x9a, 0x99, 0x5b, 0x58, 0x5a, 0x59, 0xdb, 0xd8, 0xda, 0xd9, 0x3b, 0x38, 0x3a, 0x39, 0xbb, 0xb8, 0xba, 0xb9, 0x7b, 0x78, 0x7a, 0x79, 0xfb, 0xf8, 0xfa, 0xf9, 0x07, 0x04, 0x06, 0x05, 0x87, 0x84, 0x86, 0x85, 0x47, 0x44, 0x46, 0x45, 0xc7, 0xc4, 0xc6, 0xc5, 0x27, 0x24, 0x26, 0x25, 0xa7, 0xa4, 0xa6, 0xa5, 0x67, 0x64, 0x66, 0x65, 0xe7, 0xe4, 0xe6, 0xe5, 0x17, 0x14, 0x16, 0x15, 0x97, 0x94, 0x96, 0x95, 0x57, 0x54, 0x56, 0x55, 0xd7, 0xd4, 0xd6, 0xd5, 0x37, 0x34, 0x36, 0x35, 0xb7, 0xb4, 0xb6, 0xb5, 0x77, 0x74, 0x76, 0x75, 0xf7, 0xf4, 0xf6, 0xf5, 0x4f, 0x98, 0x38, 0x69, 0xf2, 0x94, 0xa9, 0xd3, 0xa6, 0xcf, 0x98, 0x39, 0x6b, 0xf6, 0x9c, 0xb9, 0xf3, 0xe6, 0x2f, 0x58, 0xb8, 0x68, 0xf1, 0x92, 0xa5, 0xcb, 0x96, 0xaf, 0x58, 0xb9, 0x6a, 0xf5, 0x9a, 0xb5, 0xeb, 0xd6, 0x6f, 0xd8, 0xb8, 0x69, 0xf3, 0x96, 0xad, 0xdb, 0xb6, 0xef, 0xd8, 0xb9, 0x6b, 0xf7, 0x9e, 0xbd, 0xfb, 0xf6, 0x1f, 0x38, 0x78, 0xe8, 0xf0, 0x91, 0xa3, 0xc7, 0x8e, 0x9f, 0x38, 0x79, 0xea, 0xf4, 0x99, 0xb3, 0xe7, 0xce, 0x5f, 0xb8, 0x78, 0xe9, 0xf2, 0x95, 0xab, 0xd7, 0xae, 0xdf, 0xb8, 0x79, 0xeb, 0xf6, 0x9d, 0xbb, 0xf7, 0xee, 0x3f, 0x78, 0xf8, 0xe8, 0xf1, 0x93, 0xa7, 0xcf, 0x9e, 0xbf, 0x78, 0xf9, 0xea, 0xf5, 0x9b, 0xb7, 0xef, 0xde, 0x7f, 0xf8, 0xf8, 0xe9, 0xf3, 0x97, 0xaf, 0xdf, 0xbe, 0xff, 0xf8, 0xf9, 0xeb, 0xf7, 0x9f, 0xbf, 0xff, 0xfe, 0x8f, 0xfa, 0x7f, 0xd4, 0xff, 0x23, 0xd9, 0xff, 0x00, 0xda, 0xd1, 0xea, 0xfd, 0x36, 0x04, 0x00, 0x00]
        let want = Data(Array("hello hello hello\n".utf8) + Array("hello hello hello\n".utf8) + Array("hello hello hello\n".utf8) + (0..<4).flatMap { _ in (0...255).map { UInt8($0) } })
        XCTAssertEqual(want, Gzip.inflate(Data(gz)))
    }
}
