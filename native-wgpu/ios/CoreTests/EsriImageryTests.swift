import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

final class EsriImageryTests: XCTestCase {
    private let tile = "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/16/300/700"
    func testKeyedOnlyForImageryWithAKey() {
        XCTAssertEqual(EsriImagery.network(tile, key: "AAPTk-1_x.y"), "https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/16/300/700?token=AAPTk-1_x.y")
        XCTAssertEqual(EsriImagery.network(tile, key: ""), tile)
        for u in ["https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/2/3.webp?api=k", "https://services1.arcgis.com/x/ArcGIS/rest/services/DOC/FeatureServer/0/query"] {
            XCTAssertEqual(EsriImagery.network(u, key: "k"), u)
        }
    }
    func testRefererOnlyWhenKeyed() {
        XCTAssertTrue(EsriImagery.keyed(tile, key: "k")); XCTAssertFalse(EsriImagery.keyed(tile, key: ""))
        XCTAssertFalse(EsriImagery.keyed("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/2/3.webp", key: "k"))
    }
    func testCleansStrayCharacters() { XCTAssertEqual(EsriImagery.clean(" AAPTk-1_x.y\n\""), "AAPTk-1_x.y") }
}
