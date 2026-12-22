import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// TopoLayersTest.kt, ported; and MapSettings' state rules.
final class TopoLayersTests: XCTestCase {
    func testLINZsOwnSwitchIsTheDefault() {
        for d in [1.0, 2.0, 2.625, 3.5] {
            XCTAssertEqual(TopoLayers.TOPO250, TopoLayers.layer(12, .nan, d)); XCTAssertEqual(TopoLayers.TOPO50, TopoLayers.layer(13, .nan, d))
        }
        XCTAssertEqual(11.5, TopoLayers.defaultSwitch(1.0), accuracy: 1e-6)
        XCTAssertEqual(10.5, TopoLayers.defaultSwitch(2.0), accuracy: 1e-6)
    }
    func testAChosenSwitchMovesItByMapZoom() {
        XCTAssertEqual(11, TopoLayers.firstTopo50(9, 2.0))
        XCTAssertEqual(TopoLayers.TOPO250, TopoLayers.layer(10, 9, 2.0)); XCTAssertEqual(TopoLayers.TOPO50, TopoLayers.layer(11, 9, 2.0))
        XCTAssertEqual(TopoLayers.TOPO250, TopoLayers.layer(15, 14.5, 1.0)); XCTAssertEqual(TopoLayers.TOPO50, TopoLayers.layer(16, 14.5, 1.0))
    }
    func testSettingsStateEqualityTreatsTheUnsetSwitchAsEqual() {
        XCTAssertEqual(MapSettings.State(), MapSettings.State())
        let suite = "test-\(UUID().uuidString)"
        let settings = MapSettings(defaults: UserDefaults(suiteName: suite))
        var changes = 0
        settings.onChange = { _, _ in changes += 1 }
        settings.change { $0 }
        XCTAssertEqual(0, changes, "no change, no callback")
        settings.change { var s = $0; s.base = .TOPO; return s }
        XCTAssertEqual(1, changes)
        XCTAssertFalse(settings.state.threeD, "NZ Topo is flat")
        XCTAssertEqual(.LINZ, settings.state.lastPhoto)
        let reread = MapSettings(defaults: UserDefaults(suiteName: suite))
        XCTAssertEqual(settings.state, reread.state, "saved and read back")
        settings.change { var s = $0; s.base = .LINZ; return s }
        XCTAssertTrue(settings.state.threeD, "the aerial map always has its terrain")
        settings.flat(true)
        XCTAssertFalse(settings.state.threeD, "flat while the Region page is open")
        settings.change { var s = $0; s.base = .TOPO; return s }; settings.change { var s = $0; s.base = .LINZ; return s }
        XCTAssertFalse(settings.state.threeD, "whatever map is chosen there")
        XCTAssertTrue(MapSettings(defaults: UserDefaults(suiteName: suite)).state.threeD, "closed there, the app opens in 3D")
        settings.flat(false)
        XCTAssertTrue(settings.state.threeD)
    }
}
