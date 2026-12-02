import UIKit
import UniformTypeIdentifiers

/// The route planner (PlannerUi.kt): the routes menu (search for places, huts and
/// tracks; saved routes with Open, Close, Rename, Delete and Combine; GPX import), the
/// route sheet (name, figures, elevation chart, Edit/Done, Undo, Export GPX, Delete
/// point), drawing by tapping (following the map's tracks), dragging waypoints along
/// the tracks, and GPX export and sharing. The menu opens in front of the bottom bars.
final class PlannerUi: NSObject, UITextFieldDelegate, UIDocumentPickerDelegate {
    private unowned let root: UIView
    private unowned let mapHost: UIView
    private unowned let terrain: TerrainView
    private var loader: TileLoader { terrain.loader }
    let controller: RouteController
    private let preferences = UserDefaults(suiteName: "planner") ?? .standard
    private let files = DispatchQueue(label: "RazorbackPlannerFiles", qos: .userInitiated)
    private var passive: [String: [Coordinate]] = [:]
    private var loading = Set<String>()
    private var summaryPoints: [Coordinate] = [], routeLength = 0.0
    private var profilePoints: [Coordinate] = [], profileDirty = false, profileDetail = false, profileFocus = ""
    private var restoring = false, restoreId: String?
    private var closed = false
    private var lastId: String?
    private let sheet: NativeSheet
    private let title = UITextField()
    private let summary = NativeUi.text("", 12)
    private let chart = ElevationProfileView()
    private let tools = UIStackView()
    private var edit: UIButton!, undo: UIButton!, delete: UIButton!
    private let stats = ["Distance", "Ascent", "Descent", "Highest"].map { TrackSheet.StatLabel($0) }
    private let statRow = UIStackView()
    private let heading = UIView()
    private let spacer = UIView()
    private let rangeBadges: [UILabel]
    // Wiring (MainActivity).
    var onIdleTap: (Double, Double) -> Void = { _, _ in }
    /// A search result chosen: true if it opened its own summary (tracks, huts).
    var onPlace: (PlaceSearch.Place) -> Bool = { _ in false }
    /// Results ahead of the place names (Te Araroa and its sections).
    var extraResults: (String, Coordinate) -> [PlaceSearch.Result] = { _, _ in [] }
    var onProfilePoint: (Coordinate?) -> Void = { _ in }
    var onDrawing: (Bool) -> Void = { _ in }
    var onFollowing: (Bool) -> Void = { _ in }
    var onMapCover: (CGFloat) -> Void = { _ in }
    var onMapInset: (CGFloat) -> Void = { _ in }
    var hutAt: (Double, Double) -> (String, Coordinate)? = { _, _ in nil }
    var trackWay: (Coordinate, Coordinate, Double, @escaping ([Coordinate]?) -> Void) -> Void = { _, _, _, done in done(nil) }
    var trackGraph: ([Coordinate], Coordinate, @escaping (TrackFollow.Graph?) -> Void) -> Void = { _, _, done in done(nil) }
    private var fitOpenedPending = false
    private var placeSearch: PlaceSearch?
    private var searchQuery = ""
    private weak var searchResults: UIStackView?
    private var routesContent: [UIView] = []
    private var searchWork: DispatchWorkItem?
    /// A tapped DOC track drawn over the map while its summary is open.
    private var trackLine: [Coordinate]?, trackPart: [Coordinate]?
    private static let trackColor = Int32(bitPattern: 0xFFFFC94A), trackDim = Int32(bitPattern: 0x96FFD678)
    private var lastPaths: [([Coordinate], Int32, Int32)] = [], lastShape: [Bool] = []
    /// A tap within this distance (pt on screen) of a track follows it.
    static let FOLLOW_DP = 22.0
    /// Longest wait for the map's tracks before a tap is drawn straight (s).
    static let FOLLOW_WAIT = 20.0
    /// A hut this close to a track is reached along it.
    static let HUT_REACH_METERS = 200.0

