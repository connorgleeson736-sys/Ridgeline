import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// WalkRecordsTest.kt, WalkLinesTest.kt and PlaceSearchTest.kt, ported.
final class WalkRecordsTests: XCTestCase {
    func testLinesRoundTripToATenthOfAMetre() {
        let line = [Coordinate(168.656166, -45.028835), Coordinate(168.648119, -45.026844), Coordinate(168.615440, -45.007140), Coordinate(-0.000001, 0.000001)]
        let back = WalkRecords.decode(WalkRecords.encode(line))
        XCTAssertEqual(line.count, back.count)
        for (a, b) in zip(line, back) { XCTAssertLessThan(DocTracks.meters(a, b), 0.2) }
    }
    func testParsesVerifiedAndFlaggedWalks() throws {
        let line = WalkRecords.encode([Coordinate(168.0, -45.0), Coordinate(168.01, -45.0)])
        let json = """
        {"v":1,"walks":{"g1":{"status":"verified","kind":"loop","flags":[],"ways":[{"label":"Loop","from":"Car park","to":"Car park","shape":"loop","main":true,"time":"1 hr 30 min","distance":"4.5 km loop","line":"\(line.replacingOccurrences(of: "\\", with: "\\\\"))","stops":[{"name":"Car park","at":0},{"name":"Summit","at":400},{"name":"Car park","at":790}]}],"huts":[{"name":"Greenstone Hut","lon":168.26,"lat":-44.98,"link":"https://www.doc.govt.nz/link/x.aspx"}]},
            "g2":{"status":"flagged","kind":"one_way","flags":["main way: start: X is not placed"],"ways":[],"huts":[]}}}
        """
        let r = try WalkRecords.parse(json)
        let a = try XCTUnwrap(r["g1"]); XCTAssertTrue(a.verified); XCTAssertEqual(1, a.ways.count); XCTAssertEqual("loop", a.ways[0].shape); XCTAssertEqual(2, a.ways[0].line.count)
        XCTAssertEqual(["Car park", "Summit", "Car park"], a.ways[0].stops.map { $0.0 }); XCTAssertEqual("Greenstone Hut", a.huts[0].name)
        let b = try XCTUnwrap(r["g2"]); XCTAssertFalse(b.verified); XCTAssertTrue(b.ways.isEmpty); XCTAssertEqual(1, b.flags.count)
    }
    /// The asset the app ships: it must be at the name the app opens and parse.
    func testShippedRecordsLoad() throws {
        let r = try WalkRecords.parse(try XCTUnwrap(Fixtures.assets.text(WalkRecords.ASSET)))
        XCTAssertGreaterThan(r.count, 100); XCTAssertGreaterThan(r.values.filter { $0.verified }.count, 50)
        for w in r.values where w.verified { XCTAssertEqual(1, w.ways.filter { $0.main }.count); XCTAssertTrue(w.ways.allSatisfy { $0.line.count >= 2 }) }
        XCTAssertEqual(Set(["Mid Caples Hut", "Mckellar Hut", "Greenstone Hut"]), Set(r["cb036644-8249-42e1-9485-4614f7cdcc1d"]!.huts.map { $0.name }))
        XCTAssertEqual(Set(["Shelter Rock Hut", "Dart Hut", "Daleys Flat Hut"]), Set(r["e57f2343-e606-41ff-9ccc-9c8cc0df1824"]!.huts.map { $0.name }))
        XCTAssertEqual(3, r["e57f2343-e606-41ff-9ccc-9c8cc0df1824"]!.huts.count)
        let gillespie = try XCTUnwrap(r["515e0210-ba1a-4750-8297-a892aba9a23e"])
        XCTAssertTrue(gillespie.verified)
        let loop = gillespie.ways.filter { $0.main }
        XCTAssertEqual(1, loop.count)
        XCTAssertEqual("loop", loop[0].shape); XCTAssertEqual(55.7, DocTracks.length(loop[0].line) / 1000, accuracy: 1.0)
        XCTAssertEqual(2, loop[0].stops.filter { $0.0.hasSuffix("(ford)") }.count); XCTAssertTrue(loop[0].stops.contains { $0.0 == "Wilkin Road (road)" })
        XCTAssertEqual(Set(["Young Hut", "Siberia Hut", "Kerin Forks Hut"]), Set(gillespie.huts.map { $0.name }))
        XCTAssertEqual(Set(["Fly out of Siberia Valley", "Jet boat from Kerin Forks"]), Set(gillespie.ways.filter { !$0.main }.map { $0.to }))
        let ben = try XCTUnwrap(r["7a9c364e-36aa-4b4b-af32-dcdfeda9ebd1"])
        XCTAssertTrue(ben.ways.contains { $0.from == "Skyline Gondola top complex" && $0.to == "Ben Lomond summit" })
        let main = ben.ways.filter { $0.main }
        XCTAssertEqual(1, main.count); XCTAssertEqual("Skyline Gondola base", main[0].from); XCTAssertEqual("Ben Lomond summit", main[0].to)
    }
}

