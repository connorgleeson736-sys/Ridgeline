import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

final class PaintMapsTests: XCTestCase {
    typealias Base = MapSettings.Base
    private let both: [Base] = [.LINZ, .TOPO], aerial: [Base] = [.LINZ], topo: [Base] = [.TOPO]
    func testFollowsTheMapOnShowUntilPicked() {
        XCTAssertEqual(PaintMaps.following(.TOPO, true), topo)
        XCTAssertEqual(PaintMaps.following(.LINZ, true), both)
        XCTAssertEqual(PaintMaps.following(.LINZ, false), aerial)
        XCTAssertEqual(PaintMaps.of(.SATELLITE, true), both)
    }
    func testTheMapSwitchesToWhatWasPicked() {
        // NZ Topo only: the aerial map goes. The aerial ticked again: it comes back.
        XCTAssertEqual(PaintMaps.show(.LINZ, both, topo), .TOPO)
        XCTAssertEqual(PaintMaps.show(.TOPO, topo, both), .LINZ)
        // Both ticked already: the map on show stays, either way.
        XCTAssertEqual(PaintMaps.show(.TOPO, both, both), .TOPO)
        XCTAssertEqual(PaintMaps.show(.LINZ, both, both), .LINZ)
        XCTAssertEqual(PaintMaps.show(.TOPO, both, aerial), .LINZ)
    }
    func testTheMapOnShowIsAlwaysSaved() {
        XCTAssertEqual(PaintMaps.with(topo, .LINZ), both)
        XCTAssertEqual(PaintMaps.with(aerial, .TOPO), both)
        XCTAssertEqual(PaintMaps.with(topo, .TOPO), topo)
        XCTAssertEqual(PaintMaps.with(aerial, .SATELLITE), aerial)
    }
    func testNamesAndDrafts() {
        XCTAssertEqual(PaintMaps.name(both), "Aerial + Topo")
        XCTAssertEqual(PaintMaps.name(topo), "NZ Topo")
        XCTAssertEqual(PaintMaps.name(aerial), "Aerial")
        for m in [both, aerial, topo] { XCTAssertEqual(PaintMaps.decode(PaintMaps.encode(m)), m) }
        // Drafts saved before the choice have none.
        XCTAssertNil(PaintMaps.decode(nil)); XCTAssertNil(PaintMaps.decode("")); XCTAssertNil(PaintMaps.decode("x"))
    }
}
