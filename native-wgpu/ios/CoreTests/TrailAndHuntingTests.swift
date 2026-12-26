import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// TeAraroaTest, HuntingAreasTest and HuntingHatchTest, ported.
final class TeAraroaTests: XCTestCase {
    private static let d = try! TeAraroa.parse(String(decoding: try! Fixtures.asset("te-araroa/te-araroa.json"), as: UTF8.self))
    private var d: TeAraroa { TeAraroaTests.d }
    func testDecodesTheTrail() {
        XCTAssertTrue(d.total > 3000 && d.total < 3200)
        XCTAssertGreaterThan(d.pieces.count, 400)
        XCTAssertEqual(93, d.sections.count); XCTAssertGreaterThanOrEqual(d.mains.count, 75); XCTAssertGreaterThanOrEqual(d.options.count, 10)
        XCTAssertEqual("cape-reinga-to-ahipara", d.mains.minByOrNull { $0.from }!.slug)
        let cape = d.pieces.first!.line.first!; XCTAssertTrue(cape.latitude > -34.6 && cape.longitude < 173.0)
        XCTAssertGreaterThanOrEqual(d.stops.count, 40); XCTAssertGreaterThanOrEqual(d.shops.count, 500); XCTAssertGreaterThanOrEqual(d.places.count, 200)
    }
    func testSectionLinesAreContinuousAndSouthbound() {
        let line = d.line(d.bySlug["cape-reinga-to-ahipara"]!)
        XCTAssertGreaterThan(line.count, 100); XCTAssertGreaterThan(line.first!.latitude, line.last!.latitude)
        XCTAssertFalse(d.lines(d.options.first!).isEmpty)
    }
    func testDirectionTurnsKilometresAndOrder() {
        XCTAssertEqual(100.0, d.kmIn(100.0, false), accuracy: 1e-9); XCTAssertEqual(d.total - 100.0, d.kmIn(100.0, true), accuracy: 1e-9)
        let second = d.mains.sortedBy { $0.from }[1]
        let s = d.neighbours(second, false), n = d.neighbours(second, true)
        XCTAssertTrue(s.0 === n.1); XCTAssertTrue(s.1 === n.0)
        XCTAssertNil(d.neighbours(d.mains.minByOrNull { $0.from }!, false).0)
    }
    func testFoodCarriesCoverTheTrailInWalkingOrder() {
        let sobo = d.carries(false), nobo = d.carries(true)
        XCTAssertEqual(sobo.count, nobo.count); XCTAssertGreaterThanOrEqual(sobo.count, 30)
        XCTAssertTrue(sobo.first!.from === nobo.last!.to)
        XCTAssertGreaterThan(sobo.map { $0.km }.max()!, 100)
        let hamilton = d.bySlug.values.first { $0.name == "Hamilton City" }!
        XCTAssertEqual("Hamilton", d.nextFood(hamilton, false).0?.name)
    }
    func testFindsSectionsAlongALineAndNamePlaces() {
        let s = d.bySlug.values.first { $0.name == "Kerikeri to Waitangi" }!, line = d.line(s)
        XCTAssertEqual([s.slug], d.sectionsAlong(Array(line[(line.count / 4)..<(line.count * 3 / 4)])).map { $0.slug })
        let names = d.namePoints(); XCTAssertEqual(["north", "south"], names.map { $0.0 })
        XCTAssertTrue(names[0].1.latitude < -38.0 && names[0].1.latitude > -40.0)
    }
    func testReadsNotesAndAlerts() throws {
        let notes = try TeAraroa.Notes.parseAll(String(decoding: Gzip.inflate(try Fixtures.asset("te-araroa/notes.json.gz"))!, as: UTF8.self))
        XCTAssertGreaterThanOrEqual(notes.count, 80); XCTAssertFalse(notes["cape-reinga-to-ahipara"]!.intro.isBlank)
        let trust = TeAraroa.Alert.parseTrust("{\"data\":{\"alerts\":[{\"title\":\"Info\",\"status\":\"Information\",\"fromKm\":\"5\",\"toKm\":null,\"description\":\"<p>Note</p>\"},{\"title\":\"Shut\",\"status\":\"Closure\",\"description\":\"<p>Bridge <b>out</b>&nbsp;now<img src=x></p>\"}]}}")
        XCTAssertEqual(["Shut", "Info"], trust.map { $0.title }); XCTAssertEqual("Bridge out now", trust[0].text); XCTAssertEqual(5.0, trust[1].from!, accuracy: 1e-9)
        let doc = TeAraroa.Alert.parseDoc("[{\"summary\":\"Track closed\",\"description\":\"<p>Slip.</p><ul><li>Detour</li></ul>\",\"displayDate\":\"1 Nov\",\"subText\":\"\"}]")
        XCTAssertEqual("Track closed", doc[0].title); XCTAssertEqual("Slip.\n\n• Detour", doc[0].text)
        XCTAssertTrue(TeAraroa.Alert.parseDoc("<html>").isEmpty)
        XCTAssertNotNil(TeAraroa.Alert.trustAlertsOnly("{\"data\":{\"alerts\":[{\"title\":\"x\"}],\"other\":1}}").flatMap { TeAraroa.Alert.parseTrust($0).first })
    }
    func testDaysAndOptionKinds() {
        XCTAssertEqual(2.0, TeAraroa.daysOf("2-3 days")!.0); XCTAssertEqual(3.0, TeAraroa.daysOf("2-3 days")!.1)
        XCTAssertEqual("≈ 2–3 days", TeAraroa.daysText((2.0, 3.0))); XCTAssertEqual("under a day", TeAraroa.daysText((0.2, 0.5)))
        XCTAssertEqual("≈ 1.5 days", TeAraroa.daysText((1.4, 1.6))); XCTAssertEqual("≈ 1 day", TeAraroa.daysText((0.9, 1.1)))
        XCTAssertEqual("Flood bypass", TeAraroa.optionKind(d.options.first { $0.name.lowercased().contains("hazard zone") }!).0)
        XCTAssertEqual("3,012", TeAraroa.km(3012.04)); XCTAssertEqual("1,234.6", TeAraroa.km(1234.56)); XCTAssertEqual("12.5", TeAraroa.km(12.5))
    }
    func testNameCurvesAreSmoothAndLongEnough() {
        let curves = d.nameCurves(24)
        XCTAssertEqual(["north", "south"], curves.map { $0.0 })
        for (_, bands) in curves {
            XCTAssertEqual(3, bands.count)
            for (band, line) in bands.enumerated() {
                XCTAssertEqual(24, line.count)
                XCTAssertGreaterThanOrEqual(DocTracks.length(line) / 1000, [480.0, 135.0, 36.0][band] * 0.95)
                for i in 1..<(line.count - 1) {
                    let a = atan2(line[i].latitude - line[i - 1].latitude, line[i].longitude - line[i - 1].longitude), b = atan2(line[i + 1].latitude - line[i].latitude, line[i + 1].longitude - line[i].longitude)
                    var t = abs(a - b); if t > .pi { t = 2 * .pi - t }
                    XCTAssertLessThan(t, 0.5)
                }
            }
        }
        let mid = curves[0].1[2][12]; XCTAssertTrue(mid.latitude < -38.5 && mid.latitude > -39.6)
    }
}

