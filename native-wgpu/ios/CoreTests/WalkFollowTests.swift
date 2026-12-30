import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// WalkOptionsTest, WalkDirectionsTest, RouteAlongTracksTest and RouteAlongRealTracksTest, ported.
private func pts(_ a: JSONArray) -> [Coordinate] { (0..<a.length()).map { let p = try! a.getJSONArray($0); return Coordinate(try! p.getDouble(0), try! p.getDouble(1)) } }
private func named(_ j: JSONObject, _ k: String) -> [WalkOptions.Named] {
    guard let a = j.optJSONArray(k) else { return [] }
    return (0..<a.length()).map { let o = try! a.getJSONObject($0); return (try! o.getString("name"), pts(try! o.getJSONArray("points"))) }
}
private func point(_ o: JSONObject) -> Coordinate { let p = try! o.getJSONArray("point"); return Coordinate(try! p.getDouble(0), try! p.getDouble(1)) }
private let gazetteer = PlaceSearch(String(decoding: try! Fixtures.asset("search/places.tsv"), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init))

final class WalkOptionsTests: XCTestCase {
    private func area(_ dir: String) -> WalkOptions.Area {
        let j = try! JSONObject(try! Fixtures.fixture("\(dir)/area.json"))
        let l = try! j.getJSONArray("lifts"), p = try! j.getJSONArray("peaks")
        return WalkOptions.Area(named(j, "tracks"), lifts: (0..<l.length()).map { pts(try! l.getJSONArray($0)) },
                                peaks: (0..<p.length()).map { let o = try! p.getJSONObject($0); return (try! o.getString("name"), point(o)) }, roads: named(j, "roads"))
    }
    private func locate(_ n: String, _ c: Coordinate) -> Coordinate? { gazetteer.locate(n, c, 15.0).map { Coordinate($0.longitude, $0.latitude) } }

