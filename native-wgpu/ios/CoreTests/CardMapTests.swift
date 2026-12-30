import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// CardMapTest, ported: what the recording card's small map shows.
final class CardMapTests: XCTestCase {
    private let here = Coordinate(169.05, -44.18)
    /// Metres over the map's height.
    private func span(_ v: CardMap.View) -> Double { v.h * v.scale * 40_075_016.686 * cos(here.latitude * .pi / 180) }
    func testShowsAboutAKilometreThenMore() {
        for (step, m) in [(0, 1000.0), (1, 2500.0)] {
            let v = CardMap.view(here, [], [], [], step, 243, 160)
            XCTAssertEqual(m, span(v), accuracy: m * 0.01); XCTAssertEqual(121.5, v.px(here), accuracy: 1e-6); XCTAssertEqual(80, v.py(here), accuracy: 1e-6)
        }
    }
    func testMakesRoomForWhatIsAhead() {
        let east = [here, Coordinate(169.10, -44.18)], v = CardMap.view(here, east, east, [], 0, 190, 190)
        XCTAssertEqual(190 * 0.3, v.px(here), accuracy: 2); XCTAssertEqual(95, v.py(here), accuracy: 1)
        // A turn close by: towards where the route goes, not where it ends.
        let bend = [here, Coordinate(169.05, -44.176), Coordinate(169.20, -44.176)], b = CardMap.view(here, bend, bend, [], 0, 190, 190)
        XCTAssertGreaterThan(b.py(here), 95 + 20); XCTAssertEqual(95, b.px(here), accuracy: 2)
        // Never so far that a shallower cut of the picture loses the dot.
        XCTAssertLessThanOrEqual(b.py(here), 190 * 0.7 + 0.01)
    }
    func testShowsTheWholeRouteAndYou() {
        let route = [Coordinate(169.0, -44.25), Coordinate(169.1, -44.15)], v = CardMap.view(here, route, route, [], 2, 243, 160)
        for p in route + [here] { XCTAssert((5...238).contains(v.px(p))); XCTAssert((5...155).contains(v.py(p))) }
        // No route: the walk so far. A short one is not shown closer than the first step.
        let s = CardMap.view(here, [], [], [here, Coordinate(169.0501, -44.18)], 2, 243, 160); XCTAssertEqual(1000, span(s), accuracy: 20)
        // Te Araroa: about where you are.
        let long = [Coordinate(172.7, -34.4), Coordinate(168.3, -46.6)], t = CardMap.view(here, long, long, [], 2, 243, 160)
        XCTAssertEqual(60_000, span(t), accuracy: 700); XCTAssertEqual(121.5, t.px(here), accuracy: 1e-6)
    }
    func testReadsTheTilesUnderItYoursFirst() {
        let v = CardMap.view(here, [], [], [], 0, 190, 190)
        XCTAssertEqual(16, v.zoom(3)); XCTAssertEqual(15, CardMap.view(here, [], [], [], 1, 190, 190).zoom(3))
        let n = Double(1 << 16), t = v.tiles(16, here)
        XCTAssertEqual(CardMap.Tile(x: Int(CardMap.x(here) * n), y: Int(CardMap.y(here) * n)), t.first)
        XCTAssertEqual(t.count, Set(t).count); XCTAssert((4...16).contains(t.count))
        XCTAssertLessThanOrEqual(Double(t.map { $0.x }.min()!), (v.x - 95 * v.scale) * n); XCTAssertGreaterThanOrEqual(Double(t.map { $0.x }.max()! + 1), (v.x + 95 * v.scale) * n)
        XCTAssertLessThanOrEqual(Double(t.map { $0.y }.min()!), (v.y - 95 * v.scale) * n); XCTAssertGreaterThanOrEqual(Double(t.map { $0.y }.max()! + 1), (v.y + 95 * v.scale) * n)
    }
    func testTheZoomButtonKeepsOffTheRoute() {
        let v = CardMap.view(here, [], [], [], 0, 190, 190)
        func p(_ x: Double, _ y: Double) -> Coordinate { Coordinate((v.x + (x - 95) * v.scale) * 360 - 180, atan(sinh(.pi * (1 - 2 * (v.y + (y - 95) * v.scale)))) * 180 / .pi) }
        XCTAssertFalse(CardMap.buttonRight(v, here, [])); XCTAssertFalse(CardMap.buttonRight(v, here, [here, p(180, 189)])); XCTAssert(CardMap.buttonRight(v, here, [here, p(10, 189)]))
        XCTAssert(CardMap.buttonRight(v, p(20, 180), [p(20, 180), p(180, 180)]))
    }
    func testDrawnAgainOnlyAfterAShortWalk() {
        func sign(_ p: Coordinate, _ step: Int = 0) -> String { CardMap.signature(p, nil, step, CardMap.view(p, [], [], [], step, 243, 160)) }
        let seen = Set((0...100).map { sign(Coordinate(169.05 + Double($0) * 0.0000125, -44.18)) }).count // 100 m
        XCTAssert((2...4).contains(seen), "\(seen)"); XCTAssertNotEqual(sign(here), sign(here, 1))
    }
    func testTheLineStillAhead() {
        let line = RouteGuide.flat((0...10).map { Coordinate(169.0 + Double($0) * 0.001, -44.18) }), g = RouteGuide("r", "R", line, [])
        XCTAssertEqual(11, g.rest().count)
        g.move(Coordinate(169.0, -44.18)); g.move(Coordinate(169.0025, -44.18)); let left = g.rest()
        XCTAssertEqual(169.0025, left[0].longitude, accuracy: 1e-6); XCTAssertEqual(169.003, left[1].longitude, accuracy: 1e-9); XCTAssertEqual(9, left.count)
        for i in 3...10 { g.move(Coordinate(169.0 + Double(i) * 0.001, -44.18)) }
        XCTAssertLessThanOrEqual(g.rest().count, 1)
        let back = RouteGuide("r", "R", line, []); back.move(Coordinate(169.01, -44.18)); back.move(Coordinate(169.0075, -44.18))
        XCTAssertEqual(169.0, back.rest().last!.longitude, accuracy: 1e-9); XCTAssertEqual(169.0075, back.rest().first!.longitude, accuracy: 1e-6)
    }
}
