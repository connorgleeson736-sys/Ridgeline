import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// DocRouteTest, DocTracksTest and WalkRoutesTest, ported (DOC's real lines and pages).
final class DocRouteTests: XCTestCase {
    private func at(_ east: Double, _ north: Double) -> Coordinate { Coordinate(169.0 + east / (111_320.0 * cos((-44.5).radians)), -44.5 + north / 111_320.0) }
    private func near(_ a: Coordinate, _ b: Coordinate, _ m: Double = 5.0) -> Bool { DocTracks.meters(a, b) < m }
    private static let kepler = DocTracks.parseLines(try! Fixtures.fixture("doc-lines/kepler-f7da33e0.json"))
    private let controlGates = Coordinate(167.684982, -45.439866)
    private let luxmore = Coordinate(167.61916, -45.38523), irisBurn = Coordinate(167.50950, -45.39904), moturau = Coordinate(167.61071, -45.48168)
    private let irisBurnFalls = Coordinate(167.496537, -45.395537), luxmoreSpur = Coordinate(167.590072, -45.386348)

    func testTheKeplerTrackIsOneLoopFromTheCarPark() {
        let kepler = DocRouteTests.kepler
        let line = DocRoute.route(kepler, WalkRoutes.stated("60 km loop"))
        let total = DocTracks.length(line)
        XCTAssertEqual(total, DocTracks.length(DocRoute.route(kepler)), accuracy: 1.0)
        XCTAssertTrue((57_000.0...61_000.0).contains(total), "about DOC's 60 km: \(total)")
        XCTAssertTrue(near(line.first!, controlGates, 50.0)); XCTAssertTrue(near(line.last!, controlGates, 500.0))
        let a = [luxmore, irisBurn, moturau].map { DocTracks.along(line, $0) }
        for h in [luxmore, irisBurn, moturau] { XCTAssertLessThan(DocTracks.distanceTo(line, h), 100) }
        XCTAssertTrue(a[0] < a[1] && a[1] < a[2], "in order: \(a)")
        XCTAssertGreaterThan(DocTracks.distanceTo(line, irisBurnFalls), 500); XCTAssertGreaterThan(DocTracks.distanceTo(line, luxmoreSpur), 50)
        let jump = zip(line, line.dropFirst()).map { DocTracks.meters($0, $1) }.max()!
        XCTAssertLessThan(jump, 600)
    }
    func testAHutOnASideTripIsStillListed() {
        let line = DocRoute.route(DocRouteTests.kepler)
        let falls = DocTracks.Hut("Iris Burn Falls Biv", "", "", "", irisBurnFalls)
        XCTAssertTrue(DocTracks.stops([falls], line).isEmpty)
        let stops = DocTracks.stops([falls], line, DocTracks.HUT_METERS, DocRouteTests.kepler)
        XCTAssertEqual(1, stops.count)
        XCTAssertEqual(DocTracks.along(line, irisBurn), stops[0].along, accuracy: 1500)
    }
    func testAWalkFromEndToEndInPiecesOutOfOrder() {
        let west = [at(0, 0), at(1000, 0)], middle = [at(1000, 0), at(2000, 0)], east = [at(3000, 0), at(2000, 0)], side = [at(1500, 0), at(1500, 400)]
        let line = DocRoute.route([west, middle, east, side])
        XCTAssertTrue(near(line.first!, at(0, 0))); XCTAssertTrue(near(line.last!, at(3000, 0)))
        XCTAssertEqual(3000.0, DocTracks.length(line), accuracy: 1.0)
    }
    func testALoopLeftOpenAtItsCarParkIsClosed() {
        let loop = [at(100, 0), at(1000, 0), at(1000, 1000), at(0, 1000), at(0, 0), at(-100, 0)]
        let line = DocRoute.route([Array(loop[0..<3]), Array(loop[2...])])
        XCTAssertTrue(near(line.first!, at(100, 0)))
        XCTAssertEqual(4200.0, DocTracks.length(line), accuracy: 5.0)
    }
    func testALoopWithAnAccessTrackIsInRoundAndOut() {
        let access = [at(0, -2000), at(0, 0)]
        let loop = [at(0, 0), at(1000, 0), at(1000, 1000), at(0, 1000), at(0, 0)]
        let pieces = [access, Array(loop[0..<3]), Array(loop[2...])]
        let line = DocRoute.route(pieces, 8000.0)
        XCTAssertTrue(near(line.first!, at(0, -2000))); XCTAssertTrue(near(line.last!, at(0, -2000)))
        XCTAssertEqual(8000.0, DocTracks.length(line), accuracy: 5.0)
        XCTAssertEqual(4000.0, DocTracks.length(DocRoute.route(pieces, 4000.0)), accuracy: 5.0)
    }
}