    func testBenLomondStartsAndEnds() throws {
        let dir = "benlomond"
        let legs = DocPages.legs(DocPages.parse(try Fixtures.fixture("\(dir)/page.html")))
        XCTAssertTrue(WalkOptions.alternatives(legs))
        let c = try XCTUnwrap(WalkOptions.choose(legs, DocTracks.parseLines(try Fixtures.fixture("\(dir)/line.json")), area(dir), locate), WalkOptions.notes)
        XCTAssertEqual(["Tiki Trail", "Skyline Gondola top complex"], c.starts)
        XCTAssertEqual(["Ben Lomond Summit", "Ben Lomond Saddle"], c.ends)
        XCTAssertEqual(4, c.options.count)
        let summit = Coordinate(168.61544, -45.00714)
        for (s, e, km) in [(0, 0, 7.0), (0, 1, 5.0), (1, 1, 3.5)] {
            let o = try XCTUnwrap(c.option(s, e))
            XCTAssertNotNil(o.leg); XCTAssertEqual(km * 1000, DocTracks.length(o.line), accuracy: km * 1000 * WalkOptions.MATCH)
        }
        XCTAssertLessThan(DocTracks.meters(c.option(0, 0)!.line.last!, summit), 100)
        XCTAssertEqual(0, c.options[0].start); XCTAssertEqual(0, c.options[0].end)
        let combined = try XCTUnwrap(c.option(1, 0)); XCTAssertNil(combined.leg)
        XCTAssertLessThan(DocTracks.distanceTo(combined.line, c.option(1, 1)!.line.last!), 30)
    }
    func testChainedLegsAreNotOptions() throws {
        let legs = DocPages.legs(DocPages.parse(try Fixtures.fixture("docpages/gillespie-pass-circuit.html")))
        XCTAssertFalse(WalkOptions.alternatives(legs))
        XCTAssertNil(WalkOptions.choose(legs, [], WalkOptions.Area([("A", [Coordinate(169.0, -44.0), Coordinate(169.01, -44.0)])]), locate))
    }
    private func east(_ lon0: Double, _ m: Double) -> Coordinate { Coordinate(lon0 + m / (111_320.0 * cos((-44.0).radians)), -44.0) }
    func testExtendsAcrossNameChangesToJunction() throws {
        let a = [east(169.0, 0), east(169.0, 500), east(169.0, 1000)], b = [east(169.0, 1000), east(169.0, 1500), east(169.0, 2000)]
        let north = [east(169.0, 2000), Coordinate(east(169.0, 2000).longitude, -43.99)], south = [east(169.0, 2000), Coordinate(east(169.0, 2000).longitude, -44.01)]
        let area = WalkOptions.Area([("Upper Track", a), ("Lower Walkway", b), ("N", north), ("S", south)])
        let out = try XCTUnwrap(WalkOptions.extend(a, area, 2000.0))
        XCTAssertEqual(2000.0, DocTracks.length(out), accuracy: 5.0)
        XCTAssertNil(WalkOptions.extend(a, area, 4000.0))
        XCTAssertNil(WalkOptions.extend(a, area, 1100.0))
    }
    func testSealyTarnsStartsFromText() throws {
        let dir = "sealy"
        let sections = DocPages.parse(try Fixtures.fixture("\(dir)/page.html"))
        let starts = DocPages.starts(sections)
        XCTAssertEqual(["Aoraki/ Mount Cook National Park Visitor Centre", "White Horse Hill car park"], starts.map { $0.place })
        XCTAssertTrue(starts.allSatisfy { $0.track == "Kea Point Track" })
        let c = try XCTUnwrap(WalkOptions.fromStarts(starts, "Sealy Tarns Track", "3 - 4 hr return", DocTracks.parseLines(try Fixtures.fixture("\(dir)/line.json")), area(dir), locate), WalkOptions.notes)
        XCTAssertEqual(2, c.options.count); XCTAssertEqual(["Sealy Tarns"], c.ends)
        let tarns = Coordinate(170.07433, -43.71353)
        for o in c.options { XCTAssertLessThan(DocTracks.meters(o.line.last!, tarns), 300) }
        XCTAssertGreaterThan(DocTracks.length(c.option(0, 0)!.line), DocTracks.length(c.option(1, 0)!.line) + 1000)
        XCTAssertTrue(c.option(0, 0)!.pieces.contains { $0.0 == "Kea Point Track" })
    }
    func testStartsInText() {
        func starts(_ text: String) -> [String] { DocPages.starts([DocPages.Section(title: "Description", blocks: [.paragraph(text)])]).map { $0.place } }
        XCTAssertEqual(["Wainuiomata", "Catchpool Valley"], starts("You can start the trip to Mt McKerrow from Wainuiomata or the Catchpool Valley in the Remutaka Forest Park."))
        XCTAssertEqual(["Stirling Point", "Gunpit road"], starts("Starting at either Stirling Point or Gunpit road, this track winds through diverse native bush."))
        XCTAssertEqual(["Punchbowl", "Bealey Chasm", "Temple Basin car parks"], starts("Start at the Punchbowl, Bealey Chasm (Jacks Hut) or Temple Basin car parks to walk all or part of the track and return the same way."))
        XCTAssertEqual([], starts("The Three Passes trip can be started from either end, but the east to west route described here is recommended."))
        XCTAssertEqual([], starts("Return to your starting point via the footpath or retrace your steps along the track."))
    }
}

