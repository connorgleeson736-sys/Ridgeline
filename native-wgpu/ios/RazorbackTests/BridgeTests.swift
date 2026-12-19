import XCTest
#if !CORE_IN_TESTS
@testable import Razorback
#endif

/// The Rust renderer is linked and answers (without a drawing surface).
final class BridgeTests: XCTestCase {
    func testPlanningTilesOverAoraki() {
        var out = [UInt8](repeating: 0, count: 512 * 12)
        let n = out.withUnsafeMutableBufferPointer { b in
            rl_plan(1179, 2556, 170.14, -43.6, 11, 0, 60, 1500, 160, 2, 15, 0.1, b.baseAddress, b.count)
        }
        XCTAssertGreaterThan(n, 0)
    }
}
