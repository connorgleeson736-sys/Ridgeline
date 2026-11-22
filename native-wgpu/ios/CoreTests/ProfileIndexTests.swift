import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// ProfileIndexTest.kt: the chart's O(log n) section and grade lookups match the
/// reference NativeGeo implementations exactly, including missing gaps.
final class ProfileIndexTests: XCTestCase {
    func testSectionsAndGradesMatchTheReference() {
        var random = SystemRandomNumberGenerator()
        let p = Coordinate(170.1, -43.6)
        for round in 0..<20 {
            var d = 0.0
            var samples: [NativeGeo.ProfilePoint] = []
            for _ in 0..<(300 + round * 37) {
                let h: Double? = Int.random(in: 0..<40, using: &random) == 0 ? nil : 1000 + Double.random(in: -60...60, using: &random)
                samples.append(NativeGeo.ProfilePoint(point: p, distance: d, height: h)); d += 0.5 + Double.random(in: 0..<8, using: &random)
            }
            let index = ProfileIndex(samples), total = samples.last!.distance
            for k in 0..<400 {
                let a = Double.random(in: 0..<1, using: &random) * total * 1.1 - total * 0.05
                let b = k % 10 == 0 ? samples[Int.random(in: 0..<samples.count, using: &random)].distance : Double.random(in: 0..<1, using: &random) * total
                let expected = NativeGeo.section(samples, a, b), actual = index.section(a, b)
                if let e = expected {
                    let x = try! XCTUnwrap(actual)
                    XCTAssertEqual(e.start, x.start); XCTAssertEqual(e.end, x.end); XCTAssertEqual(e.complete, x.complete)
                    XCTAssertEqual(e.ascent, x.ascent, accuracy: 1e-6); XCTAssertEqual(e.descent, x.descent, accuracy: 1e-6)
                } else { XCTAssertNil(actual) }
                let g = Double.random(in: 0..<1, using: &random) * total
                if let eg = NativeGeo.grade(samples, g) { XCTAssertEqual(eg, index.grade(g)!, accuracy: 1e-9) } else { XCTAssertNil(index.grade(g)) }
            }
        }
    }
}