final class WalkDirectionsTests: XCTestCase {
    private struct Walk { let sections: [DocPages.Section], overview: DocPages.Overview, line: [[Coordinate]], area: WalkOptions.Area, places: [(String, String, Coordinate)] }
    private func walk(_ name: String) throws -> Walk {
        let dir = "directions/\(name)"
        let j = try JSONObject(try Fixtures.fixture("\(dir)/area.json")), html = try Fixtures.fixture("\(dir)/page.html")
        let pk = try j.getJSONArray("peaks"), pl = try j.getJSONArray("places"), bx = try j.getJSONArray("box")
        let peaks = (0..<pk.length()).map { i -> (String, Coordinate) in let o = try! pk.getJSONObject(i); return (try! o.getString("name"), point(o)) }
        let places = (0..<pl.length()).map { i -> (String, String, Coordinate) in let o = try! pl.getJSONObject(i); return (try! o.getString("kind"), try! o.getString("name"), point(o)) }
        let box = (0..<4).map { try! bx.getDouble($0) }
        return Walk(sections: DocPages.parse(html), overview: DocPages.overview(html), line: DocTracks.parseLines(try Fixtures.fixture("\(dir)/line.json")),
                    area: WalkOptions.Area(named(j, "tracks"), peaks: peaks, box: box, roads: named(j, "roads")), places: places)
    }
    private func route(_ w: Walk) -> WalkDirections.Result? {
        WalkDirections.route(w.sections, w.overview.title, w.overview.distance, w.overview.time, w.line, w.area, w.places, WalkRoutes.walkLine(nil, w.line, w.overview.distance))
    }
    func testLakeRereLoopFollowsTheDescription() throws {
        let w = try walk("lake-rere")
        let r = try XCTUnwrap(route(w), WalkDirections.notes)
        XCTAssertTrue(r.loop); XCTAssertEqual(["Elfin Bay", "Lake Rere", "Greenstone Track"], r.waypoints)
        XCTAssertLessThan(DocTracks.meters(r.line.first!, r.line.last!), 50)
        XCTAssertEqual(14_000.0, DocTracks.length(r.line), accuracy: 14_000 * WalkOptions.MATCH)
        XCTAssertTrue(r.pieces.contains { $0.0 == "Greenstone Track" })
        let k = cos(r.line[0].latitude.radians)
        var a = 0.0
        for i in r.line.indices { let p = r.line[i], q = r.line[(i + 1) % r.line.count]; a += p.longitude * k * q.latitude - q.longitude * k * p.latitude }
        XCTAssertLessThan(a, 0)
        XCTAssertTrue(w.area.roads.contains { DocTracks.distanceTo($0.1, r.line.first!) < 300 })
    }
    func testOutAndBackGoesToTheFarEnd() throws {
        let w = try walk("gertrude-saddle")
        let r = try XCTUnwrap(route(w), WalkDirections.notes)
        XCTAssertFalse(r.loop)
        let far = w.line.filter { $0.count >= 2 }.flatMap { [$0.first!, $0.last!] }.maxByOrNull { DocTracks.meters($0, r.line.first!) }!
        XCTAssertLessThan(DocTracks.meters(r.line.last!, far), 200)
    }
    func testMentionsInOrderWithoutViewsOrPassingTracks() {
        let s = ["Taking the loop clockwise, cross the bridge to Elfin Bay.", "Climb to Lake Rere, with views of Mount Earnslaw.", "The Greenstone Track is nearby.", "Join the Greenstone Track and continue back to the start of the Lake Rere Walk."]
        XCTAssertEqual(["Elfin Bay", "Lake Rere", "Greenstone Track"], WalkDirections.mentions(s, ["Elfin Bay", "Lake Rere", "Mount Earnslaw", "Greenstone Track"], ["Greenstone Track"], ["Lake Rere Walk"]))
    }
    func testSideTripsAndOptionsAreNotDirections() {
        let sec = [DocPages.Section(title: "Description", blocks: [.paragraph("Follow the track to the hut. Alternatively, return via the ridge."), .heading("Side trip"), .paragraph("Climb to the summit.")])]
        XCTAssertEqual(["Follow the track to the hut."], WalkDirections.sentences(sec))
    }
    func testClockwiseFromText() {
        func way(_ t: String) -> Bool? { DocPages.clockwise([DocPages.Section(title: "Description", blocks: [.paragraph(t)])]) }
        XCTAssertEqual(true, way("Taking the loop clockwise, cross the bridge."))
        XCTAssertEqual(false, way("Walk the loop anti-clockwise."))
        XCTAssertEqual(false, way("It can be walked clockwise or anticlockwise but is described here anticlockwise."))
        XCTAssertNil(way("A loop through beech forest."))
    }
}

