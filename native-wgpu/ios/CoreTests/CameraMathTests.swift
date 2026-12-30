import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// CameraMathTest.kt, ported.
final class CameraMathTests: XCTestCase {
    func testLevelCameraAndRotatedCameraUseCorrectScreenAxes() {
        let p = CameraMath.offset(320, 640, 0, 0, 180.0, 300.0)!; XCTAssertEqual(20.0, p.0, accuracy: 1e-9); XCTAssertEqual(20.0, p.1, accuracy: 1e-9)
        let q = CameraMath.offset(320, 640, 90, 0, 180.0, 300.0)!; XCTAssertEqual(20.0, q.0, accuracy: 1e-9); XCTAssertEqual(-20.0, q.1, accuracy: 1e-9)
    }
    func testPitchedCameraCenterStaysAtOriginAndHorizonIsNotAnInfinitePan() {
        for pitch: Float in [0, 45, 58, 80] { let p = CameraMath.offset(320, 640, -24, pitch, 160.0, 320.0)!; XCTAssertEqual(0.0, p.0, accuracy: 1e-8); XCTAssertEqual(0.0, p.1, accuracy: 1e-8) }
        XCTAssertNil(CameraMath.offset(320, 640, 0, 85, 160.0, 0.0))
    }
    func testDragMovesTheCameraOppositeTheFingerAndKeepsTheGrabbedTerrain() {
        for bearing: Float in [0, -24, 90, 175] { for pitch: Float in [0, 45, 58, 75] { for scale in [1.0, 3.0] {
            let pose = CameraPose(bearing: bearing, pitch: pitch)
            let width = Int(320 * scale), height = Int(640 * scale)
            let anchor = CameraMath.anchor(pose, width, height, scale, 150 * scale, 350 * scale, Double(pose.elevation) + 200.0)!
            let moved = CameraMath.anchored(pose, anchor, width, height, scale, 195 * scale, 400 * scale)!
            let after = CameraMath.anchor(moved, width, height, scale, 195 * scale, 400 * scale, anchor.elevation)!
            XCTAssertEqual(anchor.mx, after.mx, accuracy: 1e-11); XCTAssertEqual(anchor.my, after.my, accuracy: 1e-11)
            if bearing == 0 { XCTAssertTrue(moved.longitude < pose.longitude); XCTAssertTrue(moved.latitude > pose.latitude) }
            let pinch = moved.copy(zoom: moved.zoom + 0.7, bearing: bearing + 12, pitch: min(pitch, 65))
            let zoomed = CameraMath.anchored(pinch, anchor, width, height, scale, 180 * scale, 370 * scale)!
            let projected = CameraMath.anchor(zoomed, width, height, scale, 180 * scale, 370 * scale, anchor.elevation)!
            XCTAssertEqual(anchor.mx, projected.mx, accuracy: 1e-11); XCTAssertEqual(anchor.my, projected.my, accuracy: 1e-11)
        } } }
    }
    func testChangingGroundPivotRetainsPhysicalEyeAndPitch() {
        for pitch: Float in [0, 45, 58, 80] {
            let pose = CameraPose(zoom: 15.0, pitch: pitch, elevation: 3000)
            let before = CameraMath.eye(pose, 1280, 2.0)
            let afterPose = CameraMath.recenter(pose, 1280, 2.0, 2900.0)!
            let after = CameraMath.eye(afterPose, 1280, 2.0)
            XCTAssertEqual(before.mx, after.mx, accuracy: 1e-10); XCTAssertEqual(before.my, after.my, accuracy: 1e-10)
            XCTAssertEqual(before.altitude, after.altitude, accuracy: 0.001); XCTAssertEqual(pose.pitch, afterPose.pitch)
        }
    }
    func testTiltAboutMapCenterDoesNotPanWithFingerCentroid() {
        let pose = CameraPose(); let anchor = CameraMath.anchor(pose, 320, 640, 1.0, 160.0, 320.0)!
        let tilted = CameraMath.anchored(pose.copy(pitch: 70), anchor, 320, 640, 1.0, 160.0, 320.0)!
        XCTAssertEqual(pose.longitude, tilted.longitude, accuracy: 1e-10); XCTAssertEqual(pose.latitude, tilted.latitude, accuracy: 1e-10)
    }
    func testARaisedCentreOfPerspectiveMovesThePictureUpOnly() {
        defer { CameraMath.shift = 0.0 }
        let plain = CameraMath.offset(400, 800, 20, 50, 130.0, 500.0)!
        CameraMath.shift = 0.5
        // The camera's centre now appears a quarter of the height higher.
        let centre = CameraMath.offset(400, 800, 20, 50, 200.0, 200.0)!
        XCTAssertEqual(0.0, centre.0, accuracy: 1e-9); XCTAssertEqual(0.0, centre.1, accuracy: 1e-9)
        // Any point: the ground under it is what was 200 px lower before.
        let moved = CameraMath.offset(400, 800, 20, 50, 130.0, 300.0)!
        XCTAssertEqual(plain.0, moved.0, accuracy: 1e-9); XCTAssertEqual(plain.1, moved.1, accuracy: 1e-9)
    }
    func testAPlaceTheMapWasSentToStaysInTheMiddleAsItsGroundLoads() {
        let hut = CameraPose().copy(longitude: 170.0, latitude: -43.7, zoom: 15.0, pitch: 45, elevation: 0)
        let held = CameraMath.settled(hut, 170.0, -43.7, 1811)
        XCTAssertEqual(held, hut.copy(elevation: 1811))
        // Moved since, or no ground yet: left alone.
        XCTAssertNil(CameraMath.settled(hut.copy(longitude: 170.001), 170.0, -43.7, 1811))
        XCTAssertNil(CameraMath.settled(hut, 170.0, -43.7, .nan))
    }
    func testHowFarATappedHutIsFromTheMiddle() {
        let pose = CameraPose().copy(longitude: 170.0, latitude: -43.7, zoom: 14.0, pitch: 45, elevation: 900)
        XCTAssertEqual(0.0, CameraMath.apart(pose, 170.0, -43.7), accuracy: 1e-9)
        // 100 points east, then 100 points north, at this zoom.
        let world = 512 * pow(2.0, 14.0)
        XCTAssertEqual(100.0, CameraMath.apart(pose, 170.0 + 100 / world * 360, -43.7), accuracy: 1e-6)
        XCTAssertEqual(100.0, CameraMath.apart(pose, 170.0, CameraMath.latitude(CameraMath.mercatorY(-43.7) - 100 / world)), accuracy: 1e-6)
        XCTAssertLessThan(CameraMath.apart(pose, 170.0 + 8 / world * 360, -43.7), CameraMath.CENTRED)
    }
}
