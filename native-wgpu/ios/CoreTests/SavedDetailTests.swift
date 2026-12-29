import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// SavedDetailTest.kt's cases.
final class SavedDetailTests: XCTestCase {
    private func tile(_ lon: Double, _ lat: Double, _ z: Int) -> (Int, Int) {
        let n = Double(1 << z)
        return (Int(floor((lon + 180) / 360 * n)), Int(floor((1 - asinh(tan(lat * .pi / 180)) / .pi) / 2 * n)))
    }
    // Around Arthur's Pass.
    private let box = GeoBounds(171.50, -42.98, 171.62, -42.90)
    private func detail(_ zoom: Int, _ bases: [String], overlays: Bool = true, topo: Bool? = nil, cells: String? = nil) -> SavedDetail {
        SavedDetail(areas: [SavedDetail.area(bounds: box, zoom: zoom, bases: bases, overlays: overlays, topo: topo, cells: cells)].compactMap { $0 })
    }
    func testRegionAtMaximumStandsInForFinerTilesAtOnce() {
        let d = detail(17, ["LINZ"], topo: true)
        let (x, y) = tile(171.56, -42.94, 19)
        XCTAssertEqual(d.standIn(19, x, y, .aerial), TileId(17, x >> 2, y >> 2))
        XCTAssertNil(d.standIn(17, x >> 2, y >> 2, .aerial))
        XCTAssertNil(d.standIn(18, x >> 1, y >> 1, .elevation))
        XCTAssertEqual(d.standIn(19, x, y, .elevation), TileId(18, x >> 1, y >> 1))
        XCTAssertEqual(d.finest(19, x, y, .topo), 17)
        let (ox, oy) = tile(172.5, -43.5, 19)
        XCTAssertNil(d.standIn(19, ox, oy, .aerial))
    }
    func testTheNewMaximumKeepsPhotosTo18AndTheTerrainTheyAreDrawnOn() {
        let d = detail(18, ["LINZ"], topo: true)
        let (x, y) = tile(171.56, -42.94, 19)
        XCTAssertEqual(d.standIn(19, x, y, .aerial), TileId(18, x >> 1, y >> 1))
        XCTAssertEqual(PaintedArea.ELEVATION_ZOOM, DemSampling.terrainSourceZoom(18))
        XCTAssertNil(d.standIn(18, x >> 1, y >> 1, .elevation))
        XCTAssertEqual(d.finest(19, x, y, .topo), 17)
    }
    func testKindsFollowWhatTheDownloadKept() {
        let topo = detail(15, ["TOPO"], overlays: false)
        let (x, y) = tile(171.56, -42.94, 17)
        XCTAssertEqual(topo.standIn(17, x, y, .topo), TileId(15, x >> 2, y >> 2))
        XCTAssertNil(topo.standIn(17, x, y, .aerial))
        XCTAssertNil(topo.standIn(17, x, y, .elevation))
        let aerial = detail(16, ["LINZ"], overlays: false, topo: false)
        XCTAssertEqual(aerial.finest(17, x, y, .topo), -1)
        XCTAssertEqual(aerial.finest(17, x, y, .aerial), 16)
    }
    func testPaintedCellsKeepTheirOwnDetail() {
        let (cx, cy) = tile(171.56, -42.94, PaintedArea.CELL_ZOOM)
        let cells = [PaintedArea.key(cx, cy): 4, PaintedArea.key(cx + 1, cy): 1]
        let d = detail(17, ["LINZ"], cells: PaintedArea.encode(cells))
        XCTAssertEqual(d.finest(19, cx * 8, cy * 8, .aerial), 17)
        XCTAssertEqual(d.finest(19, (cx + 1) * 8, cy * 8, .aerial), 14)
        XCTAssertEqual(d.finest(19, (cx + 1) * 8, cy * 8, .elevation), 15)
        XCTAssertEqual(d.finest(19, (cx + 2) * 8, cy * 8, .aerial), -1)
    }
}
