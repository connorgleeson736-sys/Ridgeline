import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// DataSaverTest, ported: when mobile data is spared, and which downloads ask first.
final class DataSaverTests: XCTestCase {
    func testSavesOnMobileDataAndInLowDataMode() {
        XCTAssertTrue(DataSaver.saving(on: true, system: false, metered: true)); XCTAssertTrue(DataSaver.saving(on: false, system: true, metered: true))
        XCTAssertFalse(DataSaver.saving(on: true, system: false, metered: false)); XCTAssertFalse(DataSaver.saving(on: false, system: false, metered: true))
    }
    func testLargeDownloadsAskOnMobileData() {
        XCTAssertTrue(DataSaver.holds(metered: true, choice: nil, leftMib: 300)); XCTAssertFalse(DataSaver.holds(metered: true, choice: nil, leftMib: 10))
        XCTAssertFalse(DataSaver.holds(metered: false, choice: nil, leftMib: 300)); XCTAssertFalse(DataSaver.holds(metered: true, choice: .now, leftMib: 300))
        XCTAssertTrue(DataSaver.holds(metered: true, choice: .wifi, leftMib: 1)); XCTAssertFalse(DataSaver.holds(metered: false, choice: .wifi, leftMib: 300))
    }
    func testOnlyTilesAreUsedPastTheirDate() {
        XCTAssertTrue(DataSaver.tile("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/1/1.webp?api=x"))
        XCTAssertFalse(DataSaver.tile("https://www.doc.govt.nz/api/alerts/guid/x")); XCTAssertFalse(DataSaver.tile("https://api.open-meteo.com/v1/forecast"))
    }
}
