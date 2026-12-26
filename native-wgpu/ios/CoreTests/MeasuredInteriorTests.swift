import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

final class MeasuredInteriorTests: XCTestCase {
    private func raster(_ id: TileId) -> DemSampling.Raster {
        // A smooth slope: height rises 1 m per pixel eastward and 2 m per pixel southward.
        var samples = [Float](repeating: 0, count: 65536)
        for i in 0..<65536 { let column = i % 256, row = i / 256; samples[i] = Float(100 + column + 2 * row) }
        return DemSampling.Raster(id, samples)
    }
    private func height(_ p: MeasuredInterior.Patch, _ i: Int, _ j: Int) -> Float {
        let o = 16 + (j * 129 + i) * 4
        return Float(bitPattern: UInt32(p.packet[o]) | UInt32(p.packet[o + 1]) << 8 | UInt32(p.packet[o + 2]) << 16 | UInt32(p.packet[o + 3]) << 24)
    }
    func testInteriorComesFromTheParentOnlyInsideItsMeasuredRectangle() {
        let parent = TileId(13, 7967, 5200)
        for (x, y, rect) in [(15934, 10400, [1, 1, 128, 128]), (15935, 10401, [0, 0, 127, 127])] {
            guard let p = MeasuredInterior.sample(14, x, y, raster(parent)) else { return XCTFail("no patch") }
            XCTAssertEqual(p.rect, rect); XCTAssertEqual(p.packet.count, 16 + 129 * 129 * 4)
            XCTAssertEqual(height(p, rect[0] == 1 ? 0 : 128, 64), 0, "outside the rectangle: unset")
            // Vertex i sits half a parent pixel from the parent's pixel centres: the slope's value there.
            let i = 64, j = 32
            let px = Double(x * 256 + i * 2) / 2 - 0.5 - Double(parent.x * 256), py = Double(y * 256 + j * 2) / 2 - 0.5 - Double(parent.y * 256)
            XCTAssertEqual(Double(height(p, i, j)), 100 + px + 2 * py, accuracy: 1e-3)
        }
    }
    func testOnlyItsOwnParentAndPlausibleZoomsAreUsed() {
        XCTAssertNil(MeasuredInterior.sample(14, 15934, 10400, raster(TileId(13, 7968, 5200))))
        XCTAssertNil(MeasuredInterior.sample(0, 0, 0, raster(TileId(0, 0, 0))))
        XCTAssertNil(MeasuredInterior.sample(20, 0, 0, raster(TileId(19, 0, 0))))
    }
    func testEligibleRanks() {
        XCTAssertTrue(ProgressiveTerrain.eligibleRank(0)); XCTAssertTrue(ProgressiveTerrain.eligibleRank(4))
        XCTAssertFalse(ProgressiveTerrain.eligibleRank(8)); XCTAssertTrue(ProgressiveTerrain.eligibleRank(64))
        XCTAssertTrue(ProgressiveTerrain.eligibleRank(75)); XCTAssertFalse(ProgressiveTerrain.eligibleRank(76))
    }
}
