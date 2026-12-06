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
        // Offline maps from the drawer: the Paint tab, then the Region tab's page frame.
        if search.exists {
            search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 11)); search.typeText("\n"); sleep(1)
        }
        // The sidebar's Offline maps tab, then its Create new.
        let offlineTab = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Offline maps")).firstMatch
        if offlineTab.waitForExistence(timeout: 5) { offlineTab.tap(); sleep(1); keep("10b-offline-tab", app) }
        let offline = app.buttons["Create a new offline download"]
        if offline.waitForExistence(timeout: 5) {
            offline.tap(); sleep(4)
            keep("11-offline-paint", app)
            // Hold, then drag: a painted stroke, its size estimate in the bar.
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
                .press(forDuration: 0.6, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.45)))
            sleep(4)
            keep("11b-offline-painted", app)
            let region = app.descendants(matching: .any)["Region"].firstMatch
            if region.waitForExistence(timeout: 3) { region.tap(); sleep(6); keep("12-offline-region", app)
                // The element tree with frames, to check the footer's layout.
                let tree = XCTAttachment(string: app.debugDescription); tree.name = "12-tree"; tree.lifetime = .keepAlways; add(tree)
            }
            if app.buttons["Close offline maps"].exists { app.buttons["Close offline maps"].tap(); sleep(2) }
        }
        // Te Araroa from search: the trail's page in the summary sheet.
        let kea = app.buttons["Razorback Maps — open planner"]
        kea.tap(); sleep(2)
        let field = app.textFields["Search places, huts and tracks"]
        if field.waitForExistence(timeout: 5) {
            field.tap(); field.typeText("Te Araroa"); sleep(4)
            // A result row reads as one element: its kind, then the name.
            let trail = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@", "Te Araroa")).firstMatch
            if trail.waitForExistence(timeout: 5) { trail.tap(); sleep(8); keep("13-te-araroa", app) }
            if app.buttons["Close track summary"].exists { app.buttons["Close track summary"].tap(); sleep(2) }
        }
        // A new route: two taps on the map, then the route sheet.
        kea.tap(); sleep(2)
        if field.exists { field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9)); field.typeText("\n"); sleep(1) }
        let routesTab = app.descendants(matching: .any)["Routes"].firstMatch
        if routesTab.waitForExistence(timeout: 3) { routesTab.tap(); sleep(1) }
        let create = app.buttons["＋  Create new"]
        if create.waitForExistence(timeout: 5) {
            create.tap(); sleep(2)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap(); sleep(3)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)).tap(); sleep(10)
            keep("14-route-drawing", app)
        }
    }
}
