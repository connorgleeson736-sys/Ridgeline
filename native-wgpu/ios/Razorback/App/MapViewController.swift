import UIKit

/// The main screen (MainActivity): the map within the safe area on the app's paper
/// background, with Android's chrome in the same places and sizes: the kea launcher and
/// locate button (top left), compass and layers (top right), status notes
/// (top centre), scale bar (bottom left) and the "i" credits (bottom right).
final class MapViewController: UIViewController {
    /// The bundled data: Android's assets folder, copied into the app as "assets".
    static let assets = FolderAssets(Bundle.main.bundleURL.appendingPathComponent("assets"))
    private let terrain = TerrainView(MapViewController.assets)
    private var layersUi: LayersUi!
    private var location: LocationUi!
    private let scale = MapControls.Scale()
    private let gradientKey = MapControls.gradientKey()
    private var compass: MapControls.Compass!
    private let status = PaddedLabel()
    private let topNotes = UIStackView()
    private weak var tipsHost: UIView?
    private var pressTipWork: DispatchWorkItem?
    /// The press-and-hold tip, once the app has been opened on a few days.
    private func pressTip() {
        Tips.opened()
        let forced = UserDefaults.standard.string(forKey: "tip") == "press"
        if forced { Tips.reset(Tips.press) }
        guard forced || Tips.pressDue else { return }
        pressTipWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let host = self.tipsHost, self.planner?.drawerOpen != true else { return }
            Tips.once(host, Tips.press, "Tip", "Press and hold anywhere on the map to see its height and grid reference.", top: nil)
        }
        pressTipWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + (forced ? 3 : 8), execute: work)
    }
    private var trackSheet: TrackSheet!
    private var planner: PlannerUi?
    private var comparePanel: ComparePanel?
    /// Compare opening over a track: the track's closing leaves a route under it put away.
    private var compareOpening = false
    /// A track kept drawn under a waypoint opened from it.
    private var keptTrack = false
    private var offlineUi: OfflineUi!
    private var field: FieldUi?
    private var trackLine: [Coordinate]?, trackPart: [Coordinate]?
    private var scaleAt = 0.0
    private var settleScale: DispatchWorkItem?

    override func loadView() {
        FoodIcons.install(); HutIcons.install()
        DocSummaries.preload(MapViewController.assets)
        let root = RootView()
        root.backgroundColor = NativeUi.paper
        view = root
        let mapHost = UIView()
        // The map runs to the bottom edge (under the home indicator), as Android's runs under
        // its gesture bar; the controls at its foot keep above the indicator.
        root.pin(mapHost, top: 0, leading: 0, trailing: 0, guide: root.safeAreaLayoutGuide)
        mapHost.bottomAnchor.constraint(equalTo: root.bottomAnchor).isActive = true
        mapHost.pin(terrain, leading: 0, bottom: 0, trailing: 0)
        // Only the map runs up behind the status bar, under a soft fade of the app's background
        // that keeps the clock readable; everything on it keeps to the safe area.
        terrain.topAnchor.constraint(equalTo: root.topAnchor).isActive = true
        terrain.accessibilityIdentifier = "map"
        // An accessibility element of its own (it is no longer the screen's root view).
        terrain.isAccessibilityElement = true; terrain.accessibilityLabel = "Map"; terrain.accessibilityTraits = .allowsDirectInteraction
        layersUi = LayersUi(root, terrain)
        layersUi.coverageKey(terrain.loader.cacheCoverage)
        root.touchDown = { [weak self] p in self?.layersUi.touchDown(p) }
        location = LocationUi(terrain)
        for v in [location.view, StatusFade()] as [UIView] {
            mapHost.pin(v, leading: 0, trailing: 0); v.topAnchor.constraint(equalTo: root.topAnchor).isActive = true
            if v is StatusFade { v.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8).isActive = true }
            else { v.bottomAnchor.constraint(equalTo: terrain.bottomAnchor).isActive = true }
        }

        // Status notes at the top of the map.
        status.text = "Loading map…"; status.font = NativeUi.font(11); status.textColor = NativeUi.ink
        status.backgroundColor = NativeUi.glass; status.layer.cornerRadius = 14; status.clipsToBounds = true
        status.insets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        // The top notes (status, then "Drawing route"): a column, so a hidden one takes no space (Android's GONE).
        topNotes.axis = .vertical; topNotes.alignment = .center; topNotes.spacing = 4
        mapHost.pin(topNotes, top: 62, centerX: true); topNotes.addArrangedSubview(status)
        terrain.loader.onMeteredDownload = { mb, answer in
            let shown = Popups.dialog("Use mobile data?", message: "This download is about \(mb) MB.", buttons: [
                Popups.Button("Download now") { answer(.now) }, Popups.Button("Wait for Wi-Fi", .primary) { answer(.wifi) }], cancelable: false)
            if shown == nil { answer(.wifi) }
        }
        terrain.onStatus = { [weak self] message in self?.status.text = message; self?.status.isHidden = message.isEmpty }

        // Credits: the "i" toggles them.
        let attribution = UITextView()
        attribution.isEditable = false; attribution.isScrollEnabled = false; attribution.backgroundColor = NativeUi.glass
        attribution.layer.cornerRadius = 12; attribution.textContainerInset = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        attribution.attributedText = MapViewController.credits(); attribution.linkTextAttributes = [.foregroundColor: NativeUi.ink, .underlineStyle: NSUnderlineStyle.single.rawValue]
        attribution.isHidden = true
        mapHost.pin(gradientKey, bottom: 13, trailing: 44, guide: root.safeAreaLayoutGuide)
        mapHost.pin(attribution, bottom: 8, trailing: 44, guide: root.safeAreaLayoutGuide)
        attribution.leadingAnchor.constraint(greaterThanOrEqualTo: mapHost.leadingAnchor, constant: 60).isActive = true
        let info = MapControls.iconButton("Show map attribution", MapControls.infoIcon) { attribution.isHidden.toggle() }
        info.backgroundColor = .clear; info.layer.shadowOpacity = 0
        mapHost.pin(info, bottom: 6, trailing: 6, width: 36, height: 36, guide: root.safeAreaLayoutGuide)
        mapHost.pin(scale, leading: 12, bottom: 14, width: 102, height: 20, guide: root.safeAreaLayoutGuide)

        // Kea launcher and locate (top left); compass and layers (top right).
        let launcher = MapControls.logo(MapViewController.assets) { [weak self] in
            guard let self = self else { return }
            self.layersUi.dismiss()
            if let p = self.planner { p.showRoutes() } else { Toast.show(self.terrain, "Saved routes could not be opened on this phone.") }
        }
        mapHost.pin(launcher, top: 10, leading: 10, width: 44, height: 44)
        mapHost.pin(location.button, top: 62, leading: 10, width: 44, height: 44)
        compass = MapControls.Compass { [weak self] in self?.terrain.compass() }
        mapHost.pin(compass, top: 10, trailing: 10, width: 34, height: 34)
        let layersButton = MapControls.iconButton("Map layers", size: 20, MapControls.layersIcon) { [weak self] in self?.layersUi.show() }
        mapHost.pin(layersButton, top: 52, trailing: 10, width: 34, height: 34)

        // Taps: a name or hut dot opens its summary; else the line under the tap.
        trackSheet = TrackSheet(root, terrain.loader)
        trackSheet.attach()
        wireTrackSheet(attribution: attribution, info: info)
        terrain.gestures.onTap = { [weak self] x, y in self?.mapTap(x, y) }
        if let storage = try? RouteDatabase() {
            let planner = PlannerUi(root, mapHost, terrain, storage)
            self.planner = planner
            wirePlanner(planner, status: status)
        } else { NSLog("Razorback: the route database could not be opened") }
        // Compare: the elevation of tracks, walks and routes on one scale (CompareUi.swift); its
        // map button sits under Layers while anything is compared.
        let compare = ComparePanel(root, terrain.loader, terrain); comparePanel = compare
        compare.savedRoutes = { [weak self] in self?.planner?.controller.state.records ?? [] }
        compare.loadRoute = { [weak self] id, done in if let c = self?.planner?.controller { c.loadOther(id, done) } else { done(nil) } }
        compare.onMapCover = { [weak self] in self?.mapCover($0, strip: true) }
        // Its search: saved routes, DOC walks (their line read as their page reads it) and Te
        // Araroa sections. A walk with no line of its own opens its page instead.
        let assets = terrain.loader.assets
        compare.search = { [weak self] query, near, routes in
            let words = PlaceSearch.words(query)
            func matches(_ name: String) -> Bool { let have = PlaceSearch.words(name); return !words.isEmpty && words.allSatisfy { w in have.contains { $0.hasPrefix(w) } } }
            var out: [ComparePanel.Hit] = []
            for r in routes.sorted(by: { $0.updatedMillis > $1.updatedMillis }) {
                let name = r.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled route" : r.name
                guard matches(name) else { continue }
                let km = r.lengthMeters >= 1000 ? String(format: "%.1f km", r.lengthMeters / 1000) : "\(Int(r.lengthMeters)) m"
                out.append(ComparePanel.Hit(name: name, detail: "Saved route · \(km)", kind: "Route",
                                            line: { cb in DispatchQueue.main.async { if let c = self?.planner?.controller { c.loadOther(r.id) { cb($0?.points) } } else { cb(nil) } } },
                                            open: { self?.planner?.switchTo(r.id) }))
            }
            for res in PlaceSearch.get(assets)?.search(query, near, 30) ?? [] {
                let p = res.place
                guard p.kind == "walk", let guid = DocTracks.guidOf(p.link) else { continue }
                let at = Coordinate(p.longitude, p.latitude)
                out.append(ComparePanel.Hit(name: p.name, detail: ["Walk", p.detail].filter { !$0.isEmpty }.joined(separator: " · "), kind: "Walk",
                    line: { cb in
                        guard let layers = self?.terrain.layers else { cb(nil); return }
                        let page = layers.walkInfo(guid)?.page ?? "https://www.doc.govt.nz/link/\(guid.replacingOccurrences(of: "-", with: "")).aspx"
                        layers.walkRoute(guid, page) { route, _, paths, overview in
                            let distance = overview?.distance ?? ""
                            let (lines, _) = WalkRoutes.extent(route, paths, distance)
                            guard let first = lines.first, !first.isEmpty else { cb(nil); return }
                            let line = WalkRoutes.walkLine(route, paths, distance)
                            cb(line.count >= 2 ? line : nil)
                        }
                    },
                    open: { self?.trackSheet.showWalk(guid, p.name, at, fit: true) }))
            }
            if let t = DispatchQueue.main.sync(execute: { self?.trackSheet.teAraroa }), query.trimmingCharacters(in: .whitespaces).count >= 3 {
                var n = 0
                for sec in t.sections where n < 5 && (matches(sec.name) || matches("Te Araroa \(sec.name)")) {
                    n += 1
                    out.append(ComparePanel.Hit(name: "Te Araroa: \(sec.name)", detail: "Te Araroa · \(sec.region)", kind: "Section",
                                                line: { cb in let l = t.line(sec); cb(l.count >= 2 ? l : t.lines(sec).max { $0.count < $1.count }) },
                                                open: { self?.trackSheet.showTaSection(sec.slug) }))
                }
            }
            return out
        }
        compare.onLines = { [weak self] in self?.planner?.highlightCompare($0) }
        compare.onMapInset = { [weak self] inset in guard let self = self else { return }; self.terrain.bottomInset = Int(Double(self.belowSafeArea(inset)) * self.terrain.pixelScaleValue) }
        // Its × brings back a route it was opened over (as a track's × does).
        compare.onClosed = { [weak self] in self?.planner?.returnToRoute(); self?.planner?.relayout() }
        // Compare takes the place of the page it was opened from; its Back returns there.
        let openCompare = { [weak self, weak compare] in
            guard let self = self, let compare = compare else { return }
            self.layersUi.dismiss(); self.planner?.dismissDrawer()
            if compare.showing { compare.show(nil); return }
            var back = self.trackSheet.pageAgain()
            if self.trackSheet.visible { self.compareOpening = true; self.trackSheet.hide(); self.compareOpening = false }
            if self.planner?.parkRoute() == true && back == nil { back = { [weak self] in self?.planner?.returnToRoute(); self?.planner?.relayout() } }
            if back == nil { back = self.offlineUi?.detour() }
            self.field?.hide()
            compare.show(back)
        }
        let addCompare = { [weak compare] (name: String, kind: String, line: [Coordinate], range: (Double, Double)?) in
            guard line.count >= 2 else { return }
            compare?.added(CompareStore.add(name, kind, line, range)); openCompare()
        }
        trackSheet.onCompare = { name, kind, line, range in addCompare(name, kind, line, range) }
        planner?.onCompare = { name, line, range in addCompare(name, "Route", line, range) }
        let o = CompareMapButton.OVERHANG
        mapHost.pin(CompareMapButton { openCompare() }, top: 94 - o, trailing: 10 - o, width: 34 + o, height: 34 + o)
        terrain.onTeAraroa = { [weak self] t in self?.trackSheet.teAraroa = t }
        // Offline maps: the paint and region bar, saved regions in the drawer, Te Araroa.
        Weather.setUp()
        let offline = OfflineUi(root, mapHost, terrain); offlineUi = offline
        // Offline downloads' weather, brought up to date while there is signal (now and on each return to the app).
        offline.refreshWeather()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak offline, weak self] _ in offline?.refreshWeather(); self?.pressTip() }
        tipsHost = mapHost; pressTip()
        offline.routes = planner?.controller
        offline.teAraroaData = { [weak self] in self?.trackSheet.teAraroa }
        offline.onHighlight = { [weak self] line in if let p = self?.planner { p.highlightTrack(line, nil) } else { self?.highlightTrack(line, nil) } }
        offline.teAraroaParts = { [weak self] parts, base, done in self?.trackSheet.downloadTaParts(parts, base, done) ?? false }
        offline.onUnfinished = { [weak self] count in self?.planner?.setUnfinished(count) }
        // ← on the Te Araroa page returns to the section (or the trail's page) it was opened from.
        trackSheet.onOpenTaOffline = { [weak self, weak offline] slug in
            guard let self = self else { return }
            self.trackSheet.hide(); self.layersUi.dismiss()
            let name = slug.flatMap { self.trackSheet.teAraroa?.bySlug[$0]?.name }.map { $0.count <= 24 ? $0 : "Back" } ?? "Te Araroa"
            offline?.openTeAraroa(slug, backLabel: name) { [weak self] in if let s = slug { self?.trackSheet.showTaSection(s) } else { self?.trackSheet.showTeAraroa() } }
        }
        trackSheet.onOpenTrackOffline = { [weak self, weak offline] line, title in
            guard let self = self else { return }
            self.trackSheet.hide(); self.layersUi.dismiss(); offline?.paintTrack(line, title)
        }
        // One bottom bar at a time: a track, a route or an offline page opening closes the others.
        offline.onOpened = { [weak self] in self?.comparePanel?.hide(byUser: false); self?.trackSheet.hide(); self?.planner?.closeRoute(); self?.field?.hide() }
        // Offline bars move the map and its controls as the route and track bars do.
        offline.onCover = { [weak self] cover in self?.mapCover(cover) }
        offline.onInset = { [weak self] inset in guard let terrain = self?.terrain else { return }; terrain.bottomInset = Int(Double(inset) * terrain.pixelScaleValue) }
        // A track or hut tapped over an open route: Back (top left) returns to the route.
        // A track or hut tapped over an open route: the route stays open and drawn; the
        // track's × (or Back, top left) returns to it.
        // One opened over an offline page (a track, waypoint or route tapped by mistake): Back
        // (top left) returns to the page with what was painted still there.
        trackSheet.onShown = { [weak self, weak offline] in
            self?.comparePanel?.hide(byUser: false)
            let back = offline?.detour(); self?.field?.hide()
            if let back = back { self?.trackSheet.backTo("Offline maps", back) }
            else if self?.planner?.parkRoute() == true { self?.trackSheet.backTo {} }
        }
        planner?.onRouteSheet = { [weak self, weak offline] in
            self?.comparePanel?.hide(byUser: false); self?.trackSheet.hide(); let back = offline?.detour(); self?.field?.hide()
            if let back = back { self?.planner?.sheet.backTo(back) }
        }
        trackSheet.onOfflineDownload = { [weak offline] title, cells, base, extra, profiles, progress, done in
            try offline?.startCorridor(title, cells, base, extra, profiles, progress, done) ?? false
        }
        layersUi.onOffline = { [weak offline] in offline?.startRegion() }
        planner?.onOffline = { [weak self, weak offline] in self?.layersUi.dismiss(); offline?.startRegion() }
        planner?.savedRegions = { [weak offline] list, close in offline?.fillSavedRegions(list, close) }

        // Field tools: the point card, waypoints, the ruler and track recording (kea menu's Tools row).
        if let planner = planner {
            let field = FieldUi(root, mapHost, terrain, planner); self.field = field
            // A waypoint for a route keeps the route drawn; one tapped over a route has Back to it.
            field.onShown = { [weak self, weak offline, weak field] in
                self?.comparePanel?.hide(byUser: false)
                guard let self = self else { return }
                let track = self.trackSheet.trackShown()
                self.trackSheet.hide(); let back = offline?.detour(); self.layersUi.dismiss()
                // A waypoint tapped over a route (or one being added to it): the route stays open
                // and drawn, its sheet put away; × or Back (top left) returns to it. One tapped
                // from a track: the track stays drawn, and × or Back returns to its page.
                let parked = self.planner?.parkRoute() == true
                if let back = back { if field?.backTo(back) != true { offline?.dropParked() } }
                else if let (line, again) = track { self.planner?.highlightTrack(line); self.keptTrack = true; field?.backTo(again) }
                else if parked && field?.forRoute != true { field?.backTo {} }
            }
            field.onHidden = { [weak self] in
                if self?.keptTrack == true { self?.keptTrack = false; self?.planner?.highlightTrack(nil) }
                self?.planner?.returnToRoute()
            }
            field.onCover = { [weak self] cover in self?.mapCover(cover) }
            field.onInset = { [weak self] inset in guard let terrain = self?.terrain else { return }; terrain.bottomInset = Int(Double(inset) * terrain.pixelScaleValue) }
            planner.savedWaypoints = { [weak field] box, close in field?.fillWaypoints(box, close) }
            // Waypoints near a track or route: pins on its profile. Routes: Add waypoint (tap the line).
            planner.nearWaypoints = { [weak field] line in field?.near(line) ?? [] }
            planner.onPlaceWaypoint = { [weak field] line, back in field?.placeOn(line, back: back) }
            planner.onRouteClosed = { [weak field] in field?.cancelPlace(); Tips.hide() }
            // One-off tips: the first route (below the drawing note), and press and hold (once the
            // app has been opened on a few days; the launch argument "-tip press" shows it now).
            planner.onRouteStarted = { [weak mapHost] in if let h = mapHost { Tips.once(h, Tips.route, "Plan your route", "Tap the map to add points. Drag a point to move it, or tap Undo.", top: 104) } }
            field.onWaypoints = { [weak self] in self?.planner?.refreshPins() }
            planner.onCreateNew = { [weak field] anchor in field?.showCreate(anchor) }
            field.onSprites = { [weak self] list in self?.terrain.layers?.sprites("field", list) }
            // While a track records: a chip under Locate (time and distance) that opens its bar.
            mapHost.pin(field.recordChip, top: 118, leading: 10, height: 36)
        }
        terrain.onStyle = { [weak self] after in
            guard let self = self else { return }
            self.field?.showWaypoints = after.waypoints
            self.planner?.gradientChanged(); self.trackSheet.gradient(after.gradient)
        }
        terrain.onCamera = { [weak self] in self?.updateChrome(); self?.location.camera(); self?.planner?.cameraChanged() }
        updateChrome()
        setupPaywall(root)
        layersUi.subscriptionPlan = { [weak self] in self?.subscription?.plan() }
    }

    private var paywall: PaywallUi?
    private var subscription: Subscription?
    /// The whole app is a subscription when the build turns the paywall on (Info.plist's
    /// RazorbackPaywall, from the RAZORBACK_PAYWALL build setting): the paywall over the map
    /// until the App Store confirms one, or one confirmed in the last 30 days (out of signal).
    /// Other builds show it, with sample prices, only for screenshots ("-paywall preview").
    private func setupPaywall(_ root: UIView) {
        let on = (Bundle.main.object(forInfoDictionaryKey: "RazorbackPaywall") as? String).map { ["YES", "1", "true"].contains($0) } ?? false
        if !on {
            if UserDefaults.standard.string(forKey: "paywall") == "preview" {
                let p = PaywallUi(); paywall = p; p.onCover = { [weak self] in self?.terrain.covered = $0 }; p.setPlans(SubscriptionPlans.sample())
                // The buttons say what they would do (the UI test taps each one).
                p.onBuy = { [weak p] plan in p?.setNote("Preview: \(plan.name) purchase") }
                p.onRestore = { [weak p] in p?.setNote("Preview: restore") }
                p.show(in: root)
            }
            return
        }
        let s = Subscription(); subscription = s
        func showPaywall() {
            let p = paywall ?? {
                let p = PaywallUi(); paywall = p
                p.onCover = { [weak self] in self?.terrain.covered = $0 }
                p.onBuy = { [weak s] plan in Task { await s?.buy(plan) } }
                p.onRestore = { [weak s] in Task { await s?.refresh(restore: true) } }
                p.onRetry = { [weak s] in Task { await s?.loadPlans() } }
                return p
            }()
            if !p.showing { p.setPlans(nil); p.show(in: root); Task { await s.loadPlans() } }
        }
        s.onAccess = { [weak self] open in if open { self?.paywall?.hide() } else { showPaywall() } }
        s.onPlans = { [weak self] in self?.paywall?.setPlans($0) }
        s.onNote = { [weak self] in self?.paywall?.setNote($0) }
        s.onBusy = { [weak self] in self?.paywall?.setBusy($0) }
        if !s.trusted() { showPaywall() }
        // Asked now and on each return to the app (a subscription that ended, or started on another device).
        Task { await s.refresh() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak s] _ in Task { await s?.refresh() } }
    }
    private func wirePlanner(_ planner: PlannerUi, status: UIView) {
        let terrain = self.terrain, sheet = trackSheet!
        // Another open route (drawn blue) tapped: it becomes the route shown.
        planner.onIdleTap = { [weak self, weak planner] x, y in
            guard let self = self else { return }
            if let planner = planner, planner.hasOtherRoutes, let hit = self.terrain.pick(x, y),
               let p = Coordinate.valid(hit.0, hit.1), let key = planner.otherRouteAt(p) { self.trackSheet.hide(); planner.switchTo(key); return }
            if self.comparePanel?.showing == true && self.compareTap(x, y) { return }
            self.mapTap(x, y)
        }
        planner.onProfilePoint = { terrain.inspect($0) }
        planner.onMapCover = { [weak self] in self?.mapCover($0, strip: true) }
        planner.onMapInset = { [weak self] in guard let self = self else { return }; terrain.bottomInset = Int(Double(self.belowSafeArea($0)) * terrain.pixelScaleValue) }
        sheet.onLine = { line, part in planner.highlightTrack(line, part) }
        sheet.onHeights = { [weak planner] line, values in planner?.trackHeights(line, values) }
        planner.trackSpans = { [weak sheet] in sheet?.shownSpans() ?? [] }
        planner.onGradient = { [weak self] on in self?.gradientKey.isHidden = !on }
        sheet.gradient(terrain.loader.mapSettings.state.gradient); planner.gradientChanged()
        // Not while Compare is up: the route Compare was opened over stays put away under it.
        sheet.onClosed = { [weak self, weak planner] in
            if self?.comparePanel?.showing != true && self?.compareOpening != true { planner?.returnToRoute() }
            planner?.relayout()
        }
        sheet.saveRoute = { name, line in sheet.hide(); planner.importLine(name, line) }
        if let layers = terrain.layers {
            planner.hutAt = { x, y in layers.hutAt(x, y) }
            planner.trackWay = { from, to, reach, done in layers.followTracks(from, to, reach, done) }
            planner.trackGraph = { points, around, done in layers.trackGraph(points, around, done) }
        }
        // While drawing: a small note like the status message; tap it to finish.
        let note = PaddedLabel(); note.text = "Drawing route  ·  Done"; note.font = NativeUi.font(11); note.textColor = NativeUi.ink
        note.backgroundColor = NativeUi.glass; note.layer.cornerRadius = 14; note.clipsToBounds = true; note.insets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        note.isHidden = true; note.isUserInteractionEnabled = true; note.accessibilityLabel = "Drawing route. Tap to finish."
        note.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(finishDrawing)))
        topNotes.addArrangedSubview(note)
        planner.onFollowing = { note.text = $0 ? "Finding the track…" : "Drawing route  ·  Done" }
        planner.onDrawing = { [weak planner] drawing in
            note.isHidden = !drawing
            // Its tip goes once it has been done, or the drawing is over.
            if !drawing || planner?.controller.state.points.isEmpty == false { Tips.hide(Tips.route) }
        }
        // Search: DOC walks (by their page's id) and huts open their summaries.
        planner.onPlace = { place in
            let at = Coordinate(place.longitude, place.latitude)
            if place.kind == "walk", let guid = DocTracks.guidOf(place.link) { sheet.showWalk(guid, place.name, at, fit: true); return true }
            if place.kind == "hut" { sheet.showHut(place.name, at); return true }
            if place.kind == "te-araroa" { sheet.showTeAraroa(); return true }
            if place.kind == "te-araroa-section" { sheet.showTaSection(place.alternatives.first ?? ""); return true }
            return false
        }
        // "Te Araroa" first for the trail, and its sections by name.
        planner.extraResults = { query, near in
            guard let t = sheet.teAraroa else { return [] }
            let q = query.ktrim.lowercased()
            if q.count < 3 { return [] }
            let trail = q.contains("araroa")
            let words = q.replacingOccurrences(of: "te araroa", with: "").replacingOccurrences(of: "araroa", with: "").ksplit(" ").filter { $0.count >= 3 }
            func result(_ kind: String, _ name: String, _ slug: String, _ p: Coordinate, _ detail: String, _ score: Double) -> PlaceSearch.Result {
                PlaceSearch.Result(place: PlaceSearch.Place(kind: kind, name: name, alternatives: [slug], latitude: p.latitude, longitude: p.longitude, rank: 0, detail: detail, link: ""),
                                   score: score, distanceKm: PlaceSearch.distanceKm(near, p.latitude, p.longitude))
            }
            var out: [PlaceSearch.Result] = []
            if trail, let p = t.pointAt(1.0) { out.append(result("te-araroa", "Te Araroa", "", p, "Cape Reinga to Bluff", 1e9)) }
            for s in t.sections {
                let name = s.name.lowercased()
                let hit = words.isEmpty ? trail : words.allSatisfy { name.contains($0) }
                if hit, let p = t.lines(s).first?.first {
                    out.append(result("te-araroa-section", s.name, s.slug, p, s.alternative ? TeAraroa.optionKind(s).0 : "Section \(s.n) · \(s.region)", 1e8 - s.from))
                }
            }
            return Array(out.prefix(trail && words.isEmpty ? 12 : 6))
        }
    }
    @objc private func finishDrawing() { planner?.controller.drawing(false) }
    /// The scale bar, "i" and credits ride on a sheet's top edge; the map's centre of
    /// perspective moves to the map above it.
    private var coverViews: [UIView] = []
    /// The home strip under a bar pinned to the safe area's foot (the route and track
    /// bars): their skirt covers it too, so the map they hide is that much taller.
    private func belowSafeArea(_ h: CGFloat) -> CGFloat { h > 0 ? h + view.safeAreaInsets.bottom : 0 }
    private func mapCover(_ cover: CGFloat, strip: Bool = false) {
        // Bars are measured from the safe area's foot, where the controls stand too: lifted
        // by the whole cover (less the home strip put the scale under the bar's top edge).
        let lift = max(0, cover)
        for v in coverViews { v.transform = CGAffineTransform(translationX: 0, y: -lift) }
        // Hidden with a sheet at its full stop (over 70% of the map), or over the keyboard: the
        // "i" and credits were pushed up into the status bar.
        let hide = cover > view.bounds.height * 0.7
        if (scale.alpha == 0) != hide { UIView.animate(withDuration: 0.15) { for v in self.coverViews { v.alpha = hide ? 0 : 1 } } }
        // The map's covered height runs to the screen's foot: the route and track bars
        // measure from the safe area's, and the strip beneath was left out (the centre
        // of perspective sat that much low, framing behind the bar).
        terrain.cover(Int(Double(strip ? belowSafeArea(cover) : cover) * terrain.pixelScaleValue))
    }
    private func wireTrackSheet(attribution: UIView, info: UIView) {
        let sheet = trackSheet!, terrain = self.terrain, scale = self.scale
        sheet.onLine = { [weak self] line, part in self?.highlightTrack(line, part) }
        sheet.onPoint = { terrain.inspect($0) }
        sheet.onHut = { at in terrain.layers?.sprites(MapLayers.HUT_RING, at.map { [MapSprite(point: $0, image: HutIcons.ring)] } ?? []) }
        sheet.onRange = { terrain.rangeMarkers($0) }
        sheet.onFit = { line in DispatchQueue.main.async { terrain.focus(line, animate: true) } }
        // The scale bar, "i" and credits ride on the sheet's top edge; the map's centre
        // of perspective moves to the map above it.
        coverViews = [scale, info, attribution, gradientKey]
        sheet.onCover = { [weak self] cover in self?.mapCover(cover, strip: true) }
        sheet.onInset = { [weak self] in guard let self = self else { return }; terrain.bottomInset = Int(Double(self.belowSafeArea($0)) * terrain.pixelScaleValue) }
        if let layers = terrain.layers {
            sheet.mapLine = { name, at, cb in layers.trackLine(name, at, cb) }
            sheet.walkRoute = { guid, page, cb in layers.walkRoute(guid, page, cb) }
            sheet.alongLine = { corridor, cb in layers.alongLine(corridor, cb) }
            sheet.walkOptions = { guid, legs, starts, walk, time, doc, cb in layers.walkOptions(guid, legs, starts, walk, time, doc, cb) }
            sheet.extendWalk = { line, target, cb in layers.extendWalk(line, target, cb) }
            sheet.closeWalk = { line, target, way, cb in layers.closeWalk(line, target, way, cb) }
            sheet.followWalk = { sections, walk, distance, time, doc, current, cb in layers.followWalk(sections, walk, distance, time, doc, current, cb) }
            sheet.walkInfo = { layers.walkInfo($0) }
        }
        sheet.saveRoute = { [weak self] _, _ in
            guard let self = self else { return }
            Toast.show(self.terrain, "Saving routes comes with the route planner, next in the iPhone app.")
        }
        if let t = terrain.teAraroa { sheet.teAraroa = t }
    }
    /// A tapped track drawn over the map while its summary is open: [part] brighter, the rest dimmed.
    private func highlightTrack(_ points: [Coordinate]?, _ part: [Coordinate]?) {
        let p = part.flatMap { $0.count >= 2 ? $0 : nil }
        trackLine = points.flatMap { $0.count >= 2 ? $0 : nil }; trackPart = p
        var paths: [([Coordinate], Int32, Int32)] = []
        if let l = trackLine { paths.append((DocTracks.simplify(l), p != nil ? Int32(bitPattern: 0x96FFD678) : Int32(bitPattern: 0xFFFFC94A), -1)) }
        if let l = p { paths.append((DocTracks.simplify(l), Int32(bitPattern: 0xFFFFC94A), -1)) }
        terrain.routes(paths)
    }
    /// On the compare page, a track, walk or Te Araroa section tapped on the map joins the
    /// comparison (its line looked up out of sight); anything else opens as usual (false).
    private func compareTap(_ x: Double, _ y: Double) -> Bool {
        guard let layers = terrain.layers, let compare = comparePanel, let sheet = trackSheet else { return false }
        let label = layers.labelAt(x, y)
        let at = label.map { MapLayerRules.lonLat($0.point) }
        if let l = label, l.key.hasPrefix("te-araroa") || l.key.hasPrefix(TopographyStyle.HUT_LABELS + ":") { return false }
        let printed = label == nil ? layers.printedNameAt(x, y) : nil
        if label == nil && layers.hutAt(x, y) != nil || printed?.hut != nil { return false }
        let plain = { (n: String) in n.hasSuffix(" (mapped closed)") ? String(n.dropLast(16)) : n }
        func quietly(_ name: String, _ open: () -> Void) {
            var token = 0
            let take: (String, String, [Coordinate]) -> Void = { [weak compare] n, kind, line in
                token = -1; if compare?.showing == true { compare?.added(CompareStore.add(n, kind, line, nil)) }
            }
            sheet.quiet = take
            Popups.toast("Adding \(plain(name)) to Compare…")
            open()
            token = sheet.request
            // No line found (still loading, or none): let it go.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak sheet] in
                guard let sheet = sheet, token >= 0, sheet.quiet != nil, sheet.request == token else { return }
                sheet.quiet = nil; Popups.toast("Couldn't find that line. Open it and tap Compare.")
            }
        }
        if let l = label, let at = at {
            if !l.ref.isEmpty && !l.section { quietly(l.text) { sheet.showWalk(l.ref, l.text, at) } }
            else { quietly(l.text) { sheet.show(plain(l.text), at, l.section ? l.ref : nil) } }
            return true
        }
        guard let hit = printed.map({ ($0.at.longitude, $0.at.latitude) }) ?? terrain.pick(x, y).map({ ($0.0, $0.1) }) else { return true }
        let tapped = Coordinate(hit.0, hit.1), zoom = terrain.pose.zoom
        layers.trackAt(hit.0, hit.1, zoom) { [weak self] track in
            if let t = track {
                if t.walk { quietly(t.name) { sheet.showWalk(t.ref, t.name, tapped) } }
                else { quietly(t.name) { sheet.show(plain(t.name), tapped, t.section ? t.ref : nil) } }
                return
            }
            layers.teAraroaAt(hit.0, hit.1, zoom) { slug in
                guard let self = self else { return }
                guard let slug = slug, let d = sheet.teAraroa, let sec = d.bySlug[slug] else { self.mapTap(x, y); return }
                let l = d.line(sec), line = l.count >= 2 ? l : (d.lines(sec).max { $0.count < $1.count } ?? [])
                if line.count >= 2 { compare.added(CompareStore.add("Te Araroa: \(sec.name)", "Section", line, nil)) }
            }
        }
        return true
    }
    /// A tap on the map (MainActivity's onIdleTap): a track, hut or trail name or dot,
    /// else the track or walk line under it, else Te Araroa's line, else hunting areas.
    private func mapTap(_ x: Double, _ y: Double) {
        guard let layers = terrain.layers else { return }
        layersUi.dismiss()
        let label = layers.labelAt(x, y)
        let at = label.map { MapLayerRules.lonLat($0.point) }
        // On NZ Topo, a printed name opens its hut, or the track beside it.
        let printed = label == nil ? layers.printedNameAt(x, y) : nil
        var hut = label == nil ? layers.hutAt(x, y) : nil
        if hut == nil, let p = printed, let name = p.hut { hut = (name, p.at) }
        let ta: String? = label.flatMap { $0.key.hasPrefix("te-araroa") ? $0.key : nil }
        let taIndex = ta.flatMap { Int($0.components(separatedBy: ":").last ?? "") }
        let sheet = trackSheet!
        // A tapped hut opens, and slides to the middle of the map above its page.
        func openHut(_ name: String, _ at: Coordinate) {
            let ground = terrain.pickHeight(x, y)
            sheet.showHut(name, at); terrain.slide(to: at, height: ground)
        }
        if let t = ta, t.hasPrefix(MapLayerRules.TA_NAME + ":") { sheet.showTeAraroa(); return }
        if let t = ta, let i = taIndex {
            if t.hasPrefix(MapLayerRules.TA_STOP) { sheet.showTaStop(i); return }
            if t.hasPrefix(MapLayerRules.TA_SHOP) { sheet.showTaShop(i); return }
            if t.hasPrefix(MapLayerRules.TA_PLACE) { sheet.showTaPlace(i); return }
        }
        if let h = hut { openHut(h.0, h.1); return }
        if let l = label, let at = at {
            if l.key.hasPrefix(TopographyStyle.HUT_LABELS + ":") { openHut(l.text, at); return }
            if !l.ref.isEmpty && !l.section { sheet.showWalk(l.ref, l.text, at); return }
            let name = l.text.hasSuffix(" (mapped closed)") ? String(l.text.dropLast(16)) : l.text
            sheet.show(name, at, l.section ? l.ref : nil); return
        }
        guard let hit = printed.map({ ($0.at.longitude, $0.at.latitude) }) ?? terrain.pick(x, y).map({ ($0.0, $0.1) }) else { return }
        let tapped = Coordinate(hit.0, hit.1), zoom = terrain.pose.zoom
        // The painted "Te Araroa" along the trail: the trail's page.
        if layers.teAraroaNameAt(hit.0, hit.1) { sheet.showTeAraroa(); return }
        let hunting = { [weak self] in
            guard let self = self, self.terrain.loader.settings.hunting else { return }
            layers.huntingAt(hit.0, hit.1) { areas in HuntingDetails.show(self.terrain, areas) }
        }
        func tracks(_ orElse: @escaping () -> Void) {
            layers.trackAt(hit.0, hit.1, zoom) { track in
                guard let t = track else { orElse(); return }
                if t.walk { sheet.showWalk(t.ref, t.name, tapped) }
                else { sheet.show(t.name.hasSuffix(" (mapped closed)") ? String(t.name.dropLast(16)) : t.name, tapped, t.section ? t.ref : nil) }
            }
        }
        if sheet.inTeAraroa { layers.teAraroaAt(hit.0, hit.1, zoom) { slug in if let s = slug { sheet.showTaSection(s) } else { tracks(hunting) } } }
        else { tracks { layers.teAraroaAt(hit.0, hit.1, zoom) { slug in if let s = slug { sheet.showTaSection(s) } else { hunting() } } } }
    }
    /// The compass follows the bearing; the scale bar updates at most 4 times a second
    /// while moving, plus once when the camera settles.
    private func updateChrome() {
        compass.bearing = terrain.pose.bearing
        let now = CACurrentMediaTime()
        settleScale?.cancel()
        if !terrain.gestures.active || now - scaleAt >= 0.25 { scaleAt = now; scale.update(terrain.pose) }
        let settle = DispatchWorkItem { [weak self] in guard let self = self else { return }; self.scaleAt = CACurrentMediaTime(); self.scale.update(self.terrain.pose) }
        settleScale = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: settle)
    }
    private static func credits() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let font = NativeUi.font(10)
        func add(_ text: String, _ url: String? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NativeUi.ink]
            if let u = url { a[.link] = URL(string: u) }
            out.append(NSAttributedString(string: text, attributes: a))
        }
        add("LINZ imagery, elevation & topography · CC BY 4.0 & contributors", "https://www.linz.govt.nz/data/linz-data/linz-basemaps/data-attribution"); add("\nImagery gaps: ")
        add("Esri World Imagery & contributors", "https://www.arcgis.com/home/item.html?id=10df2279f9684e4a9f6a7f08febac2a9"); add("\nHunting areas, tracks & huts: ")
        add("Department of Conservation · CC BY 4.0", "https://www.doc.govt.nz/about-us/our-policies-and-profile/copyright/")
        return out
    }
    override var prefersStatusBarHidden: Bool { false }
    /// A swipe up from the screen's bottom edge (a bottom bar at its lowest stop sits just
    /// above the home indicator) goes to the app first: the home indicator only lights up,
    /// and a second swipe goes home. Swiping a low bar up no longer closed the app.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }
    override var preferredStatusBarStyle: UIStatusBarStyle { .default }
}

/// The app's background fading out over the map behind the status bar.
final class StatusFade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    init() { super.init(frame: .zero); isUserInteractionEnabled = false; paint() }
    required init?(coder: NSCoder) { fatalError() }
    private func paint() {
        let c = NativeUi.paper.resolvedColor(with: traitCollection)
        (layer as? CAGradientLayer)?.colors = [0.85, 0.56, 0].map { c.withAlphaComponent($0).cgColor }
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); paint() }
}

/// The screen's root: reports every touch-down first (the layers panel closes on a
/// touch outside it, which still reaches what was touched).
final class RootView: UIView {
    var touchDown: (CGPoint) -> Void = { _ in }
    private var lastEvent: TimeInterval = -1
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let e = event, e.type == .touches, e.timestamp != lastEvent { lastEvent = e.timestamp; touchDown(point) }
        return super.hitTest(point, with: event)
    }
}