final class DocTracksTests: XCTestCase {
    func testWalkPageLinksKeyTheirLine() {
        XCTAssertEqual("c073dc44-e9aa-4c36-9b8a-75cb8365f047", DocTracks.guidOf("https://www.doc.govt.nz/link/c073dc44e9aa4c369b8a75cb8365f047.aspx"))
        XCTAssertNil(DocTracks.guidOf("https://www.doc.govt.nz/parks-and-recreation/"))
    }
    func testQueriesEscapeNamesAndStayOnDocsOrg() {
        let url = DocTracks.walkUrl("Mt O'Leary Track", 169.1, -44.7)
        XCTAssertTrue(DocTracks.isUrl(url)); XCTAssertTrue(url.contains("O%27%27LEARY")); XCTAssertTrue(url.hasSuffix("f=json"))
    }
    func testMatchesDocSpellingsOfMountNames() {
        XCTAssertEqual(["Mt Iron Track", "Mount Iron Track", "Mt Iron Tracks", "Mount Iron Tracks"], DocTracks.names("Mt Iron Track"))
        XCTAssertEqual(["Mount Iron Track", "Mt Iron Track", "Mount Iron Tracks", "Mt Iron Tracks"], DocTracks.names("Mount  Iron Track"))
        XCTAssertEqual(["Roys Peak Track", "Roys Peak Tracks"], DocTracks.names("Roys Peak Track"))
        XCTAssertEqual(["Rabbit Pass Route"], DocTracks.names("Rabbit Pass Route"))
        XCTAssertTrue(DocTracks.walkUrl("Mt Iron Track", 169.1, -44.7).removingPercentEncoding!.contains("UPPER(name) IN ('MT IRON TRACK','MOUNT IRON TRACK','MT IRON TRACKS','MOUNT IRON TRACKS')"))
        // The same request text as Android sends (URLEncoder, %.6f).
        XCTAssertEqual(DocTracks.walkUrl("Mt Iron Track", 169.1, -44.7), "https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_Walking_Experiences/FeatureServer/0/query?where=UPPER%28name%29%20IN%20%28%27MT%20IRON%20TRACK%27%2C%27MOUNT%20IRON%20TRACK%27%2C%27MT%20IRON%20TRACKS%27%2C%27MOUNT%20IRON%20TRACKS%27%29&outFields=name%2Cintroduction%2Cdifficulty%2CcompletionTime%2CintroductionThumbnail%2CwalkingAndTrampingWebPage&returnGeometry=true&outSR=4326&geometry=168.750000,-45.050000,169.450000,-44.350000&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects&f=json")
    }
    func testParsesWalks() {
        let json = """
        {"features":[{"attributes":{"name":"Roys Peak Track","introduction":"Views over the lake.","difficulty":"Easy","completionTime":"5-6 hr return","introductionThumbnail":"https://www.doc.govt.nz/thumbs/large/link/07e89eec10bb41ccb52bd0efe8e86659.aspx","walkingAndTrampingWebPage":"https://www.doc.govt.nz/link/c073dc44e9aa4c369b8a75cb8365f047.aspx"},"geometry":{"x":169.0594,"y":-44.6829}},
            {"attributes":{"name":"Roys Peak Track","introduction":null,"difficulty":"Easy","completionTime":"1 hr","introductionThumbnail":null,"walkingAndTrampingWebPage":"https://www.doc.govt.nz/link/00000000000000000000000000000000.aspx"},"geometry":{"x":172.0,"y":-41.0}}]}
        """
        let walks = DocTracks.parseWalks(json); XCTAssertEqual(2, walks.count); XCTAssertEqual("", walks[1].introduction)
        let w = DocTracks.nearestWalk(walks, Coordinate(169.07, -44.67))!
        XCTAssertEqual("5-6 hr return", w.time); XCTAssertEqual("c073dc44-e9aa-4c36-9b8a-75cb8365f047", w.guid)
        XCTAssertTrue(DocTracks.parseWalks("{\"error\":{\"code\":400}}").isEmpty); XCTAssertTrue(DocTracks.parseWalks("not json").isEmpty)
    }
    func testParsesTrackCharacteristics() {
        let json = """
        {"features":[{"attributes":{"TechObjectName":"Roys Peak Track","CharName2":"USER_STATUS","CharValue2":"OPEN","CharName3":"WEB_CATEGORY_TRACK","CharValue3":"Walking track","CharName6":"WEB_DOGS_ALLOWED","CharValue6":"No Dogs","CharName7":"WEB_TRACK_TYPE","CharValue7":"One way","CharName8":"WEB_MTB_DURATION","CharValue8":null,"Shape__Length":6928.4},
            "geometry":{"paths":[[[169.07,-44.67],[169.06,-44.68],[169.05,-44.69]]]}}]}
        """
        let t = DocTracks.parseTracks(json)
        XCTAssertEqual(1, t.count)
        XCTAssertEqual("Walking track", t[0].category); XCTAssertEqual("No Dogs", t[0].dogs); XCTAssertEqual("One way", t[0].type); XCTAssertFalse(t[0].closed)
        XCTAssertEqual(3, t[0].paths[0].count); XCTAssertEqual("No dogs", DocTracks.tidy(t[0].dogs)); XCTAssertEqual(6928.4, t[0].meters)
    }
    func testParsesOpenHutsAndJoinsPages() {
        let json = """
        {"features":[
            {"attributes":{"TechObjectName":"Routeburn Flats Hut","SubObjectType":"Great Walk Hut","CharName2":"USER_STATUS","CharValue2":"OPEN","CharName3":"WEB_FACILITIES_HUT","CharValue3":"Cooking","CharName4":"WEB_HUT_BUNKS","CharValue4":"20 each"},"geometry":{"x":168.2,"y":-44.75}},
            {"attributes":{"TechObjectName":"Old Hut","SubObjectType":"Standard Hut","CharName2":"USER_STATUS","CharValue2":"CLOSED"},"geometry":{"x":168.21,"y":-44.75}}]}
        """
        let huts = DocTracks.parseHuts(json); XCTAssertEqual(["Routeburn Flats Hut"], huts.map { $0.name }); XCTAssertEqual("20 each", huts[0].bunks)
        DocTracks.joinHutPages(huts, "{\"features\":[{\"attributes\":{\"name\":\"routeburn flats hut\",\"bookable\":\"Yes\",\"staticLink\":\"https://www.doc.govt.nz/link/abc.aspx\"}}]}")
        XCTAssertTrue(huts[0].bookable); XCTAssertEqual("https://www.doc.govt.nz/link/abc.aspx", huts[0].page)
    }
    func testChainsPiecesInOrderAndLeavesDistantOnesOut() {
        let a = [Coordinate(170.0, -44.0), Coordinate(170.01, -44.0)], b = [Coordinate(170.02, -44.0), Coordinate(170.01, -44.0)]
        let c = [Coordinate(169.99, -44.0), Coordinate(170.0, -44.0)], far = [Coordinate(171.0, -44.0), Coordinate(171.01, -44.0)]
        XCTAssertEqual([169.99, 170.0, 170.01, 170.02], DocTracks.chain([b, far, a, c], Coordinate(170.005, -44.0)).map { $0.longitude })
        XCTAssertTrue(DocTracks.chain([], Coordinate(0, 0)).isEmpty)
    }
    func testHutsAlongTheTrackInOrder() {
        let line = (0...10).map { Coordinate(170.0 + Double($0) * 0.01, -44.0) }
        func hut(_ name: String, _ lon: Double, _ lat: Double) -> DocTracks.Hut { DocTracks.Hut(name, "Standard Hut", "8 each", "", Coordinate(lon, lat)) }
        let stops = DocTracks.stops([hut("End", 170.099, -44.001), hut("Start", 170.001, -44.0005), hut("Far", 170.05, -44.05)], line)
        XCTAssertEqual(["Start", "End"], stops.map { $0.hut.name })
        XCTAssertEqual(DocTracks.length(line), stops[1].along, accuracy: 200)
        let b = DocTracks.bounds(line)!; XCTAssertTrue(b[0] < 170.0 && b[2] > 170.1 && b[1] < -44.0 && b[3] > -44.0)
    }
    func testHutNamesWithoutAssetCodes() {
        XCTAssertEqual("South Ohau Hut", DocTracks.hutName("T3: South Ohau Hut"))
        XCTAssertEqual("Mintaro Hut", DocTracks.hutName("Mintaro Hut (2021)"))
        XCTAssertEqual("Top Crooked Hut", DocTracks.hutName("Top Crooked Hut 3PM"))
        XCTAssertEqual("Iron Gate Hut", DocTracks.hutName("Iron Gate Hut - 2019"))
        XCTAssertEqual("Field Hut", DocTracks.hutName("Field Hut (H)"))
        XCTAssertEqual("Pouakai Hut", DocTracks.hutName("Pouakai Hut (404823) 2025"))
        XCTAssertEqual("Pinnacles Hut", DocTracks.hutName("Pinnacles Hut (Mt Somers Track)"))
        XCTAssertEqual("Julia Hut (Old 1958)", DocTracks.hutName("Julia Hut (Old 1958)"))
        XCTAssertEqual("Cedar Flat Hut (Historic)", DocTracks.hutName("Cedar Flat Hut (Historic)"))
    }
    func testHutsTheWalksPageNames() {
        func stop(_ n: String, _ at: Double) -> DocTracks.Stop { DocTracks.Stop(DocTracks.Hut(n, "", "", "", Coordinate(168.0, -45.0)), at) }
        let near = [stop("Mid Caples Hut", 8900), stop("Mckellar Hut", 30200), stop("Greenstone Hut", 48600), stop("Slip Flat Hut", 52000)]
        let page = "There are 3 DOC huts on this track: Mid Caples Hut McKellar Hut Greenstone Hut. Slip Flat is a large open area about halfway down the gorge."
        XCTAssertEqual(["Mid Caples Hut", "Mckellar Hut", "Greenstone Hut"], DocTracks.named(near, page).map { $0.hut.name })
        XCTAssertEqual(4, DocTracks.named(near, "A walk up the valley.").count)
        let others = [DocTracks.Stop(DocTracks.Hut("Mōkihinui Forks Hut", "", "", "", Coordinate(172.0, -41.6)), 60000), DocTracks.Stop(DocTracks.Hut("Slip Flat Hut", "", "", "", Coordinate(172.0, -41.6)), 52000)]
        XCTAssertEqual(["Mōkihinui Forks Hut"], DocTracks.namedOnly(others, "Goat Creek Hut to Mokihinui Forks Hut Distance: 8 km").map { $0.hut.name })
        XCTAssertEqual(0, DocTracks.namedOnly(others, "A walk up the valley.").count); XCTAssertEqual(0, DocTracks.namedOnly(others, "").count)
    }
}

