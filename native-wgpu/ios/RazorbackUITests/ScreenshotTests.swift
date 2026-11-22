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
        sleep(8)
        keep("01-map", app)
    }
}