final class RouteAlongTracksTests: XCTestCase {
    private func at(_ east: Double, _ north: Double) -> Coordinate { Coordinate(169.0 + east / (111_320.0 * cos((-44.5).radians)), -44.5 + north / 111_320.0) }
    private func near(_ a: Coordinate, _ b: Coordinate) -> Bool { DocTracks.meters(a, b) < 1.0 }
    private lazy var tracks: [WalkOptions.Named] = [("Valley Track", [at(0, 0), at(1000, 0), at(1000, 1000)]), ("Spur", [at(500, 0), at(500, -300)])]
    func testPointToPointAlongTheTrackEndingOnIt() throws {
        let line = try XCTUnwrap(TrackFollow.route(at(0, 30), at(1030, 900), tracks, 50.0))
        XCTAssertTrue(near(line.first!, at(0, 30))); XCTAssertTrue(near(line.last!, at(1000, 900)))
        XCTAssertTrue(line.contains { near($0, at(1000, 0)) })
        XCTAssertEqual(30.0 + 1000.0 + 900.0, DocTracks.length(line), accuracy: 1.0)
        XCTAssertLessThanOrEqual(line.count, 5)
    }
    func testJoinsAndLeavesTheTrackBesideTheTaps() throws {
        let line = try XCTUnwrap(TrackFollow.route(at(263, 20), at(483, -271), [tracks[0], ("Spur", [at(500, 0), at(500, -300)])], 40.0))
        XCTAssertTrue(near(line[1], at(263, 0))); XCTAssertTrue(near(line.last!, at(500, -271)))
        XCTAssertEqual(20.0 + 237.0 + 271.0, DocTracks.length(line), accuracy: 1.0)
    }
    func testAlongOnePieceOfTrack() throws {
        let line = try XCTUnwrap(TrackFollow.route(at(3, 5), at(9, -4), tracks, 10.0))
        XCTAssertEqual(3, line.count); XCTAssertTrue(near(line.last!, at(9, 0)))
    }
    func testALongLegFollowsTheTrack() throws {
        let bends = (0...16).map { at(Double($0) * 2000.0, $0 % 2 == 0 ? 0.0 : 600.0) }
        let line = try XCTUnwrap(TrackFollow.route(at(0, -40), at(32_000, -40), [("Long Valley Track", bends)], 60.0))
        XCTAssertTrue(near(line[1], at(0, 0))); XCTAssertTrue(near(line.last!, at(32_000, 0)))
        XCTAssertEqual(DocTracks.length(bends) + 40.0, DocTracks.length(line), accuracy: 2.0)
        XCTAssertLessThanOrEqual(line.count, 20)
    }
    func testWalksAlongARoadBetweenTracks() throws {
        let a: WalkOptions.Named = ("A Track", [at(0, 500), at(0, 0)]), b: WalkOptions.Named = ("B Track", [at(1000, 0), at(1000, 500)])
        let road: WalkOptions.Named = ("Valley Road", [at(-200, 0), at(1200, 0)])
        XCTAssertEqual(2000.0, DocTracks.length(try XCTUnwrap(TrackFollow.route(at(0, 500), at(1000, 500), [a, b], 20.0, roads: [road]))), accuracy: 2.0)
        XCTAssertNil(TrackFollow.route(at(0, 500), at(1000, 500), [a, b], 20.0))
    }
    func testPrefersTheTrackToAParallelRoad() throws {
        let track: WalkOptions.Named = ("Riverside Walk", [at(0, 0), at(500, 100), at(1000, 0)]), road: WalkOptions.Named = ("Main Road", [at(0, 0), at(500, -20), at(1000, 0)])
        let line = try XCTUnwrap(TrackFollow.route(at(0, 0), at(1000, 0), [track], 20.0, roads: [road]))
        XCTAssertTrue(line.contains { near($0, at(500, 100)) })
    }
    private func banks(_ bridgeAt: Double) -> [WalkOptions.Named] {
        [("North Bank Track", [at(-300, 330), at(-300, 30), at(bridgeAt, 30)]), ("South Bank Track", [at(-300, -330), at(-300, -30), at(bridgeAt, -30)]), ("Bridge", [at(bridgeAt, 30), at(bridgeAt, -30)])]
    }
    private var river: [[Coordinate]] { [[at(-500, 0), at(5000, 0)]] }
    func testFordsARiverRatherThanAFarDetour() throws {
        XCTAssertEqual(60.0, DocTracks.length(try XCTUnwrap(TrackFollow.route(at(0, 30), at(0, -30), banks(3000), 20.0, water: river))), accuracy: 2.0)
    }
    func testUsesANearbyBridgeRatherThanFording() throws {
        XCTAssertEqual(260.0, DocTracks.length(try XCTUnwrap(TrackFollow.route(at(0, 30), at(0, -30), banks(100), 20.0, water: river))), accuracy: 2.0)
    }
    func testNoFordWithoutAMappedRiverOrTooWide() throws {
        XCTAssertEqual(6060.0, DocTracks.length(try XCTUnwrap(TrackFollow.route(at(0, 30), at(0, -30), banks(3000), 20.0))), accuracy: 2.0)
        let wide: [WalkOptions.Named] = [("North", [at(0, 100), at(3000, 100)]), ("South", [at(0, -100), at(3000, -100)]), ("Bridge", [at(3000, 100), at(3000, -100)])]
        XCTAssertEqual(6200.0, DocTracks.length(try XCTUnwrap(TrackFollow.route(at(0, 100), at(0, -100), wide, 20.0, water: river))), accuracy: 2.0)
    }
    func testADraggedPointSlidesAlongTheTrackThenComesOff() {
        let graph = TrackFollow.Graph(tracks)
        let prev = at(0, 0), next = at(500, -300)
        let d = TrackFollow.drag(graph, prev, at(700, 25), next, 40.0)
        XCTAssertTrue(near(d.point, at(700, 0)))
        XCTAssertEqual(700.0, DocTracks.length([prev] + d.before), accuracy: 1.0)
        XCTAssertEqual(500.0, DocTracks.length([d.point] + d.after + [next]), accuracy: 1.0)
        let off = TrackFollow.drag(graph, prev, at(700, 60), next, 40.0)
        XCTAssertTrue(near(off.point, at(700, 60))); XCTAssertEqual([off.point], off.before); XCTAssertTrue(off.after.isEmpty)
        XCTAssertTrue(TrackFollow.drag(graph, prev, at(900, 10), nil, 40.0).after.isEmpty)
    }
    func testATapNotCloseToATrackIsNotFollowed() {
        XCTAssertNil(TrackFollow.route(at(0, 0), at(600, 60), tracks, 50.0))
        XCTAssertNil(TrackFollow.route(at(0, 500), at(1000, 0), tracks, 50.0))
        XCTAssertNil(TrackFollow.route(at(0, 0), at(1000, 0), [], 50.0))
        XCTAssertNil(TrackFollow.route(at(0, 0), at(900, 0), [("A", [at(0, 0), at(100, 0)]), ("B", [at(800, 0), at(900, 0)])], 50.0))
    }
    /// From here to there on real LINZ tiles: Roys Peak Track.
    func testUpTheZigzagsNotStraightUpTheHill() throws {
        let lists = WalkOptions.Lists()
        for name in try FileManager.default.contentsOfDirectory(atPath: Fixtures.fixtures.appendingPathComponent("tracks").path).sorted() where name.hasSuffix(".pbf") {
            let p = name.dropLast(4).split(separator: "-").map { Int($0)! }
            WalkOptions.read(TileId(p[0], p[1], p[2]), try VectorTile.decode([UInt8](try Fixtures.fixtureData("tracks/\(name)")), p[0], p[1], p[2], WalkOptions.LAYERS), lists)
        }
        let tracks = lists.tracks
        let roys = tracks.filter { $0.0 == "Roys Peak Track" }.flatMap { $0.1 }
        let bottom = roys.minByOrNull { $0.latitude }!, top = Coordinate(169.0597, -44.6825)
        let from = Coordinate(bottom.longitude + 0.0004, bottom.latitude)
        let line = try XCTUnwrap(TrackFollow.route(from, top, tracks, 200.0))
        let straight = DocTracks.meters(from, top), along = DocTracks.length(line)
        XCTAssertGreaterThan(along, 1.5 * straight, "follows the zigzags")
        XCTAssertTrue(line.dropFirst().allSatisfy { p in tracks.contains { DocTracks.distanceTo($0.1, p) < 1 } })
        XCTAssertLessThan(line.count, 400)
    }
}
