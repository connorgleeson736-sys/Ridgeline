import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// UploadAdmissionTest.kt.
final class UploadAdmissionTests: XCTestCase {
    typealias K = UploadAdmission.Kind
    func testActualCostLimitsWorkButCheapGeometryCanBatch() {
        let policy = UploadAdmission(), g = K.geometry, i = K.image
        for _ in 0..<10 { policy.uploaded(g, 100_000); policy.uploaded(i, 5_000_000) }
        XCTAssertTrue(policy.allows(g, 300_000, 3, 200000, 66580, policy.allowance(false), 0))
        XCTAssertFalse(policy.allows(i, 300_000, 1, 66580, 262144, policy.allowance(false), 0))
        XCTAssertFalse(policy.allows(i, 0, 0, 0, 262144, 0, 0))
        XCTAssertFalse(policy.allows(i, 0, 0, 0, 262144, 1, 0))
        XCTAssertTrue(policy.allows(i, 0, 0, 0, 262144, 0, 0, urgent: true))
        XCTAssertTrue(policy.allows(i, 0, 0, 0, 262144, 0, 0, starvedIdle: true))
        XCTAssertFalse(policy.allows(g, 0, 0, 0, 66580, 4000000, 2))
        XCTAssertFalse(policy.allows(g, 0, 4, 0, 66580, 4000000, 0))
        XCTAssertFalse(policy.allows(i, 0, 1, 600000, 262144, 4000000, 0))
    }
    func testActiveDisplayRateAndLateCallbacksReduceAllowance() {
        let policy = UploadAdmission(); for _ in 0..<20 { policy.rendered(4_000_000) }
        XCTAssertEqual(policy.allowance(false, 8_333_333, 5_000_000), 0)
        XCTAssertTrue(policy.allowance(false, 8_333_333) < policy.allowance(false, 16_666_667))
    }
    func testRenderPressureReducesNextAllowance() { let p = UploadAdmission(); for _ in 0..<40 { p.rendered(16_000_000) }; XCTAssertEqual(p.allowance(false), 0) }
    func testStationaryFramesKeepIdleAllowanceRegardlessOfRefreshOrRenderCost() {
        let policy = UploadAdmission(); for _ in 0..<40 { policy.rendered(7_000_000) }
        XCTAssertEqual(policy.allowance(false, 8_333_333, 2_000_000), 0)
        XCTAssertEqual(policy.allowance(false, 8_333_333, 2_000_000, stationary: true), UploadAdmission.IDLE_ALLOWANCE)
        XCTAssertEqual(policy.allowance(true, 8_333_333, 2_000_000), policy.allowance(true, 8_333_333, 2_000_000, stationary: true))
    }
    func testStationaryRefinementNoLongerWaitsOnStarvationTimer() {
        func replay(_ stationaryAdmission: Bool) -> Double {
            let policy = UploadAdmission(); let frame: Int64 = 8_333_333; var now: Int64 = 0, remaining = 240, headSince: Int64 = -1
            for _ in 0..<10 { policy.rendered(7_000_000) }
            while remaining > 0 {
                let allowance = policy.allowance(false, frame, 1_000_000, stationary: stationaryAdmission)
                var elapsed: Int64 = 0, count = 0, bytes = 0
                while remaining > 0 {
                    if headSince < 0 { headSince = now }
                    let starved = stationaryAdmission ? true : now - headSince >= 250_000_000
                    if !policy.allows(.image, elapsed, count, bytes, 262144, allowance, 0, urgent: false, starvedIdle: starved) { break }
                    elapsed += 1_200_000; count += 1; bytes += 262144; remaining -= 1; headSince = -1; policy.uploaded(.image, 1_200_000)
                }
                policy.rendered(7_000_000); now += frame
            }
            return 240 / (Double(now) / 1e9)
        }
        XCTAssertTrue(replay(false) < 5); XCTAssertTrue(replay(true) > 200)
    }
    func testMovementMinimumAdmitsTerrainAndOneImageWithinBounds() {
        let p = UploadAdmission(), g = K.geometry, i = K.image, c = K.combined
        for _ in 0..<10 { p.uploaded(g, 400_000); p.uploaded(i, 1_500_000); p.uploaded(c, 2_000_000) }
        XCTAssertFalse(p.allows(g, 0, 0, 0, 66580, 0, 0))
        XCTAssertTrue(p.movementMinimum(g, 0, 0, 0, 66580, 0, 0, 0, 0))
        XCTAssertTrue(p.movementMinimum(g, 400_000, 1, 66580, 66580, 0, 1, 0, 0))
        XCTAssertFalse(p.movementMinimum(g, 800_000, 2, 133160, 66580, 0, 2, 0, 0))
        XCTAssertFalse(p.movementMinimum(g, 1_800_000, 1, 66580, 66580, 0, 1, 0, 0))
        XCTAssertTrue(p.movementMinimum(i, 0, 0, 0, 262144, 0, 0, 0, 0))
        XCTAssertTrue(p.movementMinimum(c, 800_000, 2, 133160, 328724, 0, 2, 0, 0))
        XCTAssertFalse(p.movementMinimum(i, 0, 1, 262144, 262144, 0, 0, 1, 0))
        XCTAssertFalse(p.movementMinimum(g, 0, 0, 0, 66580, 2, 0, 0, 0))
        XCTAssertFalse(p.movementMinimum(i, 0, 4, 0, 262144, 0, 0, 0, 0))
        XCTAssertFalse(p.movementMinimum(i, 0, 1, 600_000, 262144, 0, 1, 0, 0))
    }
    func testExpensiveImageryIsRateLimitedDuringMovement() {
        let p = UploadAdmission(); for _ in 0..<10 { p.uploaded(.image, 6_000_000) }
        XCTAssertTrue(p.movementMinimum(.image, 0, 0, 0, 262144, 0, 0, 0, 1_000_000_000))
        p.movementUploaded(.image, 1_000_000_000)
        XCTAssertFalse(p.movementMinimum(.image, 0, 0, 0, 262144, 0, 0, 0, 1_050_000_000))
        XCTAssertTrue(p.movementMinimum(.image, 0, 0, 0, 262144, 0, 0, 0, 1_100_000_000))
    }
    func testRefinementContinuesDuringAGesture() {
        let p = UploadAdmission(), g = K.geometry, i = K.image
        for _ in 0..<10 { p.rendered(7_000_000); p.uploaded(g, 400_000); p.uploaded(i, 1_500_000) }
        var queue = (0..<300).map { $0 % 2 == 0 ? g : i }, frames = 0, now: Int64 = 0
        while !queue.isEmpty && frames < 120 {
            let allowance = p.allowance(true, 8_333_333, 1_000_000)
            var elapsed: Int64 = 0, count = 0, bytes = 0, geometry = 0, images = 0
            while let kind = queue.first {
                let size = kind == g ? 66580 : 262144
                let minimum = p.movementMinimum(kind, elapsed, count, bytes, size, 0, geometry, images, now)
                if !minimum && !p.allows(kind, elapsed, count, bytes, size, allowance, 0) { break }
                queue.removeFirst(); let cost: Int64 = kind == g ? 400_000 : 1_500_000
                elapsed += cost; count += 1; bytes += size; if kind == g { geometry += 1 } else { images += 1 }
                p.uploaded(kind, cost); if minimum { p.movementUploaded(kind, now) }
            }
            frames += 1; now += 8_333_333
        }
        XCTAssertEqual(p.allowance(true, 8_333_333, 1_000_000), 0)
        XCTAssertEqual(300 - queue.count, 240)
        XCTAssertFalse(p.allows(g, 0, 0, 0, 66580, p.allowance(true, 8_333_333, 1_000_000), 0))
    }
}
