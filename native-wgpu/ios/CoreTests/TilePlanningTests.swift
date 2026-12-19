import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// DetailPolicyTest, SourceDemandTest and BackdropTest, ported.
final class TilePlanningTests: XCTestCase {
    private func id(_ z: Int, _ x: Int, _ y: Int) -> TileId { TileId(z, x, y) }
    private func contains(_ a: TileId, _ b: TileId) -> Bool { a.z <= b.z && (b.x >> (b.z - a.z)) == a.x && (b.y >> (b.z - a.z)) == a.y }
    private func map(_ rows: [(TileId, Int)]) -> [TileId: Int] { var m: [TileId: Int] = [:]; for (k, v) in rows { m[k] = v }; return m }
    func testDetailTargets() {
        XCTAssertEqual(431.0, DetailPolicy.target(true, DetailPolicy.DEFAULT))
        XCTAssertEqual(256.0 / pow(2.0, 0.25), DetailPolicy.target(false, DetailPolicy.DEFAULT), accuracy: 0.000001)
        for geometry in [true, false] {
            let targets = (0...6).map { DetailPolicy.target(geometry, $0) }
            XCTAssertEqual(targets, targets.sorted(by: >))
            XCTAssertEqual(targets.first, DetailPolicy.target(geometry, -1)); XCTAssertEqual(targets.last, DetailPolicy.target(geometry, 7))
        }
    }
    func testAncestorsConsumeBudgetWithoutRemovingVisibleCoverage() {
        var input: [TileId] = []
        for x in 0...15 { for y in 0...15 { input.append(id(18, 254000 + x, 166000 + y)) } }
        for budget in [16, 32, 64, 128] {
            let out = SourceDemand.bounded(input, budget)
            XCTAssertLessThanOrEqual(out.count, budget)
            for t in input { XCTAssertTrue(out.contains { contains($0.0, t) }) }
        }
    }
    func testAffordableSourcesKeepFullDetail() {
        let leaf = id(12, 3984, 2600), d = map(SourceDemand.bounded([leaf], 16))
        XCTAssertNotNil(d[leaf]); XCTAssertLessThanOrEqual(d.count, 16)
        XCTAssertLessThan(d[id(11, 1992, 1300)]!, d[leaf]!); XCTAssertEqual(0, d[id(11, 1992, 1300)])
    }
    func testVisibleDetailIsNeverEvictedToMakeRoomForAncestors() {
        let leaves = (0...23).map { id(18, 254000 + $0, 166000) }, d = map(SourceDemand.bounded(leaves, 32))
        XCTAssertLessThanOrEqual(d.count, 32); XCTAssertTrue(leaves.allSatisfy { d[$0] != nil }); XCTAssertNotNil(d[id(17, 127000, 83000)])
    }
    func testAllFourCloseLeavesPrecedeDistantCoverageAndBackgroundCoverageFirst() {
        let leaves = (0...47).map { id(18, 254000 + $0, 166000) }, d = map(SourceDemand.bounded(leaves, 64))
        let distant = d.filter { !leaves.contains($0.key) && !contains($0.key, leaves[0]) }.values
        for leaf in leaves.prefix(4) { XCTAssertLessThan(d[leaf]!, distant.min()!) }
        for leaf in leaves.dropFirst(4) { XCTAssertTrue(d.contains { p, priority in p.z < leaf.z && contains(p, leaf) && priority < d[leaf]! }) }
        XCTAssertLessThanOrEqual(d[leaves[0]]!, 1)
    }
    func testBackdropCoversEveryPlannedTileAboutFourLevelsAboveTheFocus() {
        var rows: [(TileId, Int)] = [(id(14, 15800, 10300), 0)]
        for (i, x) in (31600...31603).enumerated() { rows.append((id(15, x, 20600), 1 + i)) }
        for (i, x) in (31590...31612).enumerated() { rows.append((id(15, x, 20598), 64 + i)) }
        rows.append((id(13, 7900, 5149), 70))
        let b = SourceDemand.backdrop(rows)
        XCTAssertTrue(!b.isEmpty && b.count <= 6); XCTAssertTrue(b.allSatisfy { $0.z == 10 })
        for (t, _) in rows where t.z > 10 { XCTAssertTrue(b.contains { contains($0, t) }) }
        XCTAssertFalse(b.contains { t in rows.contains { $0.0 == t } })
    }
    func testBackdropLevelStaysWithinZoomFiveToTen() {
        XCTAssertEqual([id(10, 500000 >> 9, 330000 >> 9)], SourceDemand.backdrop([(id(19, 500000, 330000), 1)]))
        XCTAssertEqual([id(5, 30, 20)], SourceDemand.backdrop([(id(7, 120, 80), 1)]))
        XCTAssertTrue(SourceDemand.backdrop([(id(5, 30, 20), 1)]).isEmpty); XCTAssertTrue(SourceDemand.backdrop([]).isEmpty)
        var rows: [(TileId, Int)] = [(id(14, 15800, 10300), 1)]
        for i in 0..<40 { rows.append((id(12, 3900 + i * 3, 2575 + i), 64 + i)) }
        let b = SourceDemand.backdrop(rows)
        XCTAssertTrue((1...6).contains(b.count))
        for (t, _) in rows where t.z > b[0].z { XCTAssertTrue(b.contains { contains($0, t) }) }
    }
}