final class WalkLinesTests: XCTestCase {
    private static let lines: [String: [String]] = {
        let data = Gzip.inflate(try! Fixtures.asset(WalkLines.ASSET))!
        return try! WalkLines.parse(String(decoding: data, as: UTF8.self))
    }()
    func testRouteburnTrackIsBundled() {
        let pieces = WalkLinesTests.lines["69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25"]!.map { WalkRecords.decode($0) }
        XCTAssertEqual(3, pieces.count)
        let all = pieces.flatMap { $0 }
        XCTAssertGreaterThan(all.count, 200)
        XCTAssertTrue(all.allSatisfy { (168.0...168.4).contains($0.longitude) && (-44.9...(-44.6)).contains($0.latitude) })
        XCTAssertGreaterThan(pieces.sumOf { DocTracks.length($0) }, 25_000)
    }
    func testAKeplerTileGetsTheGreatWalkBack() {
        let kepler = "f7da33e0-50a6-43e2-b253-65e2a5cd3413", brodBay = "5f3e0065-5e22-4752-b887-9529dd762f36"
        let added = WalkLines.crossing(WalkLinesTests.lines, [167.55, -45.50, 167.72, -45.38], [brodBay])
        XCTAssertTrue(added.contains { $0.guid == kepler && $0.meters > 40_000 })
        XCTAssertFalse(added.contains { $0.guid == brodBay })
        XCTAssertTrue(added.allSatisfy { w in w.paths.flatMap { $0 }.contains { (167.4...167.9).contains($0.longitude) && (-45.6...(-45.3)).contains($0.latitude) } })
    }
    func testAlmostEveryWalkHasALine() {
        XCTAssertGreaterThan(WalkLinesTests.lines.count, 1300)
        let guid = JRegex("^[0-9a-f-]{36}$")
        for (g, pieces) in WalkLinesTests.lines {
            XCTAssertTrue(guid.matches(g), g)
            for p in pieces {
                let line = WalkRecords.decode(p)
                XCTAssertTrue(line.count >= 2 && line.allSatisfy { ((165.0...179.0).contains($0.longitude) && (-48.0...(-34.0)).contains($0.latitude)) || ((-177.5...(-175.5)).contains($0.longitude) && (-44.8...(-43.4)).contains($0.latitude)) }, g)
            }
        }
    }
    func testTheAppReadsTheBundledAsset() {
        // The iOS bundle keeps the gzipped asset as it is: WalkLines inflates it.
        XCTAssertEqual(3, WalkLines.get(Fixtures.assets, "69BC21C3-4B8B-4FB2-AC98-2AC21D38CC25").count)
    }
}

final class PlaceSearchTests: XCTestCase {
    private static let search = PlaceSearch(String(decoding: try! Fixtures.asset("search/places.tsv"), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    private let queenstown = Coordinate(168.66, -45.03)
    private func top(_ q: String, _ near: Coordinate? = Coordinate(168.66, -45.03)) -> [String] { PlaceSearchTests.search.search(q, near, 5).map { "\($0.place.kind)/\($0.place.name)" } }
    func testFindsTracksHutsPeaksAndPasses() {
        XCTAssertGreaterThan(PlaceSearchTests.search.size, 40000)
        XCTAssertEqual("walk/Gillespie Pass Circuit", top("gillespie pass c").first)
        XCTAssertTrue(top("gillespie pass").contains("pass/Gillespie Pass"))
        XCTAssertEqual("walk/Greenstone and Caples tracks", top("greenstone caples").first)
        XCTAssertEqual("hut/Mueller Hut", top("mueller hut").first)
        XCTAssertTrue(top("mt castor").contains("peak/Mount Castor"))
    }
    func testIgnoresMacronsCaseAndOrderAndToleratesATypo() {
        XCTAssertTrue(top("aoraki").contains { $0.hasSuffix("/Aoraki/Mount Cook") })
        XCTAssertTrue(top("mount cook").contains { $0.hasSuffix("/Aoraki/Mount Cook") })
        XCTAssertEqual(PlaceSearch.normalize("Tītītea"), "tititea")
        XCTAssertEqual(PlaceSearch.normalize("Mt. Aspiring / Tititea St"), "mount aspiring tititea saint")
        XCTAssertEqual("walk/Gillespie Pass Circuit", top("circuit gillespie").first)
        XCTAssertTrue(top("gilespie pass").contains { $0.split(separator: "/", maxSplits: 1).last!.hasPrefix("Gillespie Pass") })
    }
    func testLocatesNamedPlaces() {
        XCTAssertNotNil(PlaceSearchTests.search.locate("Kerin Forks Hut", Coordinate(169.3, -44.3), 30))
        XCTAssertNil(PlaceSearchTests.search.locate("Kerin Forks Hut", Coordinate(175.0, -39.0), 30))
    }
}
