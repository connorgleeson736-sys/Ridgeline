import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// SurfaceFocusTest.kt, ResidentCoverageTest.kt and SourceDemand.bootstrap.
final class SurfaceFocusTests: XCTestCase {
    private func point(_ pose: CameraPose) -> [Double] {
        let hit = CameraMath.anchor(pose, 320, 640, 1.0, 160.0, 320.0, 3000.0)!
        return [hit.mx * 360 - 180, CameraMath.latitude(hit.my), hit.elevation]
    }
    func testMeasuredSurfaceFocusInvalidatesThePlanAndNeverChangesTheCamera() {
        let pose = CameraPose(zoom: 12.0, bearing: 0, pitch: 70, elevation: 0)
        let tracker = SurfaceFocusTracker(), hit = point(pose)
        XCTAssertTrue(tracker.update(pose, 320, 640, 1.0, 1000, hit))
        let focus = tracker.current(pose, 320, 640, 1.0, 1000)!
        XCTAssertEqual(hit[0], focus.longitude); XCTAssertEqual(hit[1], focus.latitude); XCTAssertTrue(focus.range > 0)
        XCTAssertNotEqual(pose.latitude, focus.latitude)
        let cache = DemandPlanCache<DemandPlanKey, Int>(); var calls = 0
        let key = DemandPlanKey(width: 320, height: 640, pose: pose)
        XCTAssertEqual(cache.get(key) { calls += 1; return calls }, 1)
        var focused = key; focused.surfaceFocus = focus
        XCTAssertEqual(cache.get(focused) { calls += 1; return calls }, 2)
        XCTAssertEqual(cache.get(focused) { XCTFail("stable focus must reuse plan"); return -1 }, 2)
        XCTAssertEqual(pose.elevation, 0); XCTAssertEqual(pose.pitch, 70)
        XCTAssertFalse(tracker.needsSample(pose, 320, 640, 1.0, 1100, true, true))
        XCTAssertTrue(tracker.needsSample(pose, 320, 640, 1.0, 1240, true, true))
        XCTAssertFalse(tracker.pending(pose, 320, 640, 1.0, false))
    }
    func testMissingStaleAndOffscreenHitsFallBackWhileSmallMovementCanReuseRealHits() {
        let pose = CameraPose(zoom: 12.0, bearing: 0, pitch: 70, elevation: 0), tracker = SurfaceFocusTracker()
        tracker.update(pose, 320, 640, 1.0, 1000, point(pose))
        XCTAssertNotNil(tracker.current(pose.copy(longitude: pose.longitude + 0.00001), 320, 640, 1.0, 1100))
        XCTAssertNil(tracker.current(pose.copy(longitude: 171.0), 320, 640, 1.0, 1100))
        XCTAssertNil(tracker.current(pose.copy(longitude: pose.longitude + 0.00001), 320, 640, 1.0, 1600))
        XCTAssertNil(tracker.current(pose, 640, 320, 1.0, 1100))
        XCTAssertNotNil(tracker.current(pose, 320, 640, 1.0, 9999)) // unchanged camera needs no permanent sampling
        XCTAssertTrue(tracker.update(pose, 320, 640, 1.0, 1100, nil)); XCTAssertNil(tracker.current(pose, 320, 640, 1.0, 1100))
        XCTAssertTrue(tracker.pending(pose, 320, 640, 1.0, true)) // imagery can make existing terrain drawable
        XCTAssertFalse(tracker.needsSample(pose, 320, 640, 1.0, 1200, true, false))
        XCTAssertTrue(tracker.needsSample(pose, 320, 640, 1.0, 1340, true, false))
        tracker.update(pose, 320, 640, 1.0, 1200, [.nan, 0, 0]); XCTAssertNil(tracker.current(pose, 320, 640, 1.0, 1200))
        tracker.clear(); XCTAssertTrue(tracker.needsSample(pose, 320, 640, 1.0, 1300, false, false))
    }
}

