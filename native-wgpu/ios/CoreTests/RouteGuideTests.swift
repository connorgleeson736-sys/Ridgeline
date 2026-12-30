import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// RouteGuideTest, ported: what is left of the route being walked, and the lock screen's card.
final class RouteGuideTests: XCTestCase {
    private typealias Ahead = RouteGuide.Ahead
    private var step: Double { NativeGeo.distance(at(0), at(1)) }
    private func at(_ i: Double, _ off: Double = 0) -> Coordinate { Coordinate(170.10 + i * 0.001, -43.70 + off / 111_320) }
    private func line(_ way: [(Double, Double)]) -> [NativeGeo.ProfilePoint] {
        var p: [(Coordinate, Double)] = []
        for (a, b) in zip(way, way.dropFirst()) {
            let n = Int(abs((b.0 - a.0) * 10))
            for k in 0..<n { let t = Double(k) / Double(n); p.append((at(a.0 + (b.0 - a.0) * t), a.1 + (b.1 - a.1) * t)) }
        }
        p.append((at(way.last!.0), way.last!.1))
        return zip(RouteGuide.flat(p.map { $0.0 }), p).map { q, h in var r = q; r.height = h.1; return r }
    }
    private func pass() -> RouteGuide { RouteGuide("r", "The Pass", line([(0, 500), (50, 1500), (100, 700)]), [(30 * step, "Mid Hut"), (99 * step, "End Hut")]) }
    private func walk(_ g: RouteGuide, _ from: Double, _ to: Double, _ off: Double = 0) { for i in stride(from: from, through: to, by: to > from ? 0.25 : -0.25) { g.move(at(i, off)) } }
    func testSaysWhatIsLeftToTheNextHutThenTheEnd() {
        let g = pass(); XCTAssertEqual(Ahead(name: "The Pass", note: "Finding GPS…"), g.ahead())
        walk(g, 0, 10, 40); XCTAssertEqual(10 * step, g.done!, accuracy: 3); XCTAssertEqual(Ahead(name: "Mid Hut", note: "1.6 km · 400 m up to go"), g.ahead())
        walk(g, 10.25, 40); XCTAssertEqual(Ahead(name: "End Hut", note: "4.8 km · 200 m up to go"), g.ahead())
        walk(g, 40.25, 60); XCTAssertEqual("3.2 km to go", g.ahead().note)
        walk(g, 60.25, 100); XCTAssertEqual(Ahead(name: "End Hut", note: "You’re there"), g.ahead())
    }
    func testWalkedFromItsEnd() {
        let g = pass(); walk(g, 100, 80); XCTAssertTrue(g.back); XCTAssertEqual(20 * step, g.done!, accuracy: 1)
        XCTAssertEqual(Ahead(name: "Mid Hut", note: "4.0 km · 480 m up to go"), g.ahead())
        XCTAssertEqual(700, g.walked().first!.height!, accuracy: 1e-6); XCTAssertEqual(g.length, g.walked().last!.distance, accuracy: 1e-6)
        walk(g, 79.75, 20); XCTAssertEqual(Ahead(name: "The Pass", note: "1.6 km to go"), g.ahead())
    }
    func testTurningRoundPointsBack() {
        let g = pass(); walk(g, 0, 40); walk(g, 39.75, 37); XCTAssertFalse(g.back)
        walk(g, 36.75, 34); XCTAssertTrue(g.back); XCTAssertEqual(Ahead(name: "Mid Hut", note: "320 m to go"), g.ahead())
    }
    func testThereAndBackKeepsItsPlace() {
        let g = RouteGuide("r", "Hut and back", line([(0, 500), (40, 900), (0, 500)]), [(40 * step, "Hut")])
        walk(g, 0, 20); XCTAssertEqual(20 * step, g.done!, accuracy: 2); XCTAssertEqual("Hut", g.ahead().name)
        walk(g, 20.25, 40); walk(g, 39.75, 20); XCTAssertFalse(g.back); XCTAssertEqual(60 * step, g.done!, accuracy: 2)
        XCTAssertEqual(Ahead(name: "Hut and back", note: "1.6 km to go"), g.ahead())
    }
    func testLoopTheOtherWayRound() {
        let ring: [Coordinate] = (0...200).map { let a = Double($0) / 200 * 2 * Double.pi; return Coordinate(170.1 + 0.01 * sin(a), -43.7 + 0.0075 * cos(a)) }
        let g = RouteGuide("r", "Loop", RouteGuide.flat(ring), []); for i in 0...50 { g.move(ring[i]) }
        XCTAssertFalse(g.back); XCTAssertEqual(0.25, g.done! / g.length, accuracy: 0.02)
        let h = RouteGuide("r", "Loop", RouteGuide.flat(ring), []); for i in 0...50 { h.move(ring[200 - i]) }
        XCTAssertTrue(h.back); XCTAssertEqual(0.25, h.done! / h.length, accuracy: 0.02)
        XCTAssertEqual("\(RouteGuide.short(h.length - h.done!)) to go", h.ahead().note)
    }
    func testBeforeAndOffTheRoute() {
        let g = pass(); g.move(at(10, 1200)); XCTAssertNil(g.done); XCTAssertEqual("1.2 km to the route", g.ahead().note)
        walk(g, 10, 20); g.move(at(21, 320)); XCTAssertEqual(Ahead(name: "Mid Hut", note: "320 m off the route"), g.ahead()); XCTAssertEqual(20 * step, g.done!, accuracy: 2)
        XCTAssertFalse(g.on); XCTAssertTrue(g.measured); XCTAssertFalse(RouteGuide("r", "n", RouteGuide.flat([at(0), at(1)]), []).measured)
        g.move(at(60)); XCTAssertEqual(60 * step, g.done!, accuracy: 2); XCTAssertFalse(g.back)
    }
    func testKeptOnDisk() {
        let g = pass(), h = RouteGuide.decode(g.encode())!
        XCTAssertEqual(g.line, h.line); XCTAssertEqual(g.huts.map { $0.0 }, h.huts.map { $0.0 }); XCTAssertEqual(g.huts.map { $0.1 }, h.huts.map { $0.1 })
        XCTAssertEqual("The Pass", h.name); XCTAssertEqual("r", h.id)
        XCTAssertNil(RouteGuide.decode("")); XCTAssertNil(RouteGuide.decode("#1\nr\nThe Pass\n"))
        XCTAssertEqual(0, RouteGuide.decode(RouteGuide("r", "n", RouteGuide.flat([at(0), at(1)]), []).encode())!.huts.count)
    }
    func testTheCard() {
        func fix(_ i: Double, _ h: Double?) -> TrackFix { TrackFix(point: at(i), altitude: h, time: 1_700_000_000_000 + Int64(i * 60_000), accuracy: 5, gap: false) }
        let fixes = (0...40).map { fix(Double($0) / 2, 700 + Double($0) / 2) }
        let g = pass(); for f in fixes { g.move(f.point) }
        let c = RecordingCard.of(false, fixes, g, true)
        XCTAssertEqual("Mid Hut", c.title); XCTAssertEqual(0.2, c.done, accuracy: 0.001); XCTAssertEqual(RecordingCard.COLUMNS, c.graph.count)
        XCTAssertEqual(0, c.graph.first); XCTAssertTrue((99...100).contains(c.graph.max()!)); XCTAssertEqual(20, c.graph.last)
        XCTAssertTrue(RecordingCard.of(true, fixes, g, true).note.hasPrefix("Paused · "))
        let plain = RecordingCard.of(false, fixes, nil, true)
        XCTAssertEqual("Recording", plain.title); XCTAssertEqual(NzGrid.topo50(fixes.last!.point), plain.note); XCTAssertEqual(1, plain.done); XCTAssertLessThan(plain.graph.last!, 25)
        XCTAssertEqual("", RecordingCard.of(false, fixes, nil, false).note); XCTAssertEqual("Finding GPS…", RecordingCard.of(false, [], nil, true).note)
        XCTAssertEqual([], RecordingCard.of(false, (0...5).map { fix(Double($0), nil) }, nil, true).graph)
    }
}
