import CoreLocation
import XCTest

/// Drives the app in the Simulator and keeps screenshots (exported by the workflow).
final class ScreenshotTests: XCTestCase {
    override func setUp() { continueAfterFailure = false; executionTimeAllowance = 420 }
    private func keep(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    /// The press-and-hold tip, shown at once by the launch argument "-tip press".
    func testTips() {
        let app = XCUIApplication()
        app.launchArguments += ["-tip", "press"]
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(20)
        keep("40-press-tip", app)
    }
    /// The paywall with sample prices, shown by the launch argument "-paywall preview"; then
    /// the monthly plan picked (the terms below change without moving the page).
    func testPaywall() {
        let app = XCUIApplication()
        app.launchArguments += ["-paywall", "preview"]
        app.launch()
        XCTAssertTrue(app.buttons["Start 7-day free trial"].waitForExistence(timeout: 20))
        sleep(2)
        keep("50-paywall", app)
        let restore = app.buttons["Restore purchase"].frame
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Monthly,'")).firstMatch.tap()
        sleep(1)
        keep("51-paywall-monthly", app)
        XCTAssertEqual(app.buttons["Restore purchase"].frame, restore)
        // Every button: the plan's button, the other plan, Restore, then the two links (Safari).
        app.buttons["Start 7-day free trial"].tap()
        XCTAssertTrue(app.staticTexts["Preview: Monthly purchase"].waitForExistence(timeout: 5))
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Yearly,'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Start 7-day free trial"].waitForExistence(timeout: 5))
        app.buttons["Start 7-day free trial"].tap()
        XCTAssertTrue(app.staticTexts["Preview: Yearly purchase"].waitForExistence(timeout: 5))
        app.buttons["Restore purchase"].tap()
        XCTAssertTrue(app.staticTexts["Preview: restore"].waitForExistence(timeout: 5))
        for link in ["Terms of Use", "Privacy"] {
            app.buttons[link].tap()
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 45), "\(link) didn't open Safari")
            app.activate()
            XCTAssertTrue(app.buttons["Restore purchase"].waitForExistence(timeout: 10))
        }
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
        // The compass: north up, straight down, tilted again.
        let compass = element(app, "BEGINSWITH", "Compass")
        for shot in ["04b-compass-north", "04c-compass-down", "04d-compass-tilted"] { compass.tap(); sleep(4); keep(shot, app) }
        // The layers panel opens in front of everything; Advanced; a tap outside closes it.
        app.buttons["Map layers"].tap()
        sleep(2)
        keep("05-layers", app)
        app.buttons["Advanced"].tap()
        sleep(1)
        keep("06-layers-advanced", app)
        // Further down: Power saving and Save mobile data.
        let from = map.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.62))
        from.press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.2)))
        sleep(1)
        keep("06b-layers-saving", app)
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
        let createNew = app.buttons["＋  Create new"]; if createNew.waitForExistence(timeout: 3) { createNew.tap(); sleep(1) }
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
            if region.waitForExistence(timeout: 3) { region.tap(); sleep(6); keep("12-offline-region", app) }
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
            keep("13b-create-new", app)
            let route = app.buttons["Route"]; if route.waitForExistence(timeout: 3) { route.tap(); sleep(2) }
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap(); sleep(3)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)).tap(); sleep(10)
            keep("14-route-drawing", app)
        }
    }
    /// Track gradient on an opened track (graph, map line and key), hut and bivouac symbols on
    /// the aerial map, and NZ Topo's printed tracks tapped.
    func testGradient() {
        let app = XCUIApplication()
        app.launch()
        let map = app.otherElements["map"]
        XCTAssertTrue(map.waitForExistence(timeout: 20)); sleep(5)
        func layers(_ rows: [String], _ shot: String? = nil) {
            app.buttons["Map layers"].tap(); sleep(2)
            for r in rows { let e = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", r)).firstMatch; if e.waitForExistence(timeout: 3) { e.tap(); sleep(1) } }
            if let s = shot { keep(s, app) }
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap(); sleep(2)
        }
        func open(_ name: String) {
            app.buttons["Razorback Maps — open planner"].tap(); sleep(2)
            let field = app.textFields["Search places, huts and tracks"]
            guard field.waitForExistence(timeout: 5) else { return }
            field.tap()
            if let old = field.value as? String, !old.hasPrefix("Search") { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
            field.typeText(name); sleep(5)
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH 'Search'", name)).firstMatch
            if row.waitForExistence(timeout: 5) { row.tap() }
        }
        let close = app.buttons["Close track summary"]
        layers(["Track gradient"], "80-gradient-layers")
        open("Hooker Valley Track"); sleep(35); keep("81-gradient-track", app)
        let grip = element(app, "BEGINSWITH", "Expand track summary")
        if grip.exists { grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))); sleep(3); keep("82-gradient-graph", app) }
        if close.exists { close.tap(); sleep(2) }
        open("Mueller Hut"); sleep(25); keep("83a-hut-ring", app); if close.exists { close.tap(); sleep(10) }
        keep("83-hut-symbols", app)
        // The hut dragged low and left, then tapped: it slides to the middle above its page.
        let low = map.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.68))
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(6); keep("83d-hut-low", app); low.tap(); sleep(8); keep("83e-hut-slid-to-middle", app)
        if close.exists { close.tap(); sleep(3) }
        layers(["NZ Topo · 2D"]); sleep(12)
        // The hut's place is in the middle: its printed square, tapped.
        open("Liverpool Hut"); sleep(12); keep("83b-topo-hut-ring", app); if close.exists { close.tap(); sleep(3) }
        // Its printed name, left of the square and well outside its reach.
        names: for y in [0.5, 0.49, 0.48, 0.51] { for x in [0.36, 0.32, 0.28, 0.24] {
            map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            if close.waitForExistence(timeout: 1.5) { break names }
        } }
        XCTAssertTrue(close.exists, "a printed name opened its hut")
        sleep(8); keep("83c-topo-name-tapped", app)
        if close.exists { close.tap(); sleep(2) }
        rows: for y in [0.35, 0.45, 0.55] { for x in stride(from: 0.1, to: 0.95, by: 0.05) {
            map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            if close.waitForExistence(timeout: 1.5) { break rows }
        } }
        XCTAssertTrue(close.exists, "a printed track or hut opened")
        sleep(12); keep("84-topo-tapped", app)
        // A track on NZ Topo, right of the hut: its own page, not the hut's.
        if close.exists { close.tap(); sleep(3) }
        var track = false
        lines: for y in [0.5, 0.46, 0.54, 0.42] { for x in stride(from: 0.62, to: 0.8, by: 0.03) {
            map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            guard close.waitForExistence(timeout: 1.5) else { continue }
            if !app.staticTexts["Liverpool Hut"].exists { track = true; break lines }
            close.tap(); sleep(2)
        } }
        XCTAssertTrue(track, "a printed track opened"); sleep(12); keep("85-topo-track-tapped", app)
    }
    /// More pages, on a fresh launch: the route sheet and its chart (A and B), the Region page's
    /// pickers, size card, keyboard and a started download, a hut, then the same in dark.
    func testMorePages() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(20)
        let map = app.otherElements["map"]
        let kea = app.buttons["Razorback Maps — open planner"]
        let field = app.textFields["Search places, huts and tracks"]
        kea.tap(); sleep(2)
        let routesTab = app.descendants(matching: .any)["Routes"].firstMatch
        if routesTab.waitForExistence(timeout: 3) { routesTab.tap(); sleep(1) }
        let create = app.buttons["＋  Create new"]
        if create.waitForExistence(timeout: 5) {
            create.tap(); sleep(2)
            let route = app.buttons["Route"]; if route.waitForExistence(timeout: 3) { route.tap(); sleep(2) }
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap(); sleep(3)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)).tap(); sleep(10)
            // The route sheet expanded, its elevation chart: a dragged section (A and B on the
            // map), then a tap that clears it (A and B must go).
            let grip = element(app, "CONTAINS", "Resize route panel")
            if grip.waitForExistence(timeout: 3) { grip.tap(); sleep(3); keep("15-route-expanded", app) }
            let chart = element(app, "BEGINSWITH", "Route elevation profile")
            if chart.waitForExistence(timeout: 3) {
                chart.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
                sleep(3); keep("16-chart-section", app)
                // Zoomed in on the graph, the section stays.
                chart.pinch(withScale: 1.8, velocity: 1.5); sleep(2); keep("16b-chart-section-zoomed", app)
                chart.pinch(withScale: 0.4, velocity: -1.5); sleep(2); keep("16c-chart-section-back", app)
                chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(3)
                keep("17-chart-cleared", app)
            }
            if app.buttons["Close route"].exists { app.buttons["Close route"].tap(); sleep(2) }
        }
        // The Region page's pickers, its size card, the keyboard on its name, and a download started.
        if openOffline(app) {
            let region = app.descendants(matching: .any)["Region"].firstMatch
            if region.waitForExistence(timeout: 3) { region.tap(); sleep(4) }
            for (row, shot) in [("Maps", "18-region-maps"), ("Page", "19-region-page"), ("Detail", "20-region-detail")] {
                let b = app.buttons[row]
                if b.waitForExistence(timeout: 3) { b.tap(); sleep(2); keep(shot, app); cancel(app) }
            }
            let size = element(app, "BEGINSWITH", "About")
            if size.waitForExistence(timeout: 3) {
                size.tap(); sleep(2); keep("21-region-info", app)
                map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap(); sleep(1)
            }
            let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Region name")).firstMatch
            if name.waitForExistence(timeout: 3) { name.tap(); sleep(2); keep("22-region-keyboard", app); name.typeText("\n"); sleep(1) }
            let download = app.buttons["Download"]
            if download.waitForExistence(timeout: 3) {
                download.tap(); sleep(8); keep("23-region-downloading", app)
                let stop = app.buttons["Stop the download"]
                if stop.exists { stop.tap(); sleep(3) }
                keep("24-region-stopped", app)
            }
            if app.buttons["Close offline maps"].exists { app.buttons["Close offline maps"].tap(); sleep(2) }
        }
        // A hut from search: its page.
        kea.tap(); sleep(2)
        if field.waitForExistence(timeout: 5) {
            field.tap(); field.typeText("Mueller Hut"); sleep(5)
            let hut = element(app, "ENDSWITH", "Mueller Hut")
            if hut.waitForExistence(timeout: 5) { hut.tap(); sleep(8); keep("25-hut", app) }
            if app.buttons["Close track summary"].exists { app.buttons["Close track summary"].tap(); sleep(2) }
            if app.buttons["Close saved routes"].exists { app.buttons["Close saved routes"].tap(); sleep(1) }
        }
        // Dark: Layers > Advanced > Dark, then the main pages again.
        app.buttons["Map layers"].tap(); sleep(2)
        if !app.buttons["Theme: Dark"].exists, app.buttons["Advanced"].exists { app.buttons["Advanced"].tap(); sleep(1) }
        if app.buttons["Theme: Dark"].waitForExistence(timeout: 3) {
            app.buttons["Theme: Dark"].tap(); sleep(3)
            keep("26-dark-layers", app)
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap(); sleep(8)
            keep("27-dark-map", app)
            kea.tap(); sleep(2); keep("28-dark-menu", app)
            if app.buttons["Close saved routes"].exists { app.buttons["Close saved routes"].tap(); sleep(1) }
            if openOffline(app) {
                keep("29-dark-paint", app)
                let region = app.descendants(matching: .any)["Region"].firstMatch
                if region.waitForExistence(timeout: 3) { region.tap(); sleep(4); keep("30-dark-region", app) }
                if app.buttons["Close offline maps"].exists { app.buttons["Close offline maps"].tap(); sleep(2) }
            }
        }
    }
    /// Field tools on a fresh launch: the point card (press and hold), a waypoint saved and its
    /// card, the ruler over three points, slope shading and the avalanche layer, the waypoints
    /// in the routes menu, then a recording (location allowed) and its bar.
    func testFieldTools() {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Location") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(25)
        let map = app.otherElements["map"]
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).press(forDuration: 1.4)
        sleep(4)
        keep("31-point-card", app)
        let add = app.buttons["Add waypoint"]
        if add.waitForExistence(timeout: 3) {
            add.tap(); sleep(2)
            let name = app.textFields["Waypoint name"]
            if name.waitForExistence(timeout: 3) { name.tap(); name.typeText("Camp spot"); sleep(1) }
            keep("32-waypoint-editor", app)
            let water = app.descendants(matching: .any)["Water"].firstMatch
            if water.exists { water.tap() }
            if app.buttons["Save"].exists { app.buttons["Save"].tap(); sleep(3) }
            keep("33-waypoint-card", app)
            if app.buttons["Close"].exists { app.buttons["Close"].tap(); sleep(1) }
        }
        // Measure and Record are in the kea menu's Create new list.
        app.buttons["Razorback Maps — open planner"].tap(); sleep(2)
        openCreate(app)
        let ruler = app.buttons["Measure distance and bearing"]
        if ruler.waitForExistence(timeout: 3) {
            ruler.tap(); sleep(1)
            for (dx, dy) in [(0.3, 0.3), (0.6, 0.38), (0.55, 0.6)] { map.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap(); sleep(2) }
            sleep(4)
            keep("34-ruler", app)
            if app.buttons["Close"].exists { app.buttons["Close"].tap(); sleep(1) }
        }
        // The layers panel.
        app.buttons["Map layers"].tap(); sleep(2)
        keep("35-layers", app)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap(); sleep(2)
        // The waypoint in the routes menu.
        let kea = app.buttons["Razorback Maps — open planner"]
        kea.tap(); sleep(2)
        let routesTab = app.descendants(matching: .any)["Routes"].firstMatch
        if routesTab.waitForExistence(timeout: 3) { routesTab.tap(); sleep(1) }
        keep("37-menu-waypoints", app)
        if app.buttons["Close saved routes"].exists { app.buttons["Close saved routes"].tap(); sleep(1) }
        // A recording: location allowed, the recording bar.
        kea.tap(); sleep(2)
        openCreate(app)
        let record = app.buttons["Record a GPS track"]
        if record.waitForExistence(timeout: 3) {
            record.tap(); sleep(3)
            app.tap()  // lets the interruption monitor answer the location prompt
            sleep(8)
            keep("38-recording", app)
            if app.buttons["Close"].exists { app.buttons["Close"].tap(); sleep(2) }
            keep("38b-recording-chip", app)
            let chip = element(app, "BEGINSWITH", "Recording")
            if chip.waitForExistence(timeout: 3) { chip.tap(); sleep(2) }
            let stop = app.buttons["Stop & save"]
            if stop.waitForExistence(timeout: 3) {
                stop.tap(); sleep(2); keep("39-recording-save", app)
                if app.buttons["Discard"].exists { app.buttons["Discard"].tap(); sleep(1); if app.buttons["Discard"].exists { app.buttons["Discard"].tap(); sleep(1) } }
            }
        }
    }
    /// A recorded walk (the Simulator's location moving, climbing): its bar, pulled up for the
    /// graph so far, Discard's question, then saved, with its graph, times and heights.
    func testRecording() {
        executionTimeAllowance = 780
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Location") { alert in
            for name in ["Allow While Using App", "Allow Once", "OK"] where alert.buttons[name].exists { alert.buttons[name].tap(); return true }
            return false
        }
        func stand(_ i: Int) {
            let t = Double(i)
            let latitude: Double = -43.72 - t * 0.00035 + 0.0004 * cos(t / 3), longitude: Double = 170.10 + t * 0.00055 + 0.0006 * sin(t / 2.5)
            let height: Double = 900 + 90 * sin(t / 7) + t * 5
            let at = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            if #available(iOS 16.4, *) { XCUIDevice.shared.location = XCUILocation(location: CLLocation(coordinate: at, altitude: height, horizontalAccuracy: 5, verticalAccuracy: 4, timestamp: Date())) }
        }
        stand(0)
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(12)
        app.buttons["Razorback Maps — open planner"].tap(); sleep(2)
        openCreate(app)
        let record = app.buttons["Record a GPS track"]
        XCTAssertTrue(record.waitForExistence(timeout: 5)); record.tap(); sleep(3)
        app.tap()
        let discard = app.buttons["Discard recording"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10))
        // The map on the walk, so its line shows.
        for name in ["Show my location", "Centre on my location"] where element(app, "BEGINSWITH", name).exists { element(app, "BEGINSWITH", name).tap(); sleep(5) }
        for i in 0..<24 { stand(i); sleep(i % 8 < 4 ? 2 : 4) }
        keep("60-recording-bar", app)
        XCTAssertTrue(element(app, "BEGINSWITH", "Following my location").exists, "Find me stopped following without the map being moved")
        lockScreenCard(app, ["60a-card-island", "60c-card-island-open", "60b-card-lock-screen"], pausing: true)
        if #available(iOS 17.0, *) {
            let resume = app.buttons["Resume"].firstMatch
            XCTAssertTrue(resume.waitForExistence(timeout: 5), "The card's Pause did not pause the recording"); if resume.exists { resume.tap(); sleep(1) }
        }
        let bar = discard.frame, full = app.frame
        func place(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: full.width * x, dy: y)) }
        // From the bar's figures, 80 pt above its buttons, up.
        place(0.4, bar.minY - 75).press(forDuration: 0.05, thenDragTo: place(0.4, bar.minY - 260)); sleep(2)
        keep("61-recording-graph", app)
        place(0.62, bar.minY - 90).tap(); sleep(1)
        keep("62-recording-graph-touched", app)
        place(0.4, bar.minY - 262).press(forDuration: 0.05, thenDragTo: place(0.4, bar.minY - 90)); sleep(2)
        keep("63-recording-graph-closed", app)
        discard.tap(); sleep(1)
        keep("64-recording-discard", app)
        app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        app.buttons["Stop & save"].tap(); sleep(2)
        app.buttons["Save"].firstMatch.tap(); sleep(6)
        keep("65-recording-saved", app)
        let grip = element(app, "CONTAINS", "Resize route panel")
        if grip.waitForExistence(timeout: 3) { grip.tap() }
        sleep(4)
        keep("66-saved-graph", app)
        let chart = element(app, "BEGINSWITH", "Route elevation profile")
        if chart.waitForExistence(timeout: 3) { chart.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap(); sleep(2); keep("67-saved-graph-touched", app) }
        for (name, shot) in [("Speed", "67b-saved-speed"), ("Gradient", "67c-saved-gradient")] {
            let b = app.buttons[name].firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 3)); b.tap(); sleep(2); keep(shot, app)
        }
        app.buttons["Speed"].firstMatch.tap(); sleep(1)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.05, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))); sleep(1)
        keep("67d-saved-speed-section", app)
        // Recording again with that walk open: the card says what is left of it.
        stand(2)
        app.buttons["Razorback Maps — open planner"].tap(); sleep(2); openCreate(app)
        XCTAssertTrue(record.waitForExistence(timeout: 5)); record.tap()
        XCTAssertTrue(element(app, "BEGINSWITH", "Recording started, following").waitForExistence(timeout: 4), "The open route is not followed"); keep("76-following", app)
        // The route followed can be changed, or left, from the recording's bar.
        let change = app.buttons["Change the route followed"]
        if change.waitForExistence(timeout: 4) { change.tap(); sleep(1); keep("77-choose-route", app); app.buttons["Stop following"].firstMatch.tap(); sleep(2); keep("77b-not-following", app)
            app.buttons["Follow a route"].firstMatch.tap(); sleep(2); keep("77c-choose-route-paused", app)
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Follow Track")).firstMatch.tap(); sleep(4); keep("77d-following-chosen", app)
            XCTAssertTrue(app.buttons["Pause"].exists, "The recording did not go on") } else { XCTFail("No way to change the route followed") }
        for i in 2..<12 { stand(i); sleep(2) }
        // The followed route's whole graph: what is walked of it, and where the walk is now.
        let pause = app.buttons["Discard recording"].frame
        place(0.4, pause.minY - 75).press(forDuration: 0.05, thenDragTo: place(0.4, pause.minY - 260)); sleep(2)
        keep("78-following-graph", app)
        place(0.4, pause.minY - 262).press(forDuration: 0.05, thenDragTo: place(0.4, pause.minY - 90)); sleep(2)
        lockScreenCard(app, ["76a-following-island", "76c-following-island-open", "76b-following-lock-screen"], map: true)
        app.buttons["Discard recording"].tap(); sleep(1); app.buttons["Discard"].firstMatch.tap(); sleep(2)
        paintMaps(app)
    }
    /// The recording's card with the app put away: in the Dynamic Island, then on the cover
    /// sheet (pulled down from the top, it is the Lock Screen's), and back in the app.
    private func lockScreenCard(_ app: XCUIApplication, _ names: [String], pausing: Bool = false, map: Bool = false) {
        guard #available(iOS 16.2, *) else { return }
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func keepScreen(_ name: String) { let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        XCUIDevice.shared.press(.home); sleep(10); keepScreen(names[0])
        // Held, the island opens out.
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.037)).press(forDuration: 1.2); sleep(3); keepScreen(names[1])
        XCUIDevice.shared.press(.home); sleep(2)
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.002)).press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8))); sleep(3)
        let allow = home.buttons["Allow"].firstMatch
        if allow.exists { allow.tap(); sleep(2) }
        keepScreen(names[2])
        // Pause, on the card, without opening the app.
        if pausing, #available(iOS 17.0, *) {
            let pause = home.descendants(matching: .any)["Pause recording"].firstMatch
            XCTAssertTrue(pause.waitForExistence(timeout: 5), "No Pause on the card"); if pause.exists { pause.tap() }
            sleep(4); keepScreen(names[2] + "-paused"); sleep(8); keepScreen(names[2] + "-paused-later")
        }
        // The map's own buttons: how far it shows, and the elevation in its place.
        if map, #available(iOS 17.0, *) {
            let zoom = home.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Map shows ")).firstMatch
            XCTAssertTrue(zoom.waitForExistence(timeout: 5), "No map on the card")
            for (says, shot) in [("Map shows 1 km", "-2km"), ("Map shows 2.5 km", "-route")] where zoom.exists {
                XCTAssertTrue(zoom.label.hasPrefix(says), zoom.label); zoom.tap(); sleep(6); keepScreen(names[2] + shot); if zoom.label.hasPrefix(says) { sleep(10); keepScreen(names[2] + shot + "-later") }
            }
            for (label, shot) in [("Show the elevation", "-graph"), ("Show the map", "-map")] {
                let b = home.descendants(matching: .any)[label].firstMatch
                XCTAssertTrue(b.waitForExistence(timeout: 5), label); if b.exists { b.tap(); sleep(5); keepScreen(names[2] + shot) }
            }
        }
        app.activate(); sleep(3)
    }
    /// The Paint tab's maps: painted, the Maps list, NZ Topo alone (the map switches to it), then
    /// along the saved recording for Line | Brush; closed, the map is as it was.
    private func paintMaps(_ app: XCUIApplication) {
        guard openOffline(app) else { return XCTFail("The offline page did not open") }
        keep("68-paint-fresh", app)
        let map = app.otherElements["map"]
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).press(forDuration: 0.6, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4)))
        sleep(4); keep("69-paint-maps-both", app)
        let maps = app.buttons["Maps to download"]
        XCTAssertTrue(maps.waitForExistence(timeout: 5))
        XCTAssertEqual(maps.value as? String, "Aerial + Topo")
        maps.tap(); sleep(2); keep("70-paint-maps-list", app)
        element(app, "BEGINSWITH", "LINZ aerial").tap(); app.buttons["Done"].firstMatch.tap(); sleep(10)
        keep("71-paint-topo-only", app)
        XCTAssertEqual(app.buttons["Maps to download"].value as? String, "NZ Topo")
        app.buttons["Paint along a route"].tap(); sleep(3)
        let along = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label != %@", "Paint along ", "Paint along a route")).firstMatch
        if along.waitForExistence(timeout: 3) {
            along.tap(); sleep(8); keep("72-paint-route", app)
            XCTAssertFalse(app.buttons["Brush"].exists)
        }
        app.buttons["Close offline maps"].tap(); sleep(2)
        app.buttons["Discard"].firstMatch.tap(); sleep(8); keep("74-paint-closed", app)
    }
    /// The kea menu's Routes tab, then Create new (its list of things to make).
    private func openCreate(_ app: XCUIApplication) {
        let routesTab = app.descendants(matching: .any)["Routes"].firstMatch
        if routesTab.waitForExistence(timeout: 3) { routesTab.tap(); sleep(1) }
        let create = app.buttons["＋  Create new"]
        if create.waitForExistence(timeout: 3) { create.tap(); sleep(2) }
    }
    /// The first element whose label matches ([op]: BEGINSWITH, ENDSWITH, ...).
    private func element(_ app: XCUIApplication, _ op: String, _ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label \(op) %@", value)).firstMatch
    }
    /// A picker's Cancel.
    private func cancel(_ app: XCUIApplication) {
        let c = app.buttons["Cancel"]; if c.exists { c.tap(); sleep(1) }
    }
    /// A download, a tap as it ends, then a search with the offline page closed
    /// (the keyboard coming up once closed the app there).
    func testSearchAfterADownload() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.otherElements["map"].waitForExistence(timeout: 20))
        sleep(12)
        guard openOffline(app) else { return XCTFail("The offline page did not open") }
        let region = app.descendants(matching: .any)["Region"].firstMatch
        if region.waitForExistence(timeout: 3) { region.tap(); sleep(3) }
        let download = app.buttons["Download"]
        XCTAssertTrue(download.waitForExistence(timeout: 5)); download.tap()
        // The first may be done within seconds, and its region's own page then takes the place of this one.
        XCTAssertTrue(download.waitForExistence(timeout: 90)); sleep(3)
        if !download.exists {
            element(app, "BEGINSWITH", "Close Region").tap(); sleep(2)
            if !download.exists {
                guard openOffline(app) else { return XCTFail("The offline page did not open again") }
                if region.waitForExistence(timeout: 3) { region.tap(); sleep(3) }
            }
        }
        XCTAssertTrue(download.waitForExistence(timeout: 5)); download.tap(); sleep(4)
        // The new region's own page may have opened by now (its close is named after the region).
        element(app, "BEGINSWITH", "Close ").tap(); sleep(2)
        if app.buttons["Close offline maps"].exists { app.buttons["Close offline maps"].tap(); sleep(2) }
        app.buttons["Razorback Maps — open planner"].tap(); sleep(1)
        let field = app.textFields["Search places, huts and tracks"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); sleep(3)
        field.typeText("Mueller Hut"); sleep(4)
        keep("45-search-after-download", app)
        // The first area deleted with the second perhaps still downloading: its card goes at once.
        let clear = app.buttons["Clear search"]
        if clear.exists && clear.isHittable { clear.tap(); sleep(1) }
        element(app, "BEGINSWITH", "Offline maps").tap(); sleep(2)
        let menus = app.buttons.matching(NSPredicate(format: "label CONTAINS 'ore for '"))
        let before = menus.count
        XCTAssertGreaterThan(before, 0, "No saved area to delete")
        if before > 0 {
            // By its own name: a download that finishes meanwhile gets a menu too (a ring until then).
            let gone = menus.element(boundBy: before - 1).label
            // Two areas made in the same minute share a name: one fewer of it is what to look for.
            let named = app.buttons.matching(NSPredicate(format: "label == %@", gone)), had = named.count
            menus.element(boundBy: before - 1).tap(); sleep(1)
            app.buttons["Delete"].firstMatch.tap(); sleep(1)
            app.buttons["Delete"].firstMatch.tap(); sleep(1)
            keep("46-area-deleted", app)
            XCTAssertLessThan(named.count, had, "The deleted area is still listed: \(gone)")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }
    /// The routes menu's Offline maps tab, then Create new: the offline bar's Paint page.
    private func openOffline(_ app: XCUIApplication) -> Bool {
        let kea = app.buttons["Razorback Maps — open planner"]
        guard kea.waitForExistence(timeout: 3) else { return false }
        kea.tap(); sleep(2)
        // A search left in the field shows its results in place of the tabs.
        let clear = app.buttons["Clear search"]
        if clear.exists && clear.isHittable { clear.tap(); sleep(1) }
        let tab = element(app, "BEGINSWITH", "Offline maps")
        if tab.waitForExistence(timeout: 5) { tab.tap(); sleep(1) }
        let createNew = app.buttons["＋  Create new"]; if createNew.waitForExistence(timeout: 3) { createNew.tap(); sleep(1) }
        let create = app.buttons["Create a new offline download"]
        guard create.waitForExistence(timeout: 5) else { return false }
        create.tap(); sleep(4); return true
    }
}