final class ResidentCoverageTests: XCTestCase {
    private func reference(_ target: TileId, _ available: Set<TileId>, _ ancestors: Bool) -> Bool {
        if ancestors ? available.contains(where: { $0.contains(target) }) : available.contains(target) { return true }
        func children(_ id: TileId, _ rows: [TileId]) -> Bool {
            if available.contains(id) { return true }
            if rows.isEmpty || id.z >= 22 { return false }
            return (0..<4).allSatisfy { q in let c = TileId(id.z + 1, id.x * 2 + q % 2, id.y * 2 + q / 2); return children(c, rows.filter { c.contains($0) }) }
        }
        return children(target, available.filter { target.contains($0) })
    }
    func testCoverageIndexMatchesPartialAndNestedResidentTrees() {
        var rng = SystemRandomNumberGenerator()
        let root = TileId(10, 995, 650)
        for trial in 0..<100 {
            var available = Set((0...95).map { _ -> TileId in
                let dz = 1 + Int.random(in: 0..<10, using: &rng)
                return TileId(root.z + dz, (root.x << dz) + Int.random(in: 0..<(1 << dz), using: &rng), (root.y << dz) + Int.random(in: 0..<(1 << dz), using: &rng))
            })
            if trial % 2 == 0 { available.insert(root) }
            let index = ResidentCoverage.Index(available)
            for target in available.union([root]) { for ancestors in [false, true] {
                XCTAssertEqual(reference(target, available, ancestors), index.complete(target, allowAncestors: ancestors))
            } }
        }
    }
    func testCompleteChildrenCoverParentButPartialChildrenNeverDo() {
        let parent = TileId(12, 3982, 2600)
        let children = (0..<4).map { TileId(13, parent.x * 2 + $0 % 2, parent.y * 2 + $0 / 2) }
        XCTAssertTrue(ResidentCoverage.complete(parent, Set(children))); XCTAssertFalse(ResidentCoverage.complete(parent, Set(children.prefix(3))))
        let grandchildren = (0..<4).map { TileId(14, children.last!.x * 2 + $0 % 2, children.last!.y * 2 + $0 / 2) }
        XCTAssertTrue(ResidentCoverage.Index(Set(children.prefix(3) + grandchildren)).complete(parent, allowAncestors: false))
        XCTAssertTrue(ResidentCoverage.complete(children[0], [parent])); XCTAssertFalse(ResidentCoverage.complete(children[0], [parent], allowAncestors: false))
        XCTAssertTrue(ResidentCoverage.complete(parent, Set(children), allowAncestors: false)); XCTAssertFalse(ResidentCoverage.complete(parent, []))
    }
    func testCachedFallbackFindsTheNearestHeldAncestor() {
        let leaf = TileId(15, 31872, 20810)
        let held: [TileId: String] = [TileId(12, 3984, 2601): "z12", TileId(10, 996, 650): "z10"]
        XCTAssertEqual(CachedFallback.nearest(leaf) { held[$0] }?.1, "z12")
        XCTAssertNil(CachedFallback.nearest(TileId(12, 3984, 2601)) { $0.z > 12 ? "x" : nil })
    }
}

final class BootstrapTests: XCTestCase {
    func testCoarseAssetIsTheFinestBundledAncestorUpToZoom8() {
        let id = TileId(14, 15936, 10403)
        XCTAssertEqual(SourceDemand.coarseAsset(id) { $0 == "8/249/162" || $0 == "6/62/40" }, TileId(8, 249, 162))
        XCTAssertEqual(SourceDemand.coarseAsset(id) { $0 == "6/62/40" }, TileId(6, 62, 40))
        XCTAssertNil(SourceDemand.coarseAsset(id) { _ in false })
    }
    func testTheCoarseSourceLeadsWithoutGrowingTheBudget() {
        let leaf = TileId(14, 15936, 10403), parent = leaf.parent, far = TileId(14, 15900, 10403).parent
        let rows: [(TileId, Int)] = [(leaf, 1), (parent, 0), (TileId(14, 15900, 10403), 2), (far, 9)]
        let coarse = TileId(8, 249, 162)
        let out = SourceDemand.bootstrap(rows, coarse, 4)
        XCTAssertEqual(out.count, 4)
        XCTAssertEqual(out.last?.0, coarse); XCTAssertEqual(out.last?.1, 0)
        XCTAssertFalse(out.contains { $0.0 == far }, "the distant fallback yields its slot")
        XCTAssertEqual(out.first { $0.0 == leaf }?.1, 2)
        // Nothing under the coarse tile: unchanged.
        XCTAssertEqual(SourceDemand.bootstrap(rows, TileId(8, 10, 10), 4).map { $0.0 }, rows.map { $0.0 })
        // Room left: nothing is dropped.
        XCTAssertEqual(SourceDemand.bootstrap(rows, coarse, 8).count, 5)
    }
}
