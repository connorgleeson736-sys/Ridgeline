import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// DownloadLimitsTest, RamCacheBudgetTest, AutomaticCacheBudgetTest, PlanCadenceTest (the
/// parts that are not Android's transport), TileRetryPolicy and the RAM tile cache.
final class TransportTests: XCTestCase {
    func testDownloadLimits() {
        XCTAssertEqual(DownloadLimits.DEFAULT, DownloadLimits(moving: 15, stationary: 20, background: 2))
        XCTAssertEqual(DownloadLimits(moving: -1, stationary: 500, background: 0).normalized(), DownloadLimits(moving: 1, stationary: 50, background: 1))
        XCTAssertEqual(DownloadLimits.DEFAULT.with(.stationary, 99).stationary, 50)
        XCTAssertEqual(DownloadLimits.DEFAULT.value(.background), 2)
    }
    func testRetriesBackOffAndOnlyTransientFailuresContinue() {
        XCTAssertEqual([1, 2, 3, 4].map(TileRetryPolicy.delayMillis), [1000, 4000, 15000, 15000])
        XCTAssertTrue(TileRetryPolicy.shouldRetry(3, status: 404))
        XCTAssertFalse(TileRetryPolicy.shouldRetry(4, status: 404)); XCTAssertFalse(TileRetryPolicy.shouldRetry(4, status: 400))
        XCTAssertTrue(TileRetryPolicy.shouldRetry(9, status: 429)); XCTAssertTrue(TileRetryPolicy.shouldRetry(9, status: 503))
        XCTAssertTrue(TileRetryPolicy.shouldRetry(9, status: 408)); XCTAssertTrue(TileRetryPolicy.shouldRetry(9, status: nil))
    }
    func testRetainedPartitionsFitOneBudgetAtEverySliderPosition() {
        for mib in 0...1000 {
            let b = RamCacheBudget.split(mib)
            XCTAssertEqual(b.total, Int64(mib) * 1_048_576)
            XCTAssertTrue(b.encoded >= 0 && b.decoded >= 0 && b.prepared >= 0)
        }
        XCTAssertEqual(RamCacheBudget.split(0), RamCacheBudget(encoded: 0, decoded: 0, prepared: 0))
        XCTAssertEqual(RamCacheBudget.split(-1), RamCacheBudget.split(0)); XCTAssertEqual(RamCacheBudget.split(1001), RamCacheBudget.split(1000))
        XCTAssertEqual(RamCacheBudget.recommended(2 << 30), 32); XCTAssertEqual(RamCacheBudget.recommended(4 << 30), 64)
        XCTAssertEqual(RamCacheBudget.recommended(8 << 30), 96); XCTAssertEqual(RamCacheBudget.maximumMiB(4 << 30), 512)
    }
    func testAutomaticCacheBudget() {
        XCTAssertEqual(AutomaticCacheBudget.bytes(0, 64 << 30), 0)
        XCTAssertEqual(AutomaticCacheBudget.bytes(1000, 64 << 30), 1048576000)
        XCTAssertEqual(AutomaticCacheBudget.bytes(1, 64 << 30), 1048576)
        XCTAssertEqual(AutomaticCacheBudget.bytes(-1, Int64.max), 0)
        XCTAssertEqual(AutomaticCacheBudget.bytes(2000, Int64.max), 1048576000)
        XCTAssertEqual(AutomaticCacheBudget.bytes(1000, 800 << 20), 100 << 20)
        XCTAssertEqual(AutomaticCacheBudget.bytes(1000, 0), 4 << 20)
        XCTAssertEqual(AutomaticCacheBudget.bytes(0, 0), 0)
    }
    func testFirstIdleAndReturnDemandAreImmediateWhileMovementRetainsRateLimit() {
        let cadence = PlanCadence(); XCTAssertEqual(cadence.delay(1000), 0)
        cadence.started(1000)
        XCTAssertEqual(cadence.delay(1000), 50); XCTAssertEqual(cadence.delay(1020), 30)
        XCTAssertEqual(cadence.delay(1050), 0); XCTAssertEqual(cadence.delay(8000), 0)
        cadence.started(8000); XCTAssertEqual(cadence.delay(8001), 49)
        let moving = PlanCadence(); var plans = 0
        for now in Int64(0)...1000 where moving.delay(now) == 0 { moving.started(now); plans += 1 }
        XCTAssertEqual(plans, 21) // Inclusive endpoints: exactly one start per 50 ms.
    }
    func testRamTileCacheKeepsTheMostRecentlyUsedWithinItsBytes() {
        let c = ByteLRU<Int>(limit: 30)
        c.put(1, Data(count: 10)); c.put(2, Data(count: 10)); c.put(3, Data(count: 10))
        XCTAssertNotNil(c.get(1))
        c.put(4, Data(count: 10))
        XCTAssertNil(c.get(2)); XCTAssertNotNil(c.get(1)); XCTAssertEqual(c.bytes, 30)
        c.put(1, Data(count: 5)); XCTAssertEqual(c.bytes, 25)
        c.put(9, Data(count: 31)); XCTAssertNil(c.get(9), "larger than the whole cache")
        c.removeAll { $0 >= 3 }; XCTAssertEqual(c.count, 1); XCTAssertEqual(c.bytes, 5)
        c.limit = 0; XCTAssertEqual(c.count, 0)
    }
}
