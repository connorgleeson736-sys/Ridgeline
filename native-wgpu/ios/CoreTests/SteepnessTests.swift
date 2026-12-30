import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// The gradient's colours along a line, the same as the website's (core/steepness.js gave the figures here).
final class SteepnessTests: XCTestCase {
    private let line = (0...80).map { Coordinate(170.0 + Double($0) * 0.0003, -44.5) }
    private func height(_ i: Int) -> Double? {
        let n = Double(i), wave: Double = 80 * sin(n / 9)
        return i == 50 ? nil : 500 + wave + n * n * 0.03
    }
    private lazy var samples: [NativeGeo.ProfilePoint] = line.indices.map { NativeGeo.ProfilePoint(point: line[$0], distance: Double($0) * 25, height: height($0)) }
    func testGradesAndRunsAreTheWebsites() {
        let g = Steepness.grades(samples)
        XCTAssertEqual(g.map { $0.count }, [50, 30])
        XCTAssertEqual(g[0][0].g, 35.38220330561793, accuracy: 1e-9); XCTAssertEqual(g[0][20].g, -16.493184589444734, accuracy: 1e-9); XCTAssertEqual(g[1][10].g, 45.55012705963463, accuracy: 1e-9)
        let r = Steepness.runs(g)
        XCTAssertEqual(r.count, 247); XCTAssertEqual(r.reduce(0) { $0 + $1.level }, 5514)
        XCTAssertEqual(r[0].to, 145.799266361481, accuracy: 1e-9); XCTAssertEqual(r[0].level, 47)
        XCTAssertEqual(r.last!.from, 1999.5680816912177, accuracy: 1e-9); XCTAssertEqual(r.last!.level, 14)
    }
    func testColoursAreTheWebsites() {
        func rgb(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> UInt32 { 255 << 24 | r << 16 | g << 8 | b }
        XCTAssertEqual([0.0, 5, -10, 17, 44].map(Steepness.colour), [rgb(64, 214, 84), rgb(160, 217, 67), rgb(255, 220, 50), rgb(255, 163, 29), rgb(220, 30, 30)])
        XCTAssertEqual([0, 30, 47].map { Steepness.levelColour($0) }, [rgb(70, 214, 83), rgb(255, 146, 23), rgb(221, 33, 30)])
    }
    func testPaintedLineKeepsItsBendsAndGaps() throws {
        let p = try XCTUnwrap(Steepness.paint(line, samples))
        XCTAssertEqual(p.points.count, p.colors.count)
        XCTAssertTrue(line.allSatisfy(p.points.contains), "every bend")
        // The missing height at sample 50: nothing between its neighbours.
        let from = p.points.firstIndex(of: line[49])!, to = p.points.firstIndex(of: line[51])!
        XCTAssertTrue(p.colors[from..<to].allSatisfy { $0 == 0 })
        XCTAssertTrue(p.colors[..<from].allSatisfy { $0 >> 24 == 255 })
        XCTAssertEqual(p.colors[0], Steepness.levelColour(47))
    }
    func testOutsideThePartIsDimmed() throws {
        let p = try XCTUnwrap(Steepness.paint(line, samples, [(500, 1000)]))
        let a = p.points.firstIndex(of: line[20])!, b = p.points.firstIndex(of: line[40])!
        XCTAssertTrue(p.colors[..<(a - 3)].allSatisfy { $0 >> 24 == 0x80 })
        XCTAssertTrue(p.colors[(a + 3)..<(b - 3)].allSatisfy { $0 >> 24 == 255 })
    }
    func testNoHeightsNoGradient() { XCTAssertNil(Steepness.paint(line, [])) }
}