final class WalkRoutesTests: XCTestCase {
    private static let page = DocPages.parse(try! Fixtures.fixture("docpages/gillespie-pass-circuit.html"))
    private static let legs = DocPages.legs(page)
    private static let line = DocTracks.parseLines(try! Fixtures.fixture("gillespie/doc-walk-line-gillespie-pass-circuit.json"))
    private static let places = PlaceSearch(String(decoding: try! Fixtures.asset("search/places.tsv"), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    private static func locate(_ name: String, _ near: Coordinate) -> Coordinate? { places.locate(name, near, 40.0).map { Coordinate($0.longitude, $0.latitude) } }
    private var legs: [DocPages.Leg] { WalkRoutesTests.legs }

    func testReadsDocsLegsWithTimesAndDistances() {
        XCTAssertEqual(["Makarora to Young Hut", "Young Hut to Siberia Hut", "Siberia Hut to Makarora", "Siberia Hut to Kerin Forks Hut", "Kerin Forks to Makarora – SH6"], legs.map { $0.title })
        XCTAssertEqual("6 to 7 hr", legs[0].time); XCTAssertEqual(20.0, legs[0].km)
        XCTAssertEqual(12.0, legs[1].km)
        XCTAssertTrue(legs[1].blocks.first!.text.hasPrefix("Climb 1 hour to the bushline"))
        XCTAssertEqual(["Makarora to Young Hut", "Young Hut to Siberia Hut", "Siberia Hut to Kerin Forks Hut", "Kerin Forks to Makarora – SH6"], WalkRoutes.walked(legs).map { $0.title })
        XCTAssertEqual("Makarora", WalkRoutes.plain("Makarora – SH6"))
        XCTAssertEqual("Heaphy Hut", WalkRoutes.plain("Heaphy Hut via Lewis Shelter"))
        XCTAssertEqual("Kerin Forks to Makarora", WalkRoutes.title("Kerin Forks to Makarora – SH6"))
        XCTAssertEqual("Lewis Pass to Ada Pass Hut", WalkRoutes.title("Lewis Pass - Cannibal Gorge Hut - Ada Pass Hut"))
    }
    func testFollowsTheCircuitNotTheTopForksExtension() throws {
        let route = try XCTUnwrap(WalkRoutes.route(WalkRoutesTests.line, legs, WalkRoutesTests.locate), WalkRoutes.lastFailure)
        XCTAssertTrue((45_000.0...60_000.0).contains(route.meters), "circuit \(route.meters) m")
        XCTAssertTrue(route.points.allSatisfy { $0.longitude > 169.0 })
        let start = route.points.first!, end = route.points.last!
        XCTAssertTrue(start.latitude > -44.2 && start.longitude > 169.25, "starts at \(start)")
        XCTAssertTrue(end.latitude < -44.25, "ends at \(end)")
        let young = route.sections.filter { $0.title == "Makarora to Young Hut" }.first!
        XCTAssertEqual(20_000.0, young.to - young.from, accuracy: 5_000)
        let siberia = route.sections.filter { $0.title == "Young Hut to Siberia Hut" }.first!
        XCTAssertEqual(12_000.0, siberia.to - siberia.from, accuracy: 4_000)
        XCTAssertEqual(young.to, siberia.from, accuracy: 1.0)
        let summary = route.sections.filter { $0.title == "Siberia Hut to Makarora" }.first!
        XCTAssertEqual(route.meters, summary.to, accuracy: 1.0)
        XCTAssertEqual(5, route.sections.count)
    }
    private func leg(_ title: String, _ km: Double?, _ time: String = "") -> DocPages.Leg {
        let stops = title.components(separatedBy: " to ")
        return DocPages.Leg(stops.first!, stops.last!, title, time, km, [], stops)
    }
    func testWalksAlternativesTheWayDocDescribesThem() {
        let legs = [leg("Marahau to Anchorage", 12.4), leg("Anchorage to Bark Bay", 11.5), leg("Bark Bay to Awaroa", 13.5), leg("Awaroa to Whariwharangi Bay", 16.0),
                    leg("Awaroa to Tōtaranui", 7.1), leg("Tōtaranui to Whariwharangi Bay", 7.4), leg("Whariwharangi Bay to Wainui", 5.7), leg("Whariwharangi Bay to Tōtaranui", 7.4)]
        XCTAssertEqual(["Marahau to Anchorage", "Anchorage to Bark Bay", "Bark Bay to Awaroa", "Awaroa to Tōtaranui", "Tōtaranui to Whariwharangi Bay", "Whariwharangi Bay to Wainui"], WalkRoutes.walked(legs).map { $0.title })
        let passes = [leg("SH73 to Carrington Hut", nil, "4–5 hours one way"), leg("Carrington Hut to Park Morpeth Memorial Hut", nil, "9–10 hours one way"), leg("Carrington Hut to Harman Pass", nil, "3 hours one way"), leg("Harman Pass to Park Morpeth Memorial Hut", nil, "6 hours")]
        XCTAssertEqual(["SH73 to Carrington Hut", "Carrington Hut to Harman Pass", "Harman Pass to Park Morpeth Memorial Hut"], WalkRoutes.walked(passes).map { $0.title })
        XCTAssertEqual(3.5, WalkRoutes.hours("3 hr 30 min"), accuracy: 0.6); XCTAssertEqual(0.5, WalkRoutes.hours("30 min"), accuracy: 0.01)
    }
    func testReadsLegsWrittenWithDashesAndSeveralStops() {
        let html = """
        <doc-accordion-item header-text="Description"><div class="block textblock x"><h3>Places to stay</h3><p>Huts: five.</p>
            <h3>Lewis Pass - Cannibal Gorge Hut - Ada Pass Hut</h3><p>Time: 3 hr 30 min to Cannibal Gorge Hut, 5 hr to Ada Pass Hut<br>Distance: 7 km to Cannibal Gorge Hut, 10 km to Ada Pass Hut</p><p>The track leaves the picnic area.</p>
            <h3>Side trip: Tarn Nature Walk</h3><p>Time: 20 min</p>
            <h3>Ada Pass Hut - Christopher Hut</h3><p>Time: 4 hr<br>Distance: 11 km</p></div></doc-accordion-item>
        """
        let legs = DocPages.legs(DocPages.parse(html))
        XCTAssertEqual(2, legs.count)
        XCTAssertEqual(["Lewis Pass", "Cannibal Gorge Hut", "Ada Pass Hut"], legs[0].stops); XCTAssertEqual(10.0, legs[0].km)
        XCTAssertEqual(["The track leaves the picnic area."], legs[0].blocks.map { $0.text })
        XCTAssertEqual(["Lewis Pass - Cannibal Gorge Hut - Ada Pass Hut", "Ada Pass Hut - Christopher Hut"], WalkRoutes.walked(legs).map { $0.title })
        XCTAssertEqual(2, DocPages.legs(DocPages.parse(html.replacingOccurrences(of: "header-text=\"Description\"", with: "header-text=\"Track description\""))).count)
    }
    func testReadsTheMilfordTracksDocPage() throws {
        let html = try Fixtures.fixture("docpages/milford-track.html")
        let o = DocPages.overview(html)
        XCTAssertEqual("Milford Track", o.title); XCTAssertEqual("4 days", o.time); XCTAssertEqual("Intermediate tramping track", o.difficulty)
        XCTAssertEqual("53.5 km one way", o.distance); XCTAssertTrue(o.intro.hasPrefix("Take a journey through the heart of Fiordland")); XCTAssertTrue(o.image.hasPrefix("https://www.doc.govt.nz/"))
        XCTAssertEqual("No dogs.", o.dogs)
        let legs = DocPages.legs(DocPages.parse(html))
        XCTAssertEqual(["Glade Wharf to Clinton Hut", "Clinton Hut to Mintaro Hut", "Mintaro Hut to Dumpling Hut", "Dumpling Hut to Sandfly Point"], legs.map { $0.title })
        XCTAssertEqual(4, WalkRoutes.walked(legs).count)
        XCTAssertEqual(53_500.0, WalkRoutes.stated(o.distance)!, accuracy: 0.1)
        XCTAssertEqual(8_000.0, WalkRoutes.stated("16 km return via same track")!, accuracy: 0.1)
        XCTAssertEqual(56_000.0, WalkRoutes.stated("56 km loop")!, accuracy: 0.1)
        XCTAssertEqual(1_500.0, WalkRoutes.stated("1.5 km one way return via same track")!, accuracy: 0.1)
        XCTAssertNil(WalkRoutes.stated("10 km | 20 km return via same track"))
        XCTAssertNil(WalkRoutes.stated("Various: 200 m – 11.7 km one way"))
    }
    func testAWalkIsDocsLineWhenItsLegsCoverOnlyPartOfIt() throws {
        let rees = [(0...60).map { Coordinate(168.30 + Double($0) * 0.01, -44.60) }]
        let part = WalkRoutes.Route(Array(rees[0].prefix(20)), [])
        let (walk, byLegs) = WalkRoutes.extent(part, rees, "63 km one way")
        XCTAssertFalse(byLegs); XCTAssertEqual(DocTracks.length(rees[0]), walk.sumOf { DocTracks.length($0) }, accuracy: 1.0)
        let route = try XCTUnwrap(WalkRoutes.route(WalkRoutesTests.line, legs, WalkRoutesTests.locate))
        let (circuit, legsUsed) = WalkRoutes.extent(route, WalkRoutesTests.line, "56 km loop")
        XCTAssertTrue(legsUsed); XCTAssertEqual(1, circuit.count); XCTAssertTrue(circuit[0].allSatisfy { $0.longitude > 169.0 })
    }
    func testAHutOnTheLineEndsTheWalkWhateverTheLegDistance() throws {
        let valley = (0...130).map { Coordinate(168.80 - Double($0) * 0.0006, -44.55 + Double($0) * 0.00072) }
        let climb = (0...15).map { Coordinate(valley.last!.longitude + 0.0004 - Double($0) * 0.0012, valley.last!.latitude + 0.0004 + Double($0) * 0.0006) }
        let hut = climb.last!, flat = valley[125]
        func leg(_ t: String, _ km: Double) -> DocPages.Leg { let p = t.components(separatedBy: " to "); return DocPages.Leg(p[0], p[1], t, "", km, []) }
        let legs = [leg("Raspberry Creek car park to Aspiring Hut", 9.0), leg("Aspiring Hut to Pearl Flat", 5.0), leg("Pearl Flat to Liverpool Hut", 1.0)]
        let places = ["Aspiring Hut": valley[75], "Pearl Flat": flat, "Liverpool Hut": hut]
        let route = try XCTUnwrap(WalkRoutes.route([valley, climb], legs) { n, _ in places[n] }, WalkRoutes.lastFailure)
        XCTAssertLessThan(DocTracks.meters(route.points.last!, hut), 20, "ends at the hut")
        XCTAssertLessThan(DocTracks.meters(route.points.first!, valley.first!), 20, "starts at the car park end")
    }
    func testNoLegsNoRoute() { XCTAssertNil(WalkRoutes.route(WalkRoutesTests.line, [], WalkRoutesTests.locate)) }
}

final class JavaQueueTests: XCTestCase {
    /// The heap keeps java.util.PriorityQueue's order for equal keys.
    func testEqualKeysComeOutInJavasOrder() {
        // java.util.PriorityQueue (JDK 21) with Double.compare on the first value, these
        // ten offered in order, polls 1,3,7,5,9,6,8,4,2,0 (run on a JVM).
        var q = distanceQueue()
        for (d, i) in [(1.0, 0), (0.0, 1), (1.0, 2), (0.0, 3), (1.0, 4), (0.0, 5), (0.5, 6), (0.0, 7), (1.0, 8), (0.5, 9)] { q.add((d, i)) }
        var out: [Int] = []
        while let x = q.poll() { out.append(x.1) }
        XCTAssertEqual(out, [1, 3, 7, 5, 9, 6, 8, 4, 2, 0])
    }
}