    init(_ root: UIView, _ mapHost: UIView, _ terrain: TerrainView, _ storage: RouteStorage) {
        self.root = root; self.mapHost = mapHost; self.terrain = terrain
        controller = RouteController(storage)
        sheet = NativeSheet(root)
        rangeBadges = [("A", ElevationProfileView.START), ("B", ElevationProfileView.END)].map { label, color in
            let b = UILabel(); b.text = label; b.font = NativeUi.font(10, bold: true); b.textColor = .white; b.textAlignment = .center
            b.backgroundColor = color; b.layer.cornerRadius = 11; b.layer.borderWidth = 2; b.layer.borderColor = UIColor.white.cgColor; b.clipsToBounds = true
            b.isHidden = true; b.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
            return b
        }
        super.init()
        sheet.attach()
        // The route sheet: name, stats, a chart filling the expanded sheet, then the tools.
        title.placeholder = "Route name"; title.font = NativeUi.font(16); title.textColor = NativeUi.ink
        title.backgroundColor = NativeUi.surface; title.layer.cornerRadius = 4; title.layer.borderWidth = 1; title.layer.borderColor = NativeUi.line.cgColor
        title.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1)); title.leftViewMode = .always; title.returnKeyType = .done
        title.delegate = self; title.accessibilityLabel = "Route name"
        title.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        heading.pin(title, top: 0, leading: 0, bottom: 6, trailing: 0, height: 40)
        sheet.content.addArrangedSubview(heading)
        statRow.axis = .horizontal; statRow.distribution = .fillEqually; statRow.spacing = 8; statRow.alignment = .top
        for s in stats { s.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true; statRow.addArrangedSubview(s) }
        sheet.content.addArrangedSubview(statRow)
        let chartWrap = UIView(); chartWrap.pin(chart, top: 4, leading: 0, bottom: 0, trailing: 0)
        chartWrap.setContentHuggingPriority(.defaultLow, for: .vertical); chart.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        sheet.content.addArrangedSubview(chartWrap)
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        sheet.content.addArrangedSubview(spacer)
        edit = tool("Edit") { [weak self] in guard let c = self?.controller else { return }; c.drawing(!c.state.drawing) }
        undo = tool("Undo") { [weak self] in self?.controller.undo() }
        let export = tool("Export GPX") { [weak self] in self?.exportGpx() }
        export.accessibilityLabel = "Export GPX. Long press to share."
        export.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(shareGpx(_:))))
        delete = tool("Delete point") { [weak self] in self?.controller.deleteSelected() }
        delete.setTitleColor(NativeUi.rgb(186, 99, 53), for: .normal); delete.setTitleColor(NativeUi.rgb(186, 99, 53, 110), for: .disabled)
        tools.axis = .horizontal; tools.distribution = .fillEqually; tools.spacing = 6; tools.alignment = .fill
        for b in [edit!, undo!, export, delete!] { tools.addArrangedSubview(b) }
        let toolsWrap = UIView(); toolsWrap.pin(tools, top: 6, leading: 0, bottom: 0, trailing: 0)
        sheet.content.addArrangedSubview(toolsWrap)
        sheet.content.addArrangedSubview(summary)
        // The compact stop shows the stats and tools whole, whatever the text size.
        sheet.compactContent = { [weak self] in
            guard let self = self, self.statRow.bounds.height > 0, self.tools.bounds.height > 0 else { return 0 }
            return self.statRow.bounds.height + 6 + self.tools.bounds.height + 10
        }
        sheet.onClose = { [weak self] in self?.controller.unload() }
        sheet.onCover = { [weak self] in self?.onMapCover($0) }
        sheet.onInset = { [weak self] in self?.onMapInset($0) }
        sheet.onSnap = { [weak self] expanded in
            guard let self = self else { return }
            chartWrap.isHidden = !expanded; self.spacer.isHidden = expanded; self.heading.isHidden = !expanded
            self.summary.isHidden = !(expanded && self.controller.state.drawing)
            if !expanded { self.chart.clearInspection() }
        }
        for b in rangeBadges { mapHost.addSubview(b) }
        terrain.onRangeMarkers = { [weak self] points, positions in
            guard let self = self else { return }
            let scale = CGFloat(self.terrain.pixelScaleValue)
            for (i, badge) in self.rangeBadges.enumerated() {
                let shown = i < points.count && i * 3 + 2 < positions.count && positions[i * 3 + 2] > 0
                badge.isHidden = !shown
                if shown { badge.center = CGPoint(x: CGFloat(positions[i * 3]) / scale, y: CGFloat(positions[i * 3 + 1]) / scale) }
            }
        }
        // The chart draws its own readout; the map shows one cursor, or A and B.
        chart.onInspect = { [weak self] p, _ in if self?.chart.rangeEnds() == nil { self?.onProfilePoint(p.point) } }
        chart.onRange = { [weak self] _ in
            guard let self = self else { return }
            if let ends = self.chart.rangeEnds() { self.onProfilePoint(nil); self.terrain.rangeMarkers([ends.0, ends.1]) } else { self.terrain.rangeMarkers([]) }
        }
        chart.onLeave = { [weak self] in self?.onProfilePoint(nil); self?.terrain.rangeMarkers([]) }
        terrain.onMapTap = { [weak self] x, y, index in self?.mapTap(x, y, index) }
        terrain.onWaypointDragStart = { [weak self] index in
            guard let self = self else { return false }
            let ok = self.controller.beginDrag(index); if ok { self.startDrag() }; return ok
        }
        terrain.onWaypointDrag = { [weak self] p in self?.dragTo(p) }
        terrain.onWaypointDragEnd = { [weak self] done in self?.endDrag(done) }
        controller.observe { [weak self] state, change in self?.changed(state, change) }
        controller.reload()
        // The search index in the background shortly after launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.loadSearch() }
    }
    private func tool(_ text: String, _ action: @escaping () -> Void) -> UIButton {
        let b = NativeUi.button(text, action)
        b.titleLabel?.font = NativeUi.font(11); b.titleLabel?.numberOfLines = 2; b.titleLabel?.textAlignment = .center
        b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.85
        b.contentEdgeInsets = UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        for c in b.constraints where c.firstAttribute == .height { c.isActive = false }
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        return b
    }
    private func toast(_ message: String) { Toast.show(terrain, message) }
    @objc private func nameChanged() { controller.name(title.text ?? "") }
    func textFieldShouldReturn(_ field: UITextField) -> Bool { field.resignFirstResponder(); return true }
    func textFieldDidEndEditing(_ field: UITextField) { if field === title { controller.flush() } }
    func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        ((field.text ?? "") as NSString).replacingCharacters(in: range, with: string).count <= 80
    }
    private static func formatDistance(_ m: Double) -> String { m >= 1000 ? String(format: "%.2f km", m / 1000) : "\(Int(m.rounded())) m" }

    private func changed(_ state: RouteController.State, _ change: RouteController.Change) {
        if combiningPending && change == .opened { combineSelection.removeAll(); combineOrder.removeAll(); combiningPending = false }
        else if state.error != nil && !state.busy { combiningPending = false }
        if !restoring && state.loaded {
            restoring = true
            if let old = preferences.string(forKey: "active"), state.records.contains(where: { $0.id == old }) {
                restoreId = old; DispatchQueue.main.async { [weak self] in self?.controller.open(old) }
            }
        }
        let routeOpen = state.drawing || !state.points.isEmpty || state.id != nil
        if routeOpen && !routeSheetOpen { onRouteSheet() }
        routeSheetOpen = routeOpen; sheet.show(routeOpen)
        terrain.routeEditing = state.drawing; onDrawing(state.drawing)
        if title.text != state.name && !title.isFirstResponder { title.text = state.name }
        edit.setTitle(state.drawing ? "Done" : "Edit", for: .normal); edit.isEnabled = state.loaded && !state.busy
        undo.isEnabled = state.drawing && state.canUndo && !state.busy; delete.isEnabled = state.drawing && state.selected >= 0 && !state.busy
        let saved: String
        if let e = state.error { saved = e } else {
            switch state.saveState { case .saving: saved = "Saving…"; case .saved: saved = "Saved"; case .error: saved = "Not saved"; default: saved = "Tap the map to add points" }
        }
        if change != .preview && state.points != summaryPoints { summaryPoints = state.points; routeLength = NativeGeo.length(state.points) }
        summary.text = "\(state.points.count) points · \(saved)"; summary.isHidden = !(sheet.expanded() && state.drawing)
        if state.id != lastId { lastId = state.id; if let id = state.id { preferences.set(id, forKey: "active") } else { preferences.removeObject(forKey: "active") } }
        stats[0].value(PlannerUi.formatDistance(routeLength))
        if let id = state.id { passive[id] = state.points }
        let keep = Set(state.records.map { $0.id }).union(state.opened)
        passive = passive.filter { keep.contains($0.key) }
        syncRoutes()
        if change == .opened && !state.points.isEmpty {
            if state.id != restoreId { if fitOpenedPending { fitOpened() } else { terrain.focus(state.points) } }
            restoreId = nil
        }
        if state.dragging { if change == .preview { loader.cancelProfile(); onProfilePoint(nil); profileDirty = true } }
        else if state.points != profilePoints || profileDirty {
            profileDirty = false; profilePoints = state.points; chart.data([]); chart.markers = []; onProfilePoint(nil); terrain.rangeMarkers([])
            for i in 1...3 { stats[i].value(nil) }
            chart.message = state.points.count >= 2 ? "Loading elevation profile…" : "Elevation will appear here"
            loader.cancelProfile()
            if state.points.count >= 2 { requestProfile(state.points, !state.drawing, true) }
        } else if !state.drawing && !profileDetail && state.points.count >= 2 {
            // Drawing shows the quick preview; finishing refines it.
            requestProfile(state.points, true, false)
        }
        if drawer != nil { renderDrawer() }
    }
    private func focusBounds() -> RouteProfile.Bounds? {
        RouteProfile.focusBounds(terrain.pose, Int(terrain.bounds.width.rounded()), Int(terrain.bounds.height.rounded()))
    }
    private func requestProfile(_ points: [Coordinate], _ detail: Bool, _ previewFirst: Bool) {
        let focus = detail ? focusBounds() : nil
        profileDetail = detail; profileFocus = focus?.stamp() ?? "overview"
        loader.profile(points, detail, focus, previewFirst) { [weak self] values, _ in
            guard let self = self, !self.closed, self.profilePoints == points else { return }
            self.chart.data(values)
            let totals = NativeGeo.totals(values.map { $0.height })
            let measured = values.filter { $0.height != nil }.count >= 2
            self.stats[1].value(measured && totals.complete ? TrackSheet.metres(totals.ascent) : nil)
            self.stats[2].value(measured && totals.complete ? TrackSheet.metres(totals.descent) : nil)
            self.stats[3].value(totals.high.map(TrackSheet.metres))
            if !measured { self.chart.message = "Elevation unavailable" }
            self.chart.refreshInspection()
            // Huts on the route (at its ends, or passed on the way): marked on the profile.
            self.files.async {
                let search = self.placeSearch ?? PlaceSearch.get(self.loader.assets)
                let huts = search.map { s in RouteHuts.along(values, { s.within($0) }) } ?? []
                DispatchQueue.main.async { if !self.closed && self.profilePoints == points { self.placeSearch = search; self.chart.markers = huts } }
            }
        }
    }
    private var settleWork: DispatchWorkItem?
    /// Camera moved: once it settles, refine the in-view part of the route.
    func cameraChanged() {
        settleWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.cameraSettled() }
        settleWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    private func cameraSettled() {
        if closed { return }
        if terrain.gestures.active { cameraChanged(); return }
        let state = controller.state
        if state.drawing || state.dragging || state.points.count < 2 || state.points != profilePoints || !profileDetail { return }
        if (focusBounds()?.stamp() ?? "overview") != profileFocus { requestProfile(state.points, true, false) }
    }
    func newRoute() { dismissDrawer(); controller.newRoute() }
    private func fitOpened() {
        let state = controller.state
        var all = state.points
        for id in state.opened where id != state.id { if let p = passive[id] { all += p } }
        terrain.focus(all)
        fitOpenedPending = state.opened.contains { $0 != state.id && passive[$0] == nil }
    }
    private func report(_ result: RouteEditor.Result) {
        switch result {
        case .tooClose: toast("Place the next point at least 5 m away.")
        case .outsideNz: toast("Choose a point in New Zealand.")
        case .limit: toast("This route has reached 2,000 points.")
        default: break
        }
    }

    // ---- Taps while drawing ----
    private func mapTap(_ x: Double, _ y: Double, _ index: Int) {
        let state = controller.state
        if index >= 0 && state.drawing { controller.select(index); return }
        if !state.drawing { onIdleTap(x, y); return }
        let epoch = state.revision
        let insertion = nearestSegment(x, y)
        // On or near a hut (its dot or its name): the point locks onto the hut.
        if let hut = hutAt(x, y) { if insertion >= 0 { report(controller.insert(insertion, hut.1)) } else { follow(hut.1, hut: true) }; return }
        guard let hit = terrain.pick(x, y) else { toast("Terrain is still loading here."); return }
        if controller.state.drawing && controller.state.revision == epoch {
            let point = Coordinate(hit.0, hit.1)
            if insertion < 0 { follow(point) } else { report(controller.insert(insertion, point)) }
        }
    }
    private func nearestSegment(_ x: Double, _ y: Double) -> Int {
        let v = terrain.projected
        var best = pow(12 * terrain.pixelScaleValue, 2), found = -1
        let n = v.count / 3
        if n < 2 { return -1 }
        for i in 0..<(n - 1) {
            if v[i * 3 + 2] == 0 || v[(i + 1) * 3 + 2] == 0 { continue }
            let ax = Double(v[i * 3]), ay = Double(v[i * 3 + 1]), dx = Double(v[(i + 1) * 3]) - ax, dy = Double(v[(i + 1) * 3 + 1]) - ay
            let length = dx * dx + dy * dy
            if length == 0 { continue }
            let t = ((x - ax) * dx + (y - ay) * dy) / length
            if t <= 0 || t >= 1 { continue }
            let d = pow(x - ax - dx * t, 2) + pow(y - ay - dy * t, 2)
            if d < best { best = d; found = i }
        }
        return found
    }
    /// How close (metres) a tap must be to a track to follow it: a finger's width, 10 to 150 m.
    private func reach(_ at: Coordinate) -> Double {
        let metresPerDp = 40_075_016.686 * cos(at.latitude * 0.017453292519943295) / (512.0 * pow(2.0, terrain.pose.zoom))
        return (PlannerUi.FOLLOW_DP * metresPerDp).coerceIn(10.0, 150.0)
    }
    private struct Tap { let at: Coordinate; let reach: Double; let hut: Bool }
    private var taps: [Tap] = []
    private var following = false, followToken = 0
    private func follow(_ to: Coordinate, hut: Bool = false) { taps.append(Tap(at: to, reach: hut ? PlannerUi.HUT_REACH_METERS : reach(to), hut: hut)); nextTap() }
    /// Each tap close to a track is reached from the route's last point along the tracks;
    /// any other tap is a straight line.
    private func nextTap() {
        if following || closed || taps.isEmpty { return }
        let tap = taps.removeFirst()
        let state = controller.state
        if !state.drawing { taps.removeAll(); return }
        guard let from = state.points.last else { report(controller.append(tap.at)); nextTap(); return }
        let epoch = state.revision
        followToken += 1; let token = followToken
        following = true; onFollowing(true)
        let finish: ([Coordinate]?) -> Void = { [weak self] way in
            guard let self = self, token == self.followToken, self.following else { return }
            self.following = false; self.onFollowing(false)
            let now = self.controller.state
            if self.closed || !now.drawing || now.revision != epoch { self.taps.removeAll(); return }
            if let w = way, w.count >= 2 { self.report(self.controller.appendPath(tap.hut ? w + [tap.at] : w)) } else { self.report(self.controller.append(tap.at)) }
            self.nextTap()
        }
        trackWay(from, tap.at, tap.reach, finish)
        // The map's tracks not to hand at all (no connection): a straight line.
        DispatchQueue.main.asyncAfter(deadline: .now() + PlannerUi.FOLLOW_WAIT) { finish(nil) }
    }

    // ---- Dragging a waypoint along the tracks ----
    private let dragWork = DispatchQueue(label: "RazorbackWaypointDrag", qos: .userInitiated)
    private var dragGraph: TrackFollow.Graph?, dragToken = 0, dragMoves = 0, dragAt: Coordinate?
    private let dragLock = NSLock()
    private var dragLatest = 0
    private func startDrag() {
        dragToken += 1; let token = dragToken; dragGraph = nil; dragAt = nil
        guard let (prev, next) = controller.dragNeighbours() else { return }
        let state = controller.state
        guard let here = state.points.getOrNull(state.selected) else { return }
        trackGraph([prev, here, next].compactMap { $0 }, here) { [weak self] g in
            guard let self = self, token == self.dragToken, self.controller.state.dragging else { return }
            self.dragGraph = g; if let p = self.dragAt { self.dragTo(p) }
        }
    }
    private func dragTo(_ p: Coordinate) {
        dragAt = p
        guard let graph = dragGraph else { controller.previewDrag(p); return }
        guard let (prev, next) = controller.dragNeighbours() else { return }
        let r = reach(p), token = dragToken
        dragMoves += 1; let move = dragMoves
        dragLock.lock(); dragLatest = move; dragLock.unlock()
        dragWork.async { [weak self] in
            guard let self = self else { return }
            self.dragLock.lock(); let latest = self.dragLatest; self.dragLock.unlock()
            if latest != move { return }
            let d = TrackFollow.drag(graph, prev, p, next, r)
            DispatchQueue.main.async {
                self.dragLock.lock(); let still = self.dragLatest == move; self.dragLock.unlock()
                if token == self.dragToken && still && self.controller.state.dragging { self.controller.previewReroute(d.before, d.after) }
            }
        }
    }
    private func endDrag(_ done: Bool) {
        let graph = dragGraph, p = dragAt
        dragToken += 1; dragMoves += 1; dragLock.lock(); dragLatest = dragMoves; dragLock.unlock(); dragGraph = nil; dragAt = nil
        if !done { controller.cancelDrag(); return }
        // The final place, worked out now (a move still on its way would be dropped).
        if let g = graph, let p = p, let (prev, next) = controller.dragNeighbours() {
            let d = TrackFollow.drag(g, prev, p, next, reach(p)); controller.previewReroute(d.before, d.after)
        }
        controller.finishDrag()
    }

    // ---- Lines on the map: this route, other open routes, a tapped track ----
    private func syncRoutes() {
        let state = controller.state
        var paths: [([Coordinate], Int32, Int32)] = [(state.points, Int32(bitPattern: 0xFFE87944), Int32(state.selected))]
        for key in state.opened where key != state.id {
            if let points = passive[key] { paths.append((points, Int32(bitPattern: 0xE6518999), -1)) }
            else if loading.insert(key).inserted {
                controller.loadOther(key) { [weak self] route in
                    guard let self = self else { return }
                    self.loading.remove(key)
                    if !self.closed, let r = route, self.controller.state.opened.contains(key) { self.passive[key] = r.points; self.syncRoutes(); if self.fitOpenedPending { self.fitOpened() } }
                }
            }
        }
        // The map draws at most 2,000 points a line: long walks are simplified for drawing only.
        if let l = trackLine { paths.append((DocTracks.simplify(l), trackPart != nil ? PlannerUi.trackDim : PlannerUi.trackColor, -1)) }
        if let l = trackPart { paths.append((DocTracks.simplify(l), PlannerUi.trackColor, -1)) }
        let same = paths.count == lastPaths.count && zip(paths, lastPaths).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
        if !same || state.shape != lastShape { lastPaths = paths; lastShape = state.shape; terrain.routes(paths, state.shape) }
    }
    /// [points] highlighted; [part] (a section of it) brighter, the rest dimmed.
    func highlightTrack(_ points: [Coordinate]?, _ part: [Coordinate]? = nil) {
        let p = part.flatMap { $0.count >= 2 ? $0 : nil }
        if trackLine == points && trackPart == p { return }
        trackLine = points.flatMap { $0.count >= 2 ? $0 : nil }; trackPart = p; syncRoutes()
    }
    /// Sizes the map for the route sheet again (after the track sheet closes).
    func relayout() { sheet.refresh() }

    // ---- The routes menu: search and saved routes ----
    private var drawer: UIView?
    /// Opens the offline maps bar (OfflineUi.startRegion).
    var onOffline: () -> Void = {}
    /// Saved regions left unfinished, flagged beside "Download offline region".
    private var unfinished = 0
    private weak var unfinishedView: UILabel?
    func setUnfinished(_ count: Int) { unfinished = count; showUnfinished() }
    private func showUnfinished() {
        guard let v = unfinishedView else { return }
        v.isHidden = unfinished <= 0; v.text = "⚠ \(unfinished)"
        v.accessibilityLabel = "\(unfinished) unfinished offline region\(unfinished == 1 ? "" : "s"), listed above"
    }
    /// Fills the drawer's saved-regions section under the routes (OfflineUi).
    var savedRegions: (UIStackView, @escaping () -> Void) -> Void = { _, _ in }
    private weak var drawerList: UIStackView?
    private var drawerCards: [String: Card] = [:]
    private var combineSelection: [String: Bool] = [:], combineOrder: [String] = []
    private var combiningPending = false
    private weak var combineButton: UIButton?, closeAllButton: UIButton?
    private final class Card { let view: UIStackView, check: CheckBox, name: UILabel, thumb: DrawnView, summary: UILabel, open: UIButton, close: UIButton, order: UIButton; var points: [Coordinate] = []
        init(_ view: UIStackView, _ check: CheckBox, _ name: UILabel, _ thumb: DrawnView, _ summary: UILabel, _ open: UIButton, _ close: UIButton, _ order: UIButton) {
            self.view = view; self.check = check; self.name = name; self.thumb = thumb; self.summary = summary; self.open = open; self.close = close; self.order = order
        }
    }
    private func loadSearch() {
        if placeSearch != nil { return }
        files.async { [weak self] in
            guard let self = self else { return }
            let s = PlaceSearch.get(self.loader.assets)
            DispatchQueue.main.async { self.placeSearch = self.placeSearch ?? s; if !self.searchQuery.isBlank { self.runSearch() } }
        }
    }
    @discardableResult func dismissDrawer() -> Bool {
        guard let view = drawer else { return false }
        view.removeFromSuperview(); drawer = nil; searchResults = nil; routesContent = []; searchWork?.cancel(); drawerCards.removeAll()
        return true
    }
    /// Drawer actions: orange text links.
    private func link(_ text: String, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .custom); b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.font(15); b.setTitleColor(NativeUi.link, for: .normal)
        b.contentHorizontalAlignment = .leading; b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 18); b.action = action
        return b
    }
    func showRoutes() {
        if drawer != nil { dismissDrawer(); return }
        let overlay = UIView(); overlay.tag = NativeSheet.FRONT
        let shade = UIControl(); shade.backgroundColor = NativeUi.rgb(16, 40, 35, 40)
        shade.addTarget(self, action: #selector(shadeTapped), for: .touchUpInside)
        overlay.pin(shade, top: 0, leading: 0, bottom: 0, trailing: 0)
        // A compact floating card, as Capacitor's mobile sidebar.
        let sidebar = UIView(); sidebar.backgroundColor = NativeUi.paper; sidebar.layer.cornerRadius = 14; sidebar.layer.borderWidth = 1; sidebar.layer.borderColor = NativeUi.line.cgColor
        sidebar.elevate(12)
        let column = NativeUi.column()
        sidebar.pin(column, top: 4, leading: 14, bottom: 10, trailing: 14)
        // Search (places, huts, tracks) with the close button.
        let top = NativeUi.row(spacing: 4)
        let field = UITextField(); field.placeholder = "Search places, huts, tracks"; field.font = NativeUi.font(14); field.textColor = NativeUi.ink
        field.attributedPlaceholder = NSAttributedString(string: "Search places, huts, tracks", attributes: [.foregroundColor: NativeUi.hint])
        field.backgroundColor = NativeUi.chip; field.layer.cornerRadius = 10; field.layer.borderWidth = 1; field.layer.borderColor = NativeUi.line.cgColor
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1)); field.leftViewMode = .always
        field.clearButtonMode = .whileEditing; field.returnKeyType = .search; field.text = searchQuery; field.delegate = self
        field.accessibilityLabel = "Search places, huts and tracks"
        field.addTarget(self, action: #selector(searchChanged(_:)), for: .editingChanged)
        field.heightAnchor.constraint(equalToConstant: 40).isActive = true
        top.addArrangedSubview(field)
        let close = ActionButton(type: .system); close.setTitle("✕", for: .normal); close.titleLabel?.font = NativeUi.font(18); close.setTitleColor(NativeUi.muted, for: .normal)
        close.accessibilityLabel = "Close saved routes"; close.action = { [weak self] in self?.root.endEditing(true); self?.dismissDrawer() }
        close.widthAnchor.constraint(equalToConstant: 40).isActive = true; close.heightAnchor.constraint(equalToConstant: 40).isActive = true
        top.addArrangedSubview(close)
        let topWrap = UIView(); topWrap.pin(top, top: 8, leading: 0, bottom: 2, trailing: 0); column.addArrangedSubview(topWrap)
        let headingLabel = NativeUi.text("Saved routes", 17, bold: true)
        let headingWrap = UIView(); headingWrap.pin(headingLabel, top: 10, leading: 0, bottom: 6, trailing: 0); column.addArrangedSubview(headingWrap)
        let importButton = NativeUi.button("Import GPX") { [weak self] in self?.dismissDrawer(); self?.importGpx() }; importButton.titleLabel?.font = NativeUi.font(13)
        column.addArrangedSubview(importButton)
        let gap = NativeUi.space(6); column.addArrangedSubview(gap)
        let createButton = NativeUi.button("＋  Create new") { [weak self] in self?.newRoute() }; createButton.titleLabel?.font = NativeUi.font(13)
        column.addArrangedSubview(createButton)
        let list = NativeUi.column(); drawerList = list
        let results = NativeUi.column(); results.isHidden = true; searchResults = results
        let scroll = UIScrollView(); let inner = NativeUi.column()
        // Saved offline regions, under the saved routes.
        let regions = NativeUi.column()
        inner.addArrangedSubview(results); inner.addArrangedSubview(list); inner.addArrangedSubview(regions)
        scroll.pin(inner, top: 0, leading: 0, bottom: 0, trailing: 0); inner.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        column.addArrangedSubview(scroll)
        savedRegions(regions) { [weak self] in self?.dismissDrawer() }
        let offlineButton = NativeUi.button("Download offline region", primary: true) { [weak self] in self?.dismissDrawer(); self?.onOffline() }
        offlineButton.titleLabel?.font = NativeUi.font(13)
        // Beside it, a small warning while saved regions are unfinished (they are listed above).
        let warning = NativeUi.text("", 12, color: NativeUi.orange, bold: true); warning.textAlignment = .center
        warning.setContentHuggingPriority(.required, for: .horizontal); warning.setContentCompressionResistancePriority(.required, for: .horizontal)
        unfinishedView = warning; showUnfinished()
        let offlineRow = NativeUi.row(spacing: 8); offlineRow.alignment = .fill
        offlineRow.addArrangedSubview(offlineButton); offlineRow.addArrangedSubview(warning)
        let offlineWrap = UIView(); offlineWrap.pin(offlineRow, top: 8, leading: 0, bottom: 0, trailing: 0)
        column.addArrangedSubview(offlineWrap)
        routesContent = [headingWrap, importButton, gap, createButton, list, regions, offlineWrap]
        loadSearch()
        let width = min(300, root.bounds.width - 64)
        overlay.pin(sidebar, top: 10, leading: 10, bottom: 10, width: width, guide: overlay.safeAreaLayoutGuide)
        // In front of the route bar and summaries (as the layers panel).
        root.pin(overlay, top: 0, leading: 0, bottom: 0, trailing: 0)
        root.bringSubviewToFront(overlay)
        drawer = overlay; renderDrawer(); if !searchQuery.isBlank { runSearch() }
    }
    @objc private func shadeTapped() { root.endEditing(true); dismissDrawer() }
    @objc private func searchChanged(_ field: UITextField) {
        searchQuery = field.text ?? ""
        searchWork?.cancel(); let w = DispatchWorkItem { [weak self] in self?.runSearch() }
        searchWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
    private func runSearch() {
        let query = searchQuery
        guard let list = searchResults else { return }
        if query.isBlank { list.arrangedSubviews.forEach { $0.removeFromSuperview() }; list.isHidden = true; routesContent.forEach { $0.isHidden = false }; return }
        list.isHidden = false; routesContent.forEach { $0.isHidden = true }
        guard let engine = placeSearch else {
            list.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let w = UIView(); w.pin(NativeUi.text("Loading place names…", 13, color: NativeUi.muted), top: 10, leading: 0, bottom: 10, trailing: 0); list.addArrangedSubview(w)
            loadSearch(); return
        }
        let near = Coordinate(terrain.pose.longitude, terrain.pose.latitude)
        let extra = extraResults(query, near)
        files.async { [weak self] in
            let results = Array((extra + engine.search(query, near)).prefix(30))
            DispatchQueue.main.async { guard let self = self, self.searchQuery == query, self.searchResults === list else { return }; self.showResults(list, results) }
        }
    }
    private func showResults(_ list: UIStackView, _ results: [PlaceSearch.Result]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if results.isEmpty { let w = UIView(); w.pin(NativeUi.text("No places, huts or tracks found.", 13, color: NativeUi.muted), top: 10, leading: 0, bottom: 10, trailing: 0); list.addArrangedSubview(w); return }
        for result in results {
            let place = result.place
            let row = TapRow { [weak self] in
                guard let self = self else { return }
                self.root.endEditing(true); self.dismissDrawer()
                let point = Coordinate(place.longitude, place.latitude)
                self.terrain.focus([point], maximumZoom: PlaceSearch.zoom(place.kind))
                if !self.onPlace(place) { self.terrain.inspect(point); DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.terrain.inspect(nil) } }
            }
            row.accessibilityLabel = "\(PlaceSearch.label(place.kind)) \(place.name)"; row.isAccessibilityElement = true
            let col = NativeUi.column()
            let name = NativeUi.text(place.name, 14, bold: true); name.numberOfLines = 2; col.addArrangedSubview(name)
            let km = result.distanceKm
            let distance = km < 1 ? "\(Int((km * 1000).rounded())) m away" : km < 100 ? String(format: "%.1f km away", km) : "\(Int(km.rounded())) km away"
            let detail = NativeUi.text([PlaceSearch.label(place.kind), place.detail, distance].filter { !$0.isBlank }.joined(separator: " · "), 11.5, color: NativeUi.detail); detail.numberOfLines = 2
            col.addArrangedSubview(detail)
            if !place.link.isBlank {
                let page = link("DOC page") { if let u = URL(string: place.link) { UIApplication.shared.open(u) } }
                page.titleLabel?.font = NativeUi.font(12.5); page.heightAnchor.constraint(equalToConstant: 30).isActive = true
                col.addArrangedSubview(page)
            }
            row.pin(col, top: 8, leading: 2, bottom: 8, trailing: 2)
            list.addArrangedSubview(row); list.addArrangedSubview(NativeUi.divider())
        }
    }
    private func thumbnail() -> DrawnView {
        var points: [Coordinate] = []
        let view = DrawnView { c, b in
            guard !points.isEmpty else { return }
            let r = 0.017453292519943295
            let west = points.map { $0.longitude }.min()!, east = points.map { $0.longitude }.max()!
            let ys = points.map { asinh(tan($0.latitude * r)) }; let south = ys.min()!, north = ys.max()!
            let lonSpan = (east - west) * r
            let scale = min(Double(max(1, b.width - 12)) / max(1e-10, lonSpan), Double(max(1, b.height - 12)) / max(1e-10, north - south))
            let path = UIBezierPath()
            var first = CGPoint.zero, last = CGPoint.zero
            for (i, p) in points.enumerated() {
                let x = Double(b.width) / 2 + (p.longitude - (west + east) / 2) * r * scale, y = Double(b.height) / 2 - (ys[i] - (north + south) / 2) * scale
                let pt = CGPoint(x: x, y: y)
                if i == 0 { path.move(to: pt); first = pt } else { path.addLine(to: pt) }
                last = pt
            }
            NativeUi.rgb(196, 96, 45).setStroke(); path.lineWidth = 2; path.lineJoinStyle = .round; path.lineCapStyle = .round; path.stroke()
            NativeUi.rgb(72, 115, 88).setFill(); c.fillEllipse(in: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6))
            NativeUi.rgb(232, 121, 68).setFill(); c.fillEllipse(in: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6))
        }
        view.accessibilityHint = ""
        thumbData[ObjectIdentifier(view)] = { [weak view] in points = $0; view?.setNeedsDisplay() }
        return view
    }
    private var thumbData: [ObjectIdentifier: ([Coordinate]) -> Void] = [:]
    private func renderDrawer() {
        guard let list = drawerList else { return }
        let state = controller.state
        let ids = Set(state.records.map { $0.id })
        combineSelection = combineSelection.filter { ids.contains($0.key) }; combineOrder = combineOrder.filter { ids.contains($0) }
        if list.arrangedSubviews.isEmpty {
            list.addArrangedSubview(NativeUi.space(8))
            let combine = link("Combine selected") { [weak self] in
                guard let self = self, self.combineOrder.count >= 2 else { return }
                let order = self.combineOrder.map { ($0, self.combineSelection[$0] ?? false) }
                self.dismissDrawer(); self.combiningPending = true; self.controller.combine(order)
            }
            combineButton = combine; list.addArrangedSubview(combine)
            let closeAll = link("Close all routes") { [weak self] in self?.controller.closeAll() }
            closeAllButton = closeAll; list.addArrangedSubview(closeAll)
        }
        for (id, card) in drawerCards where !ids.contains(id) { card.view.removeFromSuperview(); drawerCards[id] = nil }
        for (index, row) in state.records.enumerated() {
            let card = drawerCards[row.id] ?? makeCard(row)
            drawerCards[row.id] = card
            let position = index + 3
            if list.arrangedSubviews.getOrNull(position) !== card.view { card.view.removeFromSuperview(); list.insertArrangedSubview(card.view, at: min(position, list.arrangedSubviews.count)) }
            card.name.text = row.name; card.check.accessibilityLabel = "Select \(row.name) for combining"; card.check.isChecked = combineSelection[row.id] != nil
            card.summary.text = "\(PlannerUi.formatDistance(row.lengthMeters)) · \(row.pointCount) waypoints"
            card.open.setTitle(state.id == row.id ? "Editing" : "Open", for: .normal); card.close.isHidden = !state.opened.contains(row.id)
            card.order.isHidden = combineSelection[row.id] == nil
            card.order.setTitle("Join \((combineOrder.firstIndex(of: row.id) ?? 0) + 1) · Direction: " + (combineSelection[row.id] == true ? "reversed" : "original"), for: .normal)
            if let p = passive[row.id] { thumbData[ObjectIdentifier(card.thumb)]?(p) }
            else if loading.insert(row.id).inserted {
                controller.loadOther(row.id) { [weak self] route in
                    guard let self = self else { return }
                    self.loading.remove(row.id)
                    if !self.closed, let r = route {
                        let points = self.controller.state.id == row.id ? self.controller.state.points : r.points
                        self.passive[row.id] = points
                        if let c = self.drawerCards[row.id] { self.thumbData[ObjectIdentifier(c.thumb)]?(points) }
                        self.syncRoutes(); if self.fitOpenedPending { self.fitOpened() }
                    }
                }
            }
        }
        // As Capacitor: list tools appear only when they apply.
        if let c = combineButton { c.setTitle("Combine selected (\(combineOrder.count))", for: .normal); c.isEnabled = combineOrder.count >= 2; c.alpha = c.isEnabled ? 1 : 0.45; c.isHidden = combineOrder.isEmpty }
        closeAllButton?.isHidden = state.opened.count <= 1
    }
    private func makeCard(_ row: RouteSummary) -> Card {
        let id = row.id
        let view = NativeUi.column()
        let heading = NativeUi.row(spacing: 8)
        let thumb = thumbnail(); thumb.backgroundColor = NativeUi.chip; thumb.layer.cornerRadius = 8; thumb.layer.borderWidth = 1; thumb.layer.borderColor = NativeUi.line.cgColor; thumb.clipsToBounds = true
        thumb.widthAnchor.constraint(equalToConstant: 50).isActive = true; thumb.heightAnchor.constraint(equalToConstant: 42).isActive = true
        thumb.accessibilityLabel = "Route preview for \(row.name)"
        heading.addArrangedSubview(thumb)
        let details = NativeUi.column()
        let checkRow = NativeUi.row(spacing: 2)
        let check = CheckBox(); check.widthAnchor.constraint(equalToConstant: 30).isActive = true
        let name = NativeUi.text(row.name, 13.5, bold: true); name.numberOfLines = 2
        checkRow.addArrangedSubview(check); checkRow.addArrangedSubview(name)
        details.addArrangedSubview(checkRow)
        let summaryLabel = NativeUi.text("", 11.5, color: NativeUi.detail); details.addArrangedSubview(summaryLabel)
        heading.addArrangedSubview(details)
        let headWrap = UIView(); headWrap.pin(heading, top: 10, leading: 0, bottom: 0, trailing: 0); view.addArrangedSubview(headWrap)
        check.onChange = { [weak self] checked in
            guard let self = self else { return }
            if checked { self.combineSelection[id] = false; if !self.combineOrder.contains(id) { self.combineOrder.append(id) } }
            else { self.combineSelection[id] = nil; self.combineOrder.removeAll { $0 == id } }
            self.renderDrawer()
        }
        let actions = NativeUi.row(spacing: 0)
        // Opening a route closes the menu so the route is visible.
        let open = link("Open") { [weak self] in self?.fitOpenedPending = true; self?.controller.open(id); self?.dismissDrawer() }
        let close = link("Close") { [weak self] in self?.controller.closeOther(id) }
        let rename = link("Rename") { [weak self] in if let r = self?.controller.state.records.first(where: { $0.id == id }) { self?.renameRoute(r) } }
        let delete = link("Delete") { [weak self] in if let r = self?.controller.state.records.first(where: { $0.id == id }) { self?.deleteRoute(r) } }
        for a in [open, close, rename, delete] { a.titleLabel?.font = NativeUi.font(13); a.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 14); a.heightAnchor.constraint(equalToConstant: 36).isActive = true; actions.addArrangedSubview(a) }
        actions.addArrangedSubview(UIView())
        let actionsWrap = UIView(); actionsWrap.pin(actions, top: 2, leading: 0, bottom: 0, trailing: 0); view.addArrangedSubview(actionsWrap)
        let order = link("") { [weak self] in guard let self = self else { return }; self.combineSelection[id] = !(self.combineSelection[id] ?? false); self.renderDrawer() }
        view.addArrangedSubview(order)
        view.addArrangedSubview(NativeUi.divider())
        return Card(view, check, name, thumb, summaryLabel, open, close, order)
    }
    private func renameRoute(_ route: RouteSummary) {
        guard let host = root.window?.rootViewController else { return }
        let dialog = UIAlertController(title: "Rename route", message: nil, preferredStyle: .alert)
        dialog.addTextField { $0.text = route.name; $0.delegate = self }
        dialog.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        dialog.addAction(UIAlertAction(title: "Save name", style: .default) { [weak self, weak dialog] _ in
            do { try self?.controller.rename(route.id, dialog?.textFields?.first?.text ?? "") } catch { self?.toast("\(error)") }
        })
        host.present(dialog, animated: true)
    }
    private func deleteRoute(_ route: RouteSummary) {
        guard let host = root.window?.rootViewController else { return }
        let dialog = UIAlertController(title: nil, message: "Delete \(route.name)?", preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        dialog.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in self?.controller.delete(route.id) })
        host.present(dialog, animated: true)
    }

    // ---- GPX ----
    private var exporting = false
    private func importGpx() {
        guard let host = root.window?.rootViewController else { return }
        let types: [UTType] = [UTType(filenameExtension: "gpx") ?? .xml, .xml, .data]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self; exporting = false
        host.present(picker, animated: true)
    }
    private func gpxFile(_ name: String, _ points: [Coordinate]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("route-share", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(GpxCodec.exportName(name))
        try GpxCodec.encode(name, points).write(to: url, options: .atomic)
        return url
    }
    private func exportGpx() {
        let state = controller.state
        if state.points.count < 2 { toast("Add at least two waypoints first."); return }
        guard let host = root.window?.rootViewController else { return }
        do {
            let url = try gpxFile(state.name, state.points)
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            picker.delegate = self; exporting = true
            host.present(picker, animated: true)
        } catch { toast("GPX could not be prepared.") }
    }
    @objc private func shareGpx(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let state = controller.state
        if state.points.count < 2 { toast("Add at least two waypoints first."); return }
        guard let host = root.window?.rootViewController else { return }
        do {
            let url = try gpxFile(state.name, state.points)
            let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = g.view
            host.present(share, animated: true)
        } catch { toast("GPX could not be prepared for sharing.") }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if exporting { toast("GPX saved"); return }
        guard let url = urls.first else { return }
        files.async { [weak self] in
            do {
                let data = try Data(contentsOf: url)
                let route = try GpxCodec.decode(data, url.lastPathComponent)
                DispatchQueue.main.async { if self?.closed == false { self?.controller.importRoute(route) } }
            } catch { DispatchQueue.main.async { self?.toast((error as? LocalizedError)?.errorDescription ?? "GPX could not be opened") } }
        }
    }
    /// A route made elsewhere (a Te Araroa section): imported as a new route.
    func importLine(_ name: String, _ points: [Coordinate]) { controller.importRoute(GpxCodec.Imported(name: name, points: points)) }
    /// The route bar opening (other bottom bars close).
    var onRouteSheet: () -> Void = {}
    private var routeSheetOpen = false
    /// Closes the route bar (the route stays saved; the routes drawer opens it again).
    func closeRoute() {
        if controller.state.drawing { controller.drawing(false) }
        if controller.state.id != nil || !controller.state.points.isEmpty { controller.unload() }
    }
    func back() -> Bool {
        if dismissDrawer() { return true }
        if controller.state.drawing { controller.drawing(false); return true }
        if controller.state.id != nil || !controller.state.points.isEmpty { controller.unload(); return true }
        return false
    }
    func pause() { controller.cancelDrag(); controller.flush(); loader.cancelProfile(); profileDirty = true }
    func resume() { if profileDirty { controller.drawing(controller.state.drawing) } }
}
