import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// DocWalksTest.kt, ported: track sections named by their larger DOC walk, on real
/// data (the map's "Siberia Track" is part of DOC's Gillespie Pass Circuit).
final class DocWalksTests: XCTestCase {
    private static let dir = "gillespie"
    private static let infos = DocWalks.parseList(try! Fixtures.fixture("\(dir)/doc-walks.json"))
    private static let index = DocWalks.Index(DocWalks.lines(DocTracks.parseWalkLines(try! Fixtures.fixture("\(dir)/doc-walk-lines-10-992-652.json"))))
    private static let tiles: [((Int, Int, Int), [VectorTile.Feature])] = {
        let names = try! FileManager.default.contentsOfDirectory(atPath: Fixtures.fixtures.appendingPathComponent(dir).path).filter { $0.hasSuffix(".pbf") }.sorted()
        return names.map { n in
            let p = n.dropLast(4).split(separator: "-").map { Int($0)! }
            return ((p[0], p[1], p[2]), try! VectorTile.decode([UInt8](try! Fixtures.fixtureData("\(dir)/\(n)")), p[0], p[1], p[2], ["streets"]))
        }
    }()
    private var circuit: DocWalks.Info { let c = DocWalksTests.infos.values.filter { $0.name == "Gillespie Pass Circuit" }; XCTAssertEqual(1, c.count); return c[0] }

    func testLargeWalksAreCircuitsTraversesAndMultiDayWalksNotCollections() {
        XCTAssertTrue(circuit.large)
        XCTAssertTrue(DocWalksTests.infos.values.filter { $0.name.hasPrefix("Wilkin Valley - East") }.first!.large)
        XCTAssertFalse(DocWalksTests.infos.values.filter { $0.name == "Wilkin Valley tracks" }.first!.large)
        XCTAssertFalse(DocWalks.Info("x", "Mount Iron Track", "Easy", "1 hr 30 min", "").large)
        XCTAssertTrue(DocWalks.Info("x", "St James Walkway", "", "5 days", "").large)
    }
    func testSiberiaTrackBelongsToTheGillespiePassCircuit() {
        var siberia = 0, marked = 0, wrong = 0
        for (_, features) in DocWalksTests.tiles {
            for f in DocWalks.mark(features, DocWalksTests.index, DocWalksTests.infos) {
                if f.properties["name"] as? String == "Siberia Track" { siberia += 1; if f.properties[DocWalks.WALK_ID] as? String == circuit.guid { marked += 1 } }
                if f.properties[DocWalks.WALK] as? String == "Wilkin Valley tracks" { wrong += 1 }
            }
        }
        XCTAssertTrue(siberia > 0 && Double(marked) >= Double(siberia) * 0.75, "\(marked) of \(siberia) Siberia Track pieces")
        XCTAssertEqual(0, wrong)
    }
    func testSectionsShowTheCircuitsNameUntilZoom15() throws {
        let style = try TopographyStyle(String(decoding: try Fixtures.asset("topography-style.json"), as: UTF8.self))
        let state = MapSettings.State()
        let (id, features) = DocWalksTests.tiles.first { $0.1.contains { $0.properties["name"] as? String == "Siberia Track" } }!
        let marked = DocWalks.mark(features, DocWalksTests.index, DocWalksTests.infos)
        func names(_ zoom: Double, _ tileZoom: Double = 14.0) -> [TopographyStyle.Label] { style.build(marked, state, zoom, tileZoom: tileZoom).labels.filter { $0.key.hasPrefix(TopographyStyle.TRACK_LABELS + ":") } }
        let far = names(14.0)
        XCTAssertTrue(far.contains { $0.text == "Gillespie Pass Circuit" && $0.ref == circuit.guid && $0.priority == TopographyStyle.WALK_PRIORITY })
        XCTAssertFalse(far.contains { $0.text == "Siberia Track" })
        XCTAssertTrue(names(12.5, 12.0).contains { $0.text == "Gillespie Pass Circuit" }, "circuit named from tile zoom 12 like a Great Walk")
        XCTAssertTrue(names(15.5).contains { $0.text == "Siberia Track" && $0.ref == circuit.guid && $0.section })
        XCTAssertEqual(14, id.0)
    }
    func testNamesAreTheSameWalkWithoutGenericWords() {
        XCTAssertTrue(DocWalks.sameName("Gillespie Pass Circuit Track", "Gillespie Pass Circuit"))
        XCTAssertTrue(DocWalks.sameName("Wilkin Valley Track", "Wilkin Valley tracks"))
        XCTAssertTrue(DocWalks.sameName("Mt Iron Track", "Mount Iron Track"))
        XCTAssertFalse(DocWalks.sameName("Siberia Track", "Gillespie Pass Circuit"))
        XCTAssertFalse(DocWalks.sameName("Rees Track", "Rees-Dart Track"))
        XCTAssertFalse(DocWalks.sameName("Track", "Walk"))
    }
    func testOwnNameThenMostSpecificLargeWalkThenMostSpecificWalk() {
        func p(_ lon: Double) -> VectorTile.Point { VectorTile.Point((lon + 180) / 360, CameraMath.mercatorY(-44.3)) }
        let track = (0...20).map { p(169.0 + Double($0) * 0.001) }
        func line(_ guid: String, _ km: Double, _ whole: Bool = false) -> DocWalks.Line { DocWalks.Line(guid, km * 1000, [(0...40).map { p(168.99 + Double($0) * 0.001) }], whole) }
        let infos = ["circuit": DocWalks.Info("circuit", "Big Pass Circuit", "", "3 days", ""), "trail": DocWalks.Info("trail", "Long Te Araroa Route", "", "8 days", ""),
                     "valley": DocWalks.Info("valley", "Side Valley tracks", "", "4 days", ""), "own": DocWalks.Info("own", "Siberia Track", "", "2 hr", "")]
        let a = DocWalks.walkFor(track, "Siberia Track", DocWalks.Index([line("circuit", 50.0), line("trail", 120.0)]), infos)!
        XCTAssertEqual("circuit", a.0.guid); XCTAssertTrue(a.1)
        let b = DocWalks.walkFor(track, "Siberia Track", DocWalks.Index([line("circuit", 50.0), line("own", 5.0)]), infos)!
        XCTAssertEqual("own", b.0.guid); XCTAssertFalse(b.1)
        let c = DocWalks.walkFor(track, "Upper Valley Track", DocWalks.Index([line("circuit", 50.0, true), line("valley", 30.0)]), infos)!
        XCTAssertEqual("valley", c.0.guid); XCTAssertFalse(c.1)
    }
    func testNothingChangesWithoutWalkData() {
        let features = DocWalksTests.tiles[0].1
        XCTAssertEqual(features.count, DocWalks.mark(features, nil, DocWalksTests.infos).count)
        XCTAssertTrue(zip(features, DocWalks.mark(features, DocWalksTests.index, [:])).allSatisfy { $0.properties.count == $1.properties.count })
    }
}
