import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

final class SharedLinesTests: XCTestCase {
    private let y0 = CameraMath.mercatorY(-44.0)
    private var m: Double { DocWalks.worldMeters(1.0, y0) }
    /// East along 44° S: a point every 100 m, [north] metres north of it.
    private func east(_ from: Int, _ to: Int, _ north: Double = 0) -> [VectorTile.Point] {
        let u = m
        return (from...to).map { (i: Int) -> VectorTile.Point in VectorTile.Point(0.97 + Double(i) * 100 * u, y0 - north * u) }
    }
    private func length(_ p: [VectorTile.Point]) -> Double {
        var d = 0.0
        for i in 1..<p.count { d += hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y) }
        return d / m
    }
    private func walk(_ guid: String, _ paths: [VectorTile.Point]...) -> DocWalks.Line {
        var d = 0.0; for p in paths { d += length(p) }
        return DocWalks.Line(guid, d, paths)
    }
    private func draw(_ lines: DocWalks.Line...) -> [[VectorTile.Point]] { SharedLines.drawnOnce(lines) { [$0] } }

    func testASectionOfALongerWalkIsDrawnOnce() {
        let great = east(0, 100)
        XCTAssertEqual(draw(walk("section", east(20, 50, 8)), walk("great", great)), [great])
    }
    func testAWalkLeavingASharedPathKeepsItsOwnPart() {
        let u = m
        let north: [VectorTile.Point] = (1...30).map { (i: Int) -> VectorTile.Point in VectorTile.Point(0.97 + 3000 * u, y0 - Double(i) * 100 * u) }
        let out = draw(walk("long", east(0, 100)), walk("branch", east(0, 30, 5) + north))
        XCTAssertEqual(out.count, 2)
        guard out.count == 2 else { return }
        XCTAssertTrue((2900.0...3060.0).contains(length(out[1])), "\(length(out[1])) m")
        XCTAssertLessThan((y0 - out[1][0].y) / u, 60)
    }
    func testCrossingAndSeparateWalksAreUntouched() {
        let u = m, long = east(0, 100), away = east(0, 40, 300)
        let across = [VectorTile.Point(0.97 + 4000 * u, y0 + 2000 * u), VectorTile.Point(0.97 + 4000 * u, y0 - 2000 * u)]
        XCTAssertEqual(Set(draw(walk("a", long), walk("b", across), walk("c", away))), Set([long, across, away]))
    }
    func testTwoPathsOfOneWalkOverEachOtherAreDrawnOnce() {
        XCTAssertEqual(draw(walk("a", east(0, 50), east(10, 40, 6))).count, 1)
    }
}
