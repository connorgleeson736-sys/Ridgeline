import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// Taps on the names NZ Topo prints: a level hut name, and a track's word sloping up at 45°.
final class PrintedNamesTests: XCTestCase {
    private let names = PrintedNames("1000\t2000\t100\t20\t0\t1070\t2000\tMueller Hut\n1000\t2100\t100\t20\t-45\t1020\t2120\nbroken\n")
    private func at(_ x: Double, _ y: Double, _ zoom: Double = 14) -> PrintedNames.Name? { names.at(x / 8388608, y / 8388608, zoom, 6) }
    func testANameIsTappedOnItsBox() {
        XCTAssertEqual(at(1045, 2008)?.hut, "Mueller Hut"); XCTAssertEqual(at(1055, 2000)?.hut, "Mueller Hut")
        XCTAssertNil(at(1060, 2000)); XCTAssertNil(at(1000, 2030))
        XCTAssertEqual(at(1000, 2000)!.at.longitude, 1070 / 8388608.0 * 360 - 180, accuracy: 1e-9)
    }
    func testASlopingWordFollowsItsSlope() {
        XCTAssertNotNil(at(1032, 2068)); XCTAssertNil(at(1032, 2068)?.hut); XCTAssertNil(at(1032, 2132))
    }
    func testAFingerReachesFurtherOnTheGroundFromFurtherOut() {
        XCTAssertNil(at(1070, 2000)); XCTAssertNotNil(at(1070, 2000, 12))
    }
}
