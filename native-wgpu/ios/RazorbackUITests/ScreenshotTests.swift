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
        // The layers panel opens in front of everything; Advanced; a tap outside closes it.
        app.buttons["Map layers"].tap()
        sleep(2)
        keep("05-layers", app)
        app.buttons["Advanced"].tap()
        sleep(1)
        keep("06-layers-advanced", app)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        sleep(2)
        keep("07-layers-closed", app)
        // A tap on the map (a name, hut or line opens its summary sheet).
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        sleep(10)
        keep("08-map-tap", app)
        // The routes menu (the kea): search and saved routes, in front of any bottom bar.
        app.buttons["Razorback Maps — open planner"].tap()
        sleep(2)
        keep("09-routes-menu", app)
        let search = app.textFields["Search places, huts and tracks"]
        if search.waitForExistence(timeout: 5) { search.tap(); search.typeText("Mueller Hut"); sleep(6); keep("10-search", app) }
    }
}
