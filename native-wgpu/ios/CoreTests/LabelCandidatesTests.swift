import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// LabelCandidatesTest.kt, ported: when a tilted view's tiles hold more names than the
/// renderer takes, the names near the camera survive the cut at every rotation.
final class LabelCandidatesTests: XCTestCase {
    private let pose = CameraPose(longitude: 171.56, latitude: -42.94, zoom: 12.0, bearing: 0, pitch: 70)
    private var cx: Double { (pose.longitude + 180) / 360 }
    private var cy: Double { CameraMath.mercatorY(pose.latitude) }
    /// One screen (1080 px at 2.75 px per point) in Mercator units at the pose's zoom.
    private var screen: Double { 1080 / 2.75 / (512.0 * pow(2.0, pose.zoom)) }
    private func label(_ key: String, _ dx: Double, _ dy: Double, _ priority: Double = 30) -> TopographyStyle.Label {
        TopographyStyle.Label(point: VectorTile.Point(cx + dx * screen, cy + dy * screen), text: key, size: 12, color: 0, priority: priority, key: key)
    }
    private func candidates(_ labels: [TopographyStyle.Label], _ bearing: Float = 0) -> [TopographyStyle.Label] {
        TopographyStyle.candidates(labels, pose.copy(bearing: bearing), 1080, 2340, 2.75)
    }
    private func fixedOrder(_ l: [TopographyStyle.Label]) -> [TopographyStyle.Label] {
        l.sorted { a, b in let c = javaCompare(a.priority, b.priority); return c != 0 ? c < 0 : a.key.utf16.lexicographicallyPrecedes(b.key.utf16) }
    }

    func testNearNamesSurviveManyDistantOnes() {
        let near = (0..<20).map { label("z-near-\($0)", Double($0 % 5 - 2) * 0.2, Double($0 / 5 - 2) * 0.2) }
        let far = (0..<600).map { label("a-far-\($0)", 4 + Double($0 % 30) * 0.13, -4 - Double($0 / 30) * 0.2) }
        let chosen = candidates(far + near)
        XCTAssertEqual(TopographyStyle.MAX_CANDIDATES, chosen.count)
        XCTAssertTrue(near.allSatisfy { chosen.contains($0) }, "every name near the camera is a candidate")
    }

    func testMoreImportantNamesStillComeFirstWithinReach() {
        let important = (0..<300).map { label("p-\($0)", 1.5 + Double($0 % 20) * 0.02, Double($0 / 20) * 0.05, 10) }
        let minor = (0..<400).map { label("q-\($0)", Double($0 % 20) * 0.02, Double($0 / 20) * 0.05, 50) }
        let chosen = candidates(minor + important)
        XCTAssertTrue(important.allSatisfy { chosen.contains($0) })
        XCTAssertEqual(TopographyStyle.MAX_CANDIDATES - important.count, chosen.filter { minor.contains($0) }.count)
    }

    func testSameCandidatesAtEveryBearing() {
        let labels = (0..<900).map { i -> TopographyStyle.Label in
            let a = Double(i) * 0.37, r = 0.2 + Double(i % 60) * 0.1
            return label("n-\(i)", r * cos(a), r * sin(a), Double(i % 3) * 10)
        }
        let north = candidates(labels, 0)
        for bearing: Float in [37, 90, -135, 180, 271] { XCTAssertEqual(north, candidates(labels, bearing), "bearing \(bearing)") }
    }

    func testUnderTheLimitNothingChanges() {
        let labels = (0..<50).map { label("k-\(49 - $0)", Double($0) * 0.5, 0, Double($0 % 4)) }
        XCTAssertEqual(fixedOrder(labels), candidates(labels + labels.prefix(5)))
    }

    func testKeptInFixedOrderForTheAtlas() {
        let labels = (0..<700).map { label("m-\($0)", Double($0 % 40) * 0.15, Double($0 / 40) * 0.15, Double($0 % 5)) }
        let chosen = candidates(labels)
        XCTAssertEqual(fixedOrder(chosen), chosen)
    }
}