final class HuntingAreasTests: XCTestCase {
    private func tile(_ name: String) throws -> [UInt8] { [UInt8](try Fixtures.fixtureData("hunting/\(name)")) }
    func testDecodesDocTileAttributesAndOutlines() throws {
        let areas = try HuntingAreas.decode(try tile("doc-hunting-13-7939-5225.pbf"))
        XCTAssertEqual(4, areas.count)
        let albert = areas.first { $0.name == "Upper Albert Burn" }!
        XCTAssertEqual("Hawea Conservation Park/Lake Wanaka/Lower Matukituki Valley", albert.permitArea)
        XCTAssertEqual("Roar", albert.type); XCTAssertTrue(albert.webPage.hasPrefix("https://www.doc.govt.nz/"))
        XCTAssertEqual(1, albert.rings.count); XCTAssertEqual(133, albert.rings[0].count)
        let p = albert.rings[0][0], half = 20037508.342789244
        XCTAssertEqual(18799925.5, (p.x * 2 - 1) * half, accuracy: 6.0); XCTAssertEqual(-5513624.4, (1 - p.y * 2) * half, accuracy: 6.0)
        for a in areas { for r in a.rings { for q in r { XCTAssertTrue((168.0...170.0).contains(q.x * 360 - 180)); XCTAssertTrue((-45.0...(-43.5)).contains(CameraMath.latitude(q.y))) } } }
        XCTAssertGreaterThan(albert.id, 0); XCTAssertGreaterThan(albert.hectares, 0)
    }
    func testPointInAreaAndAnchorsInside() throws {
        let areas = try HuntingAreas.decode(try tile("doc-hunting-11-1984-1306.pbf"))
        XCTAssertFalse(areas.isEmpty)
        for a in areas { guard let p = a.anchor else { continue }; XCTAssertTrue(a.contains(p.x, p.y), "\(a.name) anchor inside") }
        XCTAssertFalse(areas.contains { $0.contains(0, 0) })
    }
    func testRequestsPermittedAreasOnlyInTileMode() {
        let url = HuntingAreas.url(13, 7939, 5225)
        XCTAssertTrue(HuntingAreas.isUrl(url)); XCTAssertTrue(url.contains("HuntStatus%3D%27Permitted%27"))
        XCTAssertTrue(url.contains("resultType=tile")); XCTAssertTrue(url.hasSuffix("&f=pbf"))
        XCTAssertEqual(8, HuntingAreas.dataZoom(9)); XCTAssertEqual(11, HuntingAreas.dataZoom(12)); XCTAssertEqual(13, HuntingAreas.dataZoom(15))
    }
    func testRejectsGarbage() { XCTAssertThrowsError(try HuntingAreas.decode([0x12, 0x7f, 1])) }
    private func ring(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [VectorTile.Point] { [VectorTile.Point(x0, y0), VectorTile.Point(x1, y0), VectorTile.Point(x1, y1), VectorTile.Point(x0, y1), VectorTile.Point(x0, y0)] }
    private func len(_ p: [VectorTile.Point]) -> Double { hypot(p[1].x - p[0].x, p[1].y - p[0].y) }
    func testHatchingFillsTheAreaAndLeavesItsHoleClear() {
        let area = HuntingAreas.Area(1, "Block", "", "", "", 0.0, [ring(0.1, 0.1, 0.3, 0.3), ring(0.15, 0.15, 0.25, 0.25)])
        let s = 0.004, lines = HuntingAreas.hatch(area, [0, 0, 1, 1], s)
        XCTAssertFalse(lines.isEmpty)
        for l in lines { XCTAssertEqual(2, l.count); for f in [0.02, 0.5, 0.98] { XCTAssertTrue(area.contains(l[0].x + (l[1].x - l[0].x) * f, l[0].y + (l[1].y - l[0].y) * f)) } }
        XCTAssertEqual(0.03, lines.sumOf(len) * s / sqrt(2.0), accuracy: 0.0015)
        let left = HuntingAreas.hatch(area, [0, 0, 0.2, 1], s), right = HuntingAreas.hatch(area, [0.2, 0, 1, 1], s)
        for l in left { for p in l { XCTAssertLessThanOrEqual(p.x, 0.2 + 1e-12) } }
        for l in right { for p in l { XCTAssertGreaterThanOrEqual(p.x, 0.2 - 1e-12) } }
        XCTAssertEqual(lines.sumOf(len), left.sumOf(len) + right.sumOf(len), accuracy: 1e-9)
        XCTAssertTrue(HuntingAreas.hatch(area, [0.5, 0.5, 0.6, 0.6], 0.004).isEmpty)
    }
}
