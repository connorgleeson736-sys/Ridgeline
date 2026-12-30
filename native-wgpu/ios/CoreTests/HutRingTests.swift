import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// The ring round the hut whose page is open.
final class HutRingTests: XCTestCase {
    private func world(_ lon: Double, _ lat: Double) -> VectorTile.Point { MapLayerRules.mercator(Coordinate(lon, lat)) }
    private lazy var page = world(170.0639, -43.7208)
    func testTheRingGoesRoundTheHutTheMapDraws() {
        let drawn = world(170.0645, -43.7210) // about 50 m away
        XCTAssertEqual(TopographyStyle.ringPlace(page, [world(170.09, -43.70), drawn]).x, drawn.x)
        XCTAssertEqual(TopographyStyle.ringPlace(page, [world(170.0670, -43.7208)]).x, page.x) // 250 m: another hut
        XCTAssertEqual(TopographyStyle.ringPlace(page, []).x, page.x)
    }
    func testOnlyThatHutsNameMovesClear() {
        func name(_ p: VectorTile.Point, _ layer: String) -> TopographyStyle.Label {
            var l = TopographyStyle.Label(point: p, text: "Hut", size: 11, color: 0, priority: 1)
            l.key = "\(layer):Hut:\(p.x)"; l.gap = TopographyStyle.HUT_NAME_GAP; return l
        }
        let labels = [name(page, TopographyStyle.HUT_LABELS), name(world(170.09, -43.70), TopographyStyle.HUT_LABELS), name(page, "nz-peaks")]
        XCTAssertEqual(TopographyStyle.clearOfRing(labels, page).map { $0.gap }, [TopographyStyle.HUT_RING_GAP, TopographyStyle.HUT_NAME_GAP, TopographyStyle.HUT_NAME_GAP])
    }
}
