import XCTest

/// Drives the app in the Simulator and keeps screenshots (exported by the workflow).
final class ScreenshotTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }
    private func keep(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    func testMapStarts() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(20)
        keep("01-map-20s", app)
        sleep(25)
        keep("02-map-45s", app)
        // Gestures: a pan, then a pinch to zoom in.
        let map = app.otherElements["map"]
        map.swipeLeft()
        sleep(8)
        keep("03-after-pan", app)
        map.pinch(withScale: 2.5, velocity: 2)
        sleep(12)
        keep("04-after-zoom", app)
    }
}
