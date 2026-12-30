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
    let sheet: NativeSheet
    private let title = UITextField()
    private let summary = NativeUi.text("", 12)
    /// At the start of the sheet's grip row: "Saving…" while a change is stored, then "✓ Saved".
    private var saveLabel: UILabel { sheet.status }
    private static let SAVED_GREEN = NativeUi.rgb(46, 139, 78)
    private func showSaveLabel() {
        let st = controller.state
        let (text, color): (String, UIColor)
        if st.points.isEmpty { (text, color) = ("", NativeUi.muted) }
        else if st.error != nil || st.saveState == .error { (text, color) = ("Not saved", NativeUi.orange) }
        else if st.saveState == .saving { (text, color) = ("Saving…", NativeUi.muted) }
        else if st.saveState == .saved { (text, color) = ("✓ Saved", PlannerUi.SAVED_GREEN) }
        else { (text, color) = ("", NativeUi.muted) }
        if saveLabel.text != text { saveLabel.text = text; if !text.isEmpty { UIAccessibility.post(notification: .announcement, argument: text) } }
        saveLabel.textColor = color; saveLabel.font = NativeUi.font(11, bold: color == PlannerUi.SAVED_GREEN)
        let hidden = text.isEmpty
        if saveLabel.isHidden != hidden { saveLabel.isHidden = hidden }
        sheet.statusChanged()
    }
    private let chart = ElevationProfileView()
    private let tools = UIStackView()
    private var edit: UIButton!, undo: UIButton!, delete: UIButton!, compare: UIButton!, waypoint: UIButton!
    private var editPrimary: Bool?
    /// Adds the route (or the section chosen on its graph) to Compare and opens it.
    var onCompare: (String, [Coordinate], (Double, Double)?) -> Void = { _, _, _ in }
    private func syncCompare() {
        guard let compare = compare else { return }
        let state = controller.state
        if compare.isHidden != state.drawing { compare.isHidden = state.drawing }
        compare.isEnabled = state.points.count >= 2
        let t = CompareStore.label(section: chart.chosen() != nil)
        if compare.title(for: .normal) != t { compare.setTitle(t, for: .normal) }
    }
    private let stats = ["Distance", "Ascent", "Descent", "Highest"].map { TrackSheet.StatLabel($0) }
    private let statRow = UIStackView()
    private let heading = UIView()
    private let spacer = UIView()
    private let toolsWrap = UIView()
    private var toolsDrawing = false
    /// While drawing, the tools sit right under the name, so the bar's lowest stop keeps them.
    private func placeTools(_ drawing: Bool) {
        let content = sheet.content
        toolsWrap.removeFromSuperview()
        if drawing { content.insertArrangedSubview(toolsWrap, at: 0); content.setCustomSpacing(8, after: toolsWrap) }
        else if let i = content.arrangedSubviews.firstIndex(of: spacer) { content.insertArrangedSubview(toolsWrap, at: i + 1) }
        sheet.peekContent = drawing ? { [weak self] in (self?.tools.bounds.height ?? 0) > 0 ? (self?.tools.bounds.height ?? 0) + 16 : 48 } : { nil }
        sheet.peekView = { [weak self] in self?.toolsWrap }
    }
    private let rangeBadges: [UILabel]
    // Wiring (MainActivity).
    var onIdleTap: (Double, Double) -> Void = { _, _ in }
    /// Taps before onIdleTap (the ruler, a point card): true when taken.
    var interceptTap: ((Double, Double) -> Bool)?
    /// Lines drawn with the routes (the ruler, a recording).
    private var extraPaths: [([Coordinate], Int32, Int32)] = []
    func overlayPaths(_ paths: [([Coordinate], Int32, Int32)]) {
        if paths.count == extraPaths.count && zip(paths, extraPaths).allSatisfy({ $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }) { return }
        extraPaths = paths; syncRoutes()
    }
    /// Saved waypoints in the Routes tab (FieldUi fills it).
    var savedWaypoints: (UIStackView, @escaping () -> Void) -> Void = { _, _ in }
    /// Create new: the list of things to make (route, track, waypoint, offline map, import, measure).
    lazy var onCreateNew: (UIView) -> Void = { [weak self] _ in self?.newRoute() }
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
    /// The open track's line with the heights along it, for its gradient.
    private var trackHeights: ([Coordinate], [NativeGeo.ProfilePoint])?
    func trackHeights(_ line: [Coordinate], _ values: [NativeGeo.ProfilePoint]) { trackHeights = (line, values); syncRoutes() }
    /// Where the shown part of the track ([trackPart]) is along it.
    var trackSpans: () -> [(Double, Double)] = { [] }
    /// Whether a line on the map is in its gradient's colours (their key shows then).
    var onGradient: (Bool) -> Void = { _ in }
    private var painted: Steepness.Painted?, lastPainted: Steepness.Painted?
    private var paintedFrom: (line: [Coordinate], values: [NativeGeo.ProfilePoint], spans: [(Double, Double)])?
    /// The open track's or route's gradient, or nil (not ticked in Map layers, or no heights yet).
    private func gradient() -> Steepness.Painted? {
        if !loader.mapSettings.state.gradient { return nil }
        let state = controller.state, line: [Coordinate], values: [NativeGeo.ProfilePoint]
        if let t = trackLine { guard let h = trackHeights, h.0 == t else { return nil }; (line, values) = h }
        else { if state.dragging || state.points.count < 2 || profilePoints != state.points { return nil }; (line, values) = (state.points, drawn) }
        let spans = trackLine != nil && trackPart != nil ? trackSpans() : []
        if let f = paintedFrom, f.line == line, f.values == values, f.spans.elementsEqual(spans, by: ==) { return painted }
        paintedFrom = (line, values, spans); painted = Steepness.paint(line, values, spans)
        return painted
    }
    /// Track gradient ticked or unticked in Map layers.
    func gradientChanged() { chart.gradient = loader.mapSettings.state.gradient; syncRoutes() }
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
        // The name box ("Saving…" / "✓ Saved" sits at its right end while the bar is raised).
        title.backgroundColor = NativeUi.surface; title.layer.cornerRadius = 4; title.layer.borderWidth = 1; title.layer.borderColor = NativeUi.line.cgColor
        title.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1)); title.leftViewMode = .always; title.returnKeyType = .done
        title.delegate = self; title.accessibilityLabel = "Route name"
        title.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        // The name and "✓ Saved" are on the grip row at both stops; a tap on the name renames
        // the route (its box focused, the keyboard up). The old name box is not shown.
        sheet.onRename = { [weak self] in
            guard let self = self else { return }
            let now = self.controller.state.name.trimmingCharacters(in: .whitespaces)
            Popups.input("Rename route", now == "Untitled route" ? "" : now, max: 80) { [weak self] name in
                self?.controller.name(name); self?.controller.flush()
            }
        }
        statRow.axis = .horizontal; statRow.distribution = .fillEqually; statRow.spacing = 8; statRow.alignment = .top
        for s in stats { s.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true; statRow.addArrangedSubview(s) }
        sheet.content.addArrangedSubview(statRow)
        timingRow.axis = .horizontal; timingRow.distribution = .fillEqually; timingRow.spacing = 8; timingRow.alignment = .top; timingRow.isHidden = true
        for s in timing { s.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true; timingRow.addArrangedSubview(s) }
        sheet.content.addArrangedSubview(timingRow)
        let metrics = OfflineUi.segments(ProfileMetric.allCases.map { $0.label }, { [weak self] in self?.metric.rawValue ?? 0 }, height: 28, size: 12.5) { [weak self] i in
            guard let self = self, let m = ProfileMetric(rawValue: i) else { return }
            self.metric = m; self.chart.metric = m
        }
        metricsWrap.pin(metrics, top: 8, leading: 0, bottom: 2, trailing: 0); metricsWrap.isHidden = true
        sheet.content.addArrangedSubview(metricsWrap)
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
        compare = tool("Compare") { [weak self] in
            guard let self = self else { return }
            let st = self.controller.state
            if st.points.count >= 2 { self.onCompare(st.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled route" : st.name, st.points, self.chart.chosen()) }
        }
        CompareStore.listen { [weak self] in self?.syncCompare() }
        // + Waypoint, in the row (not drawing): the next map tap, moved onto the route.
        waypoint = tool("+ Waypoint") { [weak self] in self?.addWaypoint() }
        waypoint.accessibilityLabel = "Add waypoint"
        // Drawing: Done (black), Undo, Export GPX, Delete point. Looking at a route: Edit,
        // Compare, + Waypoint, Export GPX (hidden ones take no room).
        for b in [edit!, undo!, compare!, waypoint!, export, delete!] { tools.addArrangedSubview(b) }
        toolsWrap.pin(tools, top: 6, leading: 0, bottom: 0, trailing: 0)
        sheet.content.addArrangedSubview(toolsWrap)
        sheet.content.addArrangedSubview(summary)
        // The compact stop shows the stats and tools whole, whatever the text size.
        sheet.compactContent = { [weak self] in
            guard let self = self, self.statRow.bounds.height > 0, self.tools.bounds.height > 0 else { return 0 }
            return self.statRow.bounds.height + (self.timingRow.isHidden ? 0 : self.timingRow.bounds.height) + 6 + self.tools.bounds.height + 10
        }
        sheet.onClose = { [weak self] in self?.controller.unload(); self?.onRouteClosed() }
        sheet.onCover = { [weak self] in self?.onMapCover($0) }
        sheet.onInset = { [weak self] in self?.onMapInset($0) }
        sheet.onSnap = { [weak self] expanded in
            self?.showSaveLabel()
            guard let self = self else { return }
            chartWrap.isHidden = !expanded; self.chartShown = expanded; self.showMetrics(); self.spacer.isHidden = expanded
            self.summary.isHidden = !(expanded && self.controller.state.drawing && !(self.summary.text ?? "").isEmpty)
            if !expanded && self.chart.rangeEnds() == nil { self.chart.clearInspection() }
            self.showWaypointButton()
        }
        for b in rangeBadges { mapHost.addSubview(b) }
        terrain.onRangeMarkers = { [weak self] points, positions in
            guard let self = self else { return }
            let scale = CGFloat(self.terrain.pixelScaleValue), origin = self.terrain.frame.origin
            for (i, badge) in self.rangeBadges.enumerated() {
                let shown = i < points.count && i * 3 + 2 < positions.count && positions[i * 3 + 2] > 0
                badge.isHidden = !shown
                if shown { badge.center = CGPoint(x: origin.x + CGFloat(positions[i * 3]) / scale, y: origin.y + CGFloat(positions[i * 3 + 1]) / scale) }
            }
        }
        // The chart draws its own readout; the map shows one cursor, or A and B.
        chart.onInspect = { [weak self] p, _ in if self?.chart.rangeEnds() == nil { self?.onProfilePoint(p.point) } }
        chart.onRange = { [weak self] _ in
            guard let self = self else { return }
            if let ends = self.chart.rangeEnds() { self.onProfilePoint(nil); self.terrain.rangeMarkers([ends.0, ends.1]) } else { self.terrain.rangeMarkers([]) }
            self.syncCompare()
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
        b.titleLabel?.font = NativeUi.buttonFont(11); b.titleLabel?.numberOfLines = 2; b.titleLabel?.textAlignment = .center
        b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.85
        b.contentEdgeInsets = UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        for c in b.constraints where c.firstAttribute == .height { c.isActive = false }
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        return b
    }
    private func toast(_ message: String) { Toast.show(terrain, message) }
    @objc private func nameChanged() { controller.name(title.text ?? "") }
    func textFieldShouldReturn(_ field: UITextField) -> Bool { field.resignFirstResponder(); return true }
    func textFieldDidEndEditing(_ field: UITextField) { if field === title { controller.flush(); showSaveLabel() } }
    func textFieldDidBeginEditing(_ field: UITextField) { if field === title { showSaveLabel() } }
    func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        ((field.text ?? "") as NSString).replacingCharacters(in: range, with: string).count <= 80
    }
    private static func formatDistance(_ m: Double) -> String { m >= 1000 ? String(format: "%.2f km", m / 1000) : "\(Int(m.rounded())) m" }

    private func changed(_ state: RouteController.State, _ change: RouteController.Change) {
        if combiningPending && change == .opened { combiningPending = false }
        else if state.error != nil && !state.busy { combiningPending = false }
        if !restoring && state.loaded {
            restoring = true
            if let old = preferences.string(forKey: "active"), state.records.contains(where: { $0.id == old }) {
                restoreId = old; DispatchQueue.main.async { [weak self] in self?.controller.open(old) }
            }
        }
        let routeOpen = state.drawing || !state.points.isEmpty || state.id != nil
        if routeOpen && !routeSheetOpen { onRouteSheet() }
        if !routeOpen { parked = false }
        routeSheetOpen = routeOpen; sheet.show(routeOpen && !parked)
        terrain.routeEditing = state.drawing; onDrawing(state.drawing)
        if state.drawing != toolsDrawing { toolsDrawing = state.drawing; placeTools(state.drawing); if sheet.lowered() { sheet.refresh() } }
        if title.text != state.name && !title.isFirstResponder { title.text = state.name }
        sheet.setTitle(state.name)
        edit.setTitle(state.drawing ? "Done" : "Edit", for: .normal); edit.isEnabled = state.loaded && !state.busy
        undo.isEnabled = state.drawing && state.canUndo && !state.busy; delete.isEnabled = state.drawing && state.selected >= 0 && !state.busy; syncCompare()
        if change != .preview && state.points != summaryPoints { summaryPoints = state.points; routeLength = NativeGeo.length(state.points) }
        showSaveLabel()
        summary.text = state.error ?? (state.points.isEmpty ? "Tap the map to add points" : "")
        summary.isHidden = !(sheet.expanded() && state.drawing && !(summary.text ?? "").isEmpty)
        if change == .opened || state.id != lastId { loadLog(state.id) } else if change != .preview { showLog() }
        if state.id != lastId { lastId = state.id; if let id = state.id { preferences.set(id, forKey: "active") } else { preferences.removeObject(forKey: "active") } }
        stats[0].value(PlannerUi.formatDistance(routeLength)); showWaypointButton()
        if let id = state.id { passive[id] = state.points }
        let keep = Set(state.records.map { $0.id }).union(state.opened)
        passive = passive.filter { keep.contains($0.key) }
        syncRoutes()
        if change == .opened && !state.points.isEmpty {
            if state.id != restoreId { if fitOpenedPending { fitOpened() } else { terrain.focus(state.points, animate: true, glide: true) } }
            restoreId = nil
        }
        if state.dragging { if change == .preview { loader.cancelProfile(); onProfilePoint(nil); profileDirty = true } }
        else if state.points != profilePoints || profileDirty {
            profileDirty = false; profilePoints = state.points; chart.data([]); drawn = []; refreshWalk(); chart.markers = []; chart.pins = []; onProfilePoint(nil); terrain.rangeMarkers([])
            for i in 1...3 { stats[i].value(nil) }
            chart.message = state.points.count >= 2 ? "Loading elevation profile…" : "Elevation will appear here"
            loader.cancelProfile()
            if state.points.count >= 2 { requestProfile(state.points, !state.drawing, true) }
        } else if !state.drawing && !profileDetail && state.points.count >= 2 {
            // Drawing shows the quick preview; finishing refines it.
            requestProfile(state.points, true, false)
        }
        if drawer != nil { renderDrawer() }
        if let key = toFollow, change == .opened || state.error != nil {
            toFollow = nil
            if state.error == nil && key == state.id && state.points.count >= 2 { DispatchQueue.main.async { [weak self] in if let self = self, !self.closed { self.onFollow() } } }
        }
    }
    // ---- A recorded route: its times, under the stats ----
    private let timing = ["Total time", "Moving time", "Avg speed", "Avg pace"].map { TrackSheet.StatLabel($0) }
    private let timingRow = UIStackView()
    private var log: TrackLog?
    private func loadLog(_ id: String?) {
        log = nil; showLog()
        guard let id = id else { return }
        files.async { [weak self] in
            let read = TrackLog.read(id)
            DispatchQueue.main.async {
                guard let self = self, !self.closed else { return }
                if self.recordings.updateValue(read != nil, forKey: id) != (read != nil) { self.syncRoutes(); if self.drawer != nil { self.renderDrawer() } }
                if self.controller.state.id == id { self.log = read; self.showLog() }
            }
        }
    }
    /// Which saved routes are recordings: drawn red, as while recording.
    private var recordings: [String: Bool] = [:]
    private func isRecording(_ id: String?) -> Bool {
        guard let id = id else { return false }
        if let known = recordings[id] { return known }
        let is_ = FileManager.default.fileExists(atPath: TrackLog.file(id).path)
        recordings[id] = is_; return is_
    }
    // ---- Its graphs: elevation, speed or steepness, chosen above the graph ----
    private var metric = ProfileMetric.elevation
    private let metricsWrap = UIView()
    private var chartShown = false
    private func showMetrics() { let hide = recorded == nil || !chartShown; if metricsWrap.isHidden != hide { metricsWrap.isHidden = hide } }
    /// Its elevation as recorded, while the line is as recorded: shown in place of the map's heights.
    private var recorded: [NativeGeo.ProfilePoint]?
    private func showLog() {
        let points = controller.state.points
        // The times stay with the route when its line is edited; the recorded graph needs the line walked.
        let l = log
        recorded = l.flatMap { $0.matches(points) ? $0.profile(NativeGeo.length(points)) : nil }
        chart.note = recorded != nil ? l?.dates() ?? "" : ""
        chart.metric = recorded != nil ? metric : .elevation
        chart.tint = l != nil ? NativeUi.argb(FieldUi.RECORD_LINE) : ElevationProfileView.END; showMetrics()
        if recorded != nil && profilePoints == points && points.count >= 2 { loader.cancelProfile(); showRecorded(points) }
        if let l = l {
            let values: [String?] = [TrackLog.time(l.elapsed), TrackLog.time(l.moving), l.speed.map { FieldGeo.speed($0) }, l.speed.map { TrackLog.pace($0) }]
            for (s, v) in zip(timing, values) { s.value(v) }
        }
        if timingRow.isHidden != (l == nil) {
            timingRow.isHidden = l == nil
            if !sheet.expanded() { DispatchQueue.main.async { [weak self] in self?.sheet.content.layoutIfNeeded(); self?.sheet.refresh() } }
        }
    }
    private func showRecorded(_ points: [Coordinate]) {
        guard let values = recorded, let l = log else { return }
        chart.data(values); drawn = values; refreshWalk(); chart.pins = nearWaypoints(points); syncRoutes()
        stats[1].value(TrackSheet.metres(l.ascent)); stats[2].value(TrackSheet.metres(l.descent)); stats[3].value(l.highest.map(TrackSheet.metres))
        chart.refreshInspection(); markHuts(points, values)
    }
    /// Huts on the route (at its ends, or passed on the way): marked on the profile.
    private func markHuts(_ points: [Coordinate], _ values: [NativeGeo.ProfilePoint]) {
        if profiled?.points != points { profiled = (points, values, []) } else { profiled?.values = values }
        files.async { [weak self] in
            guard let self = self else { return }
            let search = self.placeSearch ?? PlaceSearch.get(self.loader.assets)
            let huts = search.map { s in RouteHuts.along(values, { s.within($0) }) } ?? []
            DispatchQueue.main.async { if !self.closed && self.profilePoints == points { self.placeSearch = search; self.chart.markers = huts; self.profiled = (points, values, huts); self.onGuide() } }
        }
    }
    /// The open route's line with its heights and huts, as they come in.
    private var profiled: (points: [Coordinate], values: [NativeGeo.ProfilePoint], huts: [(Double, String)])?
    /// The open route, to be followed while recording; its heights and huts once they are in ([onGuide]).
    func guide() -> RouteGuide? {
        let st = controller.state
        if st.points.count < 2 { return nil }
        let name = st.name.ktrim.ifEmpty("Untitled route")
        if let p = profiled, p.points == st.points, p.values.count >= 2 { return RouteGuide(st.id ?? "", name, p.values, p.huts) }
        return RouteGuide(st.id ?? "", name, RouteGuide.flat(st.points), [])
    }
    /// The open route's graph as it is drawn.
    private var drawn: [NativeGeo.ProfilePoint] = []
    /// Where the walk being recorded along the open route is, on its graph.
    func refreshWalk() {
        guard Recorder.shared.state != .IDLE, let g = Recorder.shared.guide, let along = g.along, g.length > 0,
              let a = g.line.first?.point, let b = drawn.first?.point, a == b, let y = g.line.last?.point, let z = drawn.last,
              FieldGeo.meters(y, z.point) < 1, abs(g.length - z.distance) < g.length * 0.02 + 5 else { chart.walk(nil); return }
        chart.walk(along / g.length * z.distance, back: g.back, on: g.on)
    }
    /// The open route's heights and huts have come.
    var onGuide: () -> Void = {}
    private func focusBounds() -> RouteProfile.Bounds? {
        RouteProfile.focusBounds(terrain.pose, Int(terrain.bounds.width.rounded()), Int(terrain.bounds.height.rounded()))
    }
    private func requestProfile(_ points: [Coordinate], _ detail: Bool, _ previewFirst: Bool) {
        let focus = detail ? focusBounds() : nil
        profileDetail = detail; profileFocus = focus?.stamp() ?? "overview"
        if recorded != nil { showRecorded(points); return }
        loader.profile(points, detail, focus, previewFirst) { [weak self] values, _ in
            guard let self = self, !self.closed, self.profilePoints == points, self.recorded == nil else { return }
            self.chart.data(values); self.drawn = values; self.refreshWalk(); self.chart.pins = self.nearWaypoints(points); self.syncRoutes()
            let totals = NativeGeo.totals(values.map { $0.height })
            let measured = values.filter { $0.height != nil }.count >= 2
            self.stats[1].value(measured && totals.complete ? TrackSheet.metres(totals.ascent) : nil)
            self.stats[2].value(measured && totals.complete ? TrackSheet.metres(totals.descent) : nil)
            self.stats[3].value(totals.high.map(TrackSheet.metres))
            if !measured { self.chart.message = "Elevation unavailable" }
            self.chart.refreshInspection()
            self.markHuts(points, values)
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
    /// A new route was started (its one-off tip).
    var onRouteStarted: () -> Void = {}
    var drawerOpen: Bool { drawer != nil }
    func newRoute() { dismissDrawer(); controller.newRoute(); onRouteStarted() }
    private func fitOpened() {
        let state = controller.state
        var all = state.points
        for id in state.opened where id != state.id { if let p = passive[id] { all += p } }
        terrain.focus(all, animate: true, glide: true)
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
        if !state.drawing { if interceptTap?(x, y) != true { onIdleTap(x, y) }; return }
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
        var paths: [([Coordinate], Int32, Int32)] = [(state.points, isRecording(state.id) ? FieldUi.RECORD_LINE : Int32(bitPattern: 0xFFE87944), Int32(state.selected))]
        for key in state.opened where key != state.id {
            if let points = passive[key] { paths.append((points, Int32(bitPattern: isRecording(key) ? 0xE6BE4E42 : 0xE6518999), -1)) }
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
        // Compare's lines: all of them highlighted while its page is up (as a tapped track).
        for l in compareLines { paths.append((DocTracks.simplify(l), PlannerUi.trackColor, -1)) }
        paths.append(contentsOf: extraPaths)
        let same = paths.count == lastPaths.count && zip(paths, lastPaths).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
        let gradient = self.gradient()
        if !same || state.shape != lastShape || gradient != lastPainted {
            lastPaths = paths; lastShape = state.shape; lastPainted = gradient
            terrain.routes(paths, state.shape, gradient); onGradient(gradient != nil)
        }
    }
    private var compareLines: [[Coordinate]] = []
    /// Every compared line highlighted (empty: none), while Compare is up.
    func highlightCompare(_ lines: [[Coordinate]]) {
        let l = lines.filter { $0.count >= 2 }
        if l == compareLines { return }
        compareLines = l; syncRoutes()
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
    /// The Offline maps tab's label: "Offline maps  ⚠" while a download is unfinished.
    private func showUnfinished() {
        guard let v = unfinishedView else { return }
        let on = preferences.bool(forKey: "offlineTab")
        let text = NSMutableAttributedString(string: "Offline maps", attributes: [.font: NativeUi.font(13, bold: on), .foregroundColor: on ? NativeUi.onInk : NativeUi.ink])
        if unfinished > 0 { text.append(NSAttributedString(string: "  ⚠", attributes: [.font: NativeUi.font(13, bold: on), .foregroundColor: on ? NativeUi.onInk : NativeUi.orange])) }
        v.attributedText = text
        v.accessibilityLabel = unfinished > 0 ? "Offline maps, \(unfinished) unfinished" : "Offline maps"
    }
    /// Shows the sidebar's chosen tab (Routes or Offline maps).
    private var applyTab: () -> Void = {}
    /// Combine with…: the route chosen first; the sidebar's list picks the one to join it.
    private var combineFrom: String?
    private weak var combineBanner: UILabel?, routesButtons: UIView?
    /// Fills the drawer's saved-regions section under the routes (OfflineUi).
    var savedRegions: (UIStackView, @escaping () -> Void) -> Void = { _, _ in }
    private weak var drawerList: UIStackView?
    private var drawerCards: [String: Card] = [:]
    private var combiningPending = false
    private final class Card { let view: UIView, row: TapRow, name: UILabel, thumb: DrawnView, summary: UILabel, pill: UILabel, more: UIButton
        init(_ view: UIView, _ row: TapRow, _ name: UILabel, _ thumb: DrawnView, _ summary: UILabel, _ pill: UILabel, _ more: UIButton) {
            self.view = view; self.row = row; self.name = name; self.thumb = thumb; self.summary = summary; self.pill = pill; self.more = more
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
        combineFrom = nil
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
        // A small ✕ inside the field clears the search (shown only while it has text), as Android's.
        let clear = ActionButton(type: .system); clear.setTitle("✕", for: .normal); clear.titleLabel?.font = NativeUi.font(13); clear.setTitleColor(NativeUi.muted, for: .normal)
        clear.accessibilityLabel = "Clear search"; clear.frame = CGRect(x: 0, y: 0, width: 36, height: 32)
        clear.action = { [weak field, weak self] in guard let f = field else { return }; f.text = ""; f.becomeFirstResponder(); self?.searchChanged(f) }
        field.rightView = clear; field.rightViewMode = .always; clear.isHidden = searchQuery.isEmpty
        field.clearButtonMode = .never; field.returnKeyType = .search; field.text = searchQuery; field.delegate = self
        field.accessibilityLabel = "Search places, huts and tracks"
        field.addTarget(self, action: #selector(searchChanged(_:)), for: .editingChanged)
        field.heightAnchor.constraint(equalToConstant: 40).isActive = true
        top.addArrangedSubview(field)
        let close = ActionButton(type: .system); close.setTitle("✕", for: .normal); close.titleLabel?.font = NativeUi.font(18); close.setTitleColor(NativeUi.muted, for: .normal)
        close.accessibilityLabel = "Close saved routes"; close.action = { [weak self] in self?.root.endEditing(true); self?.dismissDrawer() }
        close.widthAnchor.constraint(equalToConstant: 40).isActive = true; close.heightAnchor.constraint(equalToConstant: 40).isActive = true
        top.addArrangedSubview(close)
        let topWrap = UIView(); topWrap.pin(top, top: 8, leading: 0, bottom: 2, trailing: 0); column.addArrangedSubview(topWrap)
        // Create new, above the tabs: a small menu of everything to make (route, track, waypoint,
        // offline map, Import GPX, measure).
        let createButton = NativeUi.button("＋  Create new") {}; createButton.titleLabel?.font = NativeUi.buttonFont(13)
        (createButton as? ActionButton)?.action = { [weak self, weak createButton] in if let b = createButton { self?.onCreateNew(b) } }
        let buttons = NativeUi.row(spacing: 6); buttons.alignment = .fill; buttons.distribution = .fillEqually
        buttons.addArrangedSubview(createButton)
        buttons.heightAnchor.constraint(equalToConstant: 38).isActive = true
        let buttonsWrap = UIView(); buttonsWrap.pin(buttons, top: 8, leading: 0, bottom: 0, trailing: 0); column.addArrangedSubview(buttonsWrap); routesButtons = buttonsWrap
        // Two tabs: Routes and Offline maps (⚠ on it while a download is unfinished). The
        // sidebar opens on the tab used last.
        let tabs = UIView(); tabs.backgroundColor = NativeUi.chip; tabs.layer.cornerRadius = 11
        let tabRow = UIStackView(); tabRow.axis = .horizontal; tabRow.distribution = .fillEqually
        tabs.pin(tabRow, top: 3, leading: 3, bottom: 3, trailing: 3)
        let routesTab = UILabel(), offlineTab = UILabel()
        for (v, offline) in [(routesTab, false), (offlineTab, true)] {
            v.textAlignment = .center; v.layer.cornerRadius = 8; v.clipsToBounds = true; v.isUserInteractionEnabled = true
            v.isAccessibilityElement = true; v.accessibilityTraits = .button
            v.heightAnchor.constraint(equalToConstant: 34).isActive = true
            v.addGestureRecognizer(UITapGestureRecognizer(target: self, action: offline ? #selector(offlineTabTapped) : #selector(routesTabTapped)))
            tabRow.addArrangedSubview(v)
        }
        let tabsWrap = UIView(); tabsWrap.pin(tabs, top: 8, leading: 0, bottom: 6, trailing: 0); column.addArrangedSubview(tabsWrap)
        unfinishedView = offlineTab
        // Combine with…: a dark strip naming the first route, and Cancel; tap a route below to join it.
        let banner = NativeUi.text("", 13.5, color: NativeUi.onInk, bold: true); banner.numberOfLines = 2
        banner.setContentHuggingPriority(.defaultLow, for: .horizontal); banner.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cancel = ActionButton(type: .custom); cancel.setTitle("Cancel", for: .normal); cancel.titleLabel?.font = NativeUi.font(13.5)
        cancel.setTitleColor(NativeUi.onInk.withAlphaComponent(0.8), for: .normal); cancel.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        cancel.heightAnchor.constraint(equalToConstant: 36).isActive = true
        cancel.action = { [weak self] in self?.combineFrom = nil; self?.renderDrawer() }
        let bannerRow = NativeUi.row(spacing: 4); bannerRow.addArrangedSubview(banner); bannerRow.addArrangedSubview(cancel)
        let bannerBox = UIView(); bannerBox.backgroundColor = NativeUi.ink; bannerBox.layer.cornerRadius = 10; bannerBox.isHidden = true
        bannerBox.pin(bannerRow, top: 6, leading: 12, bottom: 6, trailing: 4)
        column.addArrangedSubview(bannerBox); combineBanner = banner
        let list = NativeUi.column(); drawerList = list
        let results = NativeUi.column(); results.isHidden = true; searchResults = results
        let scroll = UIScrollView(); let inner = NativeUi.column()
        let regions = NativeUi.column(), waypointBox = NativeUi.column()
        // No saved routes: what goes here, and a button to start one.
        let empty = NativeUi.emptyState(.route, "No saved routes yet", "Plan a route by tapping points on the map, or import a GPX file. Saved routes show here.", "Plan a route") { [weak self] in self?.newRoute() }
        empty.isHidden = true; routesEmpty = empty
        inner.addArrangedSubview(results); inner.addArrangedSubview(list); inner.addArrangedSubview(empty); inner.addArrangedSubview(waypointBox); inner.addArrangedSubview(regions)
        scroll.pin(inner, top: 0, leading: 0, bottom: 0, trailing: 0); inner.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        column.addArrangedSubview(scroll)
        savedRegions(regions) { [weak self] in self?.dismissDrawer() }
        savedWaypoints(waypointBox) { [weak self] in self?.dismissDrawer() }
        applyTab = { [weak self, weak routesTab, weak offlineTab, weak buttonsWrap, weak list, weak regions, weak waypointBox] in
            guard let self = self else { return }
            let offline = self.preferences.bool(forKey: "offlineTab")
            routesTab?.text = "Routes"
            for (v, on) in [(routesTab, !offline), (offlineTab, offline)] {
                v?.backgroundColor = on ? NativeUi.ink : .clear; v?.textColor = on ? NativeUi.onInk : NativeUi.ink; v?.font = NativeUi.font(13, bold: on)
                v?.accessibilityTraits = on ? [.button, .selected] : .button
            }
            buttonsWrap?.isHidden = self.combineFrom != nil; list?.isHidden = offline; waypointBox?.isHidden = offline || waypointBox?.arrangedSubviews.isEmpty != false
            regions?.isHidden = !offline
            self.showRoutesEmpty()
            self.showUnfinished()
        }
        applyTab()
        routesContent = [buttonsWrap, tabsWrap, list, empty, waypointBox, regions]
        loadSearch()
        let width = min(300, root.bounds.width - 64)
        overlay.pin(sidebar, top: 10, leading: 10, bottom: 10, width: width, guide: overlay.safeAreaLayoutGuide)
        // In front of the route bar and summaries (as the layers panel).
        root.pin(overlay, top: 0, leading: 0, bottom: 0, trailing: 0)
        root.bringSubviewToFront(overlay)
        drawer = overlay; renderDrawer(); if !searchQuery.isBlank { runSearch() }
    }
    @objc private func shadeTapped() { root.endEditing(true); dismissDrawer() }
    @objc private func routesTabTapped() { preferences.set(false, forKey: "offlineTab"); applyTab() }
    @objc private func offlineTabTapped() { preferences.set(true, forKey: "offlineTab"); applyTab() }
    @objc private func searchChanged(_ field: UITextField) {
        searchQuery = field.text ?? ""
        field.rightView?.isHidden = searchQuery.isEmpty
        searchWork?.cancel(); let w = DispatchWorkItem { [weak self] in self?.runSearch() }
        searchWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
    private func runSearch() {
        let query = searchQuery
        guard let list = searchResults else { return }
        if query.isBlank { searchRun += 1; list.arrangedSubviews.forEach { $0.removeFromSuperview() }; list.isHidden = true; routesContent.forEach { $0.isHidden = false }; applyTab(); return }
        list.isHidden = false; routesContent.forEach { $0.isHidden = true }
        guard let engine = placeSearch else {
            note(list, "Searching…"); loadSearch(); return
        }
        let near = Coordinate(terrain.pose.longitude, terrain.pose.latitude)
        let extra = extraResults(query, near)
        // Until it answers: only when it takes a moment, so a quick search does not flicker.
        searchRun += 1; let run = searchRun
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in guard let self = self, self.searchRun == run, self.searchResults === list else { return }; self.note(list, "Searching…") }
        files.async { [weak self] in
            let results = Array((extra + engine.search(query, near)).prefix(30))
            DispatchQueue.main.async { guard let self = self, self.searchQuery == query, self.searchResults === list else { return }; self.searchRun += 1; self.showResults(list, results) }
        }
    }
    private var searchRun = 0
    private func note(_ list: UIStackView, _ text: String) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let w = UIView(); w.pin(NativeUi.text(text, 13, color: NativeUi.muted), top: 10, leading: 0, bottom: 10, trailing: 0); list.addArrangedSubview(w)
    }
    private func showResults(_ list: UIStackView, _ results: [PlaceSearch.Result]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if results.isEmpty { note(list, "No places, huts or tracks found."); return }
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
            row.pin(col, top: 8, leading: 2, bottom: 8, trailing: 2)
            list.addArrangedSubview(row); list.addArrangedSubview(NativeUi.divider())
        }
    }
    private func thumbnail() -> DrawnView {
        var points: [Coordinate] = [], red = false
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
            (red ? NativeUi.argb(FieldUi.RECORD_LINE) : NativeUi.rgb(196, 96, 45)).setStroke(); path.lineWidth = 2; path.lineJoinStyle = .round; path.lineCapStyle = .round; path.stroke()
            NativeUi.rgb(72, 115, 88).setFill(); c.fillEllipse(in: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6))
            NativeUi.rgb(232, 121, 68).setFill(); c.fillEllipse(in: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6))
        }
        view.accessibilityHint = ""
        thumbData[ObjectIdentifier(view)] = { [weak view] in points = $0; red = $1; view?.setNeedsDisplay() }
        return view
    }
    /// Sets a route picture's line, and whether it is a recording (red).
    private var thumbData: [ObjectIdentifier: ([Coordinate], Bool) -> Void] = [:]
    private func renderDrawer() {
        guard let list = drawerList else { return }
        let state = controller.state
        let ids = Set(state.records.map { $0.id })
        if let f = combineFrom, !ids.contains(f) { combineFrom = nil }
        let from = combineFrom
        if list.arrangedSubviews.isEmpty { list.addArrangedSubview(NativeUi.space(4)) }
        for (id, card) in drawerCards where !ids.contains(id) { card.view.removeFromSuperview(); drawerCards[id] = nil }
        for (index, row) in state.records.enumerated() {
            let card = drawerCards[row.id] ?? makeCard(row)
            drawerCards[row.id] = card
            let position = index + 1
            if list.arrangedSubviews.getOrNull(position) !== card.view { card.view.removeFromSuperview(); list.insertArrangedSubview(card.view, at: min(position, list.arrangedSubviews.count)) }
            if card.name.text != row.name { card.name.text = row.name }
            let summaryText = "\(PlannerUi.formatDistance(row.lengthMeters)) · opened \(NativeUi.ago(row.updatedMillis))"
            if card.summary.text != summaryText { card.summary.text = summaryText }
            card.pill.isHidden = !(from == nil && (state.opened.contains(row.id) || state.id == row.id))
            // Picking a route to combine with: the first one is left out, and no ⋯.
            card.view.isHidden = row.id == from; card.more.isHidden = from != nil
            card.more.accessibilityLabel = "More for \(row.name)"
            card.row.accessibilityLabel = "\(row.name), \(summaryText). " + (from != nil ? "Combines with it." : "Opens the route.")
            if let p = passive[row.id] { thumbData[ObjectIdentifier(card.thumb)]?(p, isRecording(row.id)) }
            else if loading.insert(row.id).inserted {
                controller.loadOther(row.id) { [weak self] route in
                    guard let self = self else { return }
                    self.loading.remove(row.id)
                    if !self.closed, let r = route {
                        let points = self.controller.state.id == row.id ? self.controller.state.points : r.points
                        self.passive[row.id] = points
                        if let c = self.drawerCards[row.id] { self.thumbData[ObjectIdentifier(c.thumb)]?(points, self.isRecording(row.id)) }
                        self.syncRoutes(); if self.fitOpenedPending { self.fitOpened() }
                    }
                }
            }
        }
        let first = state.records.first { $0.id == from }
        combineBanner?.superview?.superview?.isHidden = first == nil
        if let f = first { combineBanner?.text = "Combine \(f.name) with…" }
        routesButtons?.isHidden = from != nil
        showRoutesEmpty()
    }
    private weak var routesEmpty: UIView?
    /// The empty Routes tab's note: on that tab, not searching, with no saved routes.
    private func showRoutesEmpty() {
        let hidden = !searchQuery.isBlank || preferences.bool(forKey: "offlineTab") || !controller.state.records.isEmpty
        if routesEmpty?.isHidden != hidden { routesEmpty?.isHidden = hidden }
    }
    /// A route: its preview, name and length; tap to open it, ⋯ for the rest.
    private func makeCard(_ row: RouteSummary) -> Card {
        let id = row.id
        let tap = TapRow { [weak self] in
            guard let self = self else { return }
            if let first = self.combineFrom {
                self.combineFrom = nil; self.dismissDrawer(); self.combiningPending = true; self.controller.combine([(first, false), (id, false)])
            } else { self.fitOpenedPending = true; self.controller.open(id); self.dismissDrawer() }
        }
        tap.isAccessibilityElement = true; tap.accessibilityTraits = .button
        let line = NativeUi.row(spacing: 10)
        let thumb = thumbnail(); thumb.backgroundColor = NativeUi.chip; thumb.layer.cornerRadius = 8; thumb.layer.borderWidth = 1; thumb.layer.borderColor = NativeUi.line.cgColor; thumb.clipsToBounds = true
        thumb.widthAnchor.constraint(equalToConstant: 50).isActive = true; thumb.heightAnchor.constraint(equalToConstant: 42).isActive = true
        thumb.isAccessibilityElement = false; thumb.isUserInteractionEnabled = false
        line.addArrangedSubview(thumb)
        let details = NativeUi.column()
        let name = NativeUi.text(row.name, 13.5, bold: true); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
        details.addArrangedSubview(name)
        let summaryLabel = NativeUi.text("", 11.5, color: NativeUi.detail); details.addArrangedSubview(summaryLabel)
        details.setContentHuggingPriority(.defaultLow, for: .horizontal); details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(details)
        let pill = PaddedLabel(); pill.insets = UIEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        pill.text = "Open"; pill.font = NativeUi.font(11, bold: true); pill.textColor = NativeUi.orange
        pill.backgroundColor = NativeUi.orange.withAlphaComponent(0x1a / 255.0); pill.layer.cornerRadius = 9; pill.clipsToBounds = true
        pill.setContentHuggingPriority(.required, for: .horizontal); pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.addArrangedSubview(pill)
        let more = ActionButton(type: .custom); more.setTitle("⋯", for: .normal); more.titleLabel?.font = NativeUi.font(19); more.setTitleColor(NativeUi.muted, for: .normal)
        more.widthAnchor.constraint(equalToConstant: 36).isActive = true; more.heightAnchor.constraint(equalToConstant: 36).isActive = true
        more.action = { [weak self, weak more] in if let m = more { self?.routeMenu(m, id) } }
        line.addArrangedSubview(more)
        line.setCustomSpacing(6, after: details)
        tap.pin(line, top: 9, leading: 0, bottom: 9, trailing: 0)
        let view = NativeUi.column(); view.addArrangedSubview(tap)
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.addArrangedSubview(rule)
        return Card(view, tap, name, thumb, summaryLabel, pill, more)
    }
    /// A route's ⋯: Close (when open), Rename, Combine with…, Export GPX and Delete.
    private func routeMenu(_ anchor: UIView, _ id: String) {
        guard let row = controller.state.records.first(where: { $0.id == id }) else { return }
        let open = controller.state.opened.contains(id) || controller.state.id == id
        var items: [Popups.Item] = []
        if open { items.append(Popups.Item("Close") { [weak self] in self?.controller.closeOther(id) }) }
        items.append(Popups.Item("Rename") { [weak self] in self?.renameRoute(row) })
        items.append(Popups.Item("Combine with…") { [weak self] in self?.combineWith(row) })
        items.append(Popups.Item("Export GPX") { [weak self] in self?.exportRoute(id) })
        items.append(Popups.Item("Delete", danger: true) { [weak self] in self?.deleteRoute(row) })
        Popups.menu(anchor, items)
    }
    /// Combine with…: the sidebar's own list picks the second route (on the Routes tab); it joins this one's end.
    private func combineWith(_ row: RouteSummary) {
        if !controller.state.records.contains(where: { $0.id != row.id }) { toast("No other routes to combine with."); return }
        combineFrom = row.id; preferences.set(false, forKey: "offlineTab"); applyTab(); renderDrawer()
    }
    /// Export GPX for any saved route (the open one as it stands).
    private func exportRoute(_ id: String) {
        if controller.state.id == id { exportGpx(); return }
        controller.loadOther(id) { [weak self] route in
            guard let self = self else { return }
            guard let route = route, route.points.count >= 2 else { self.toast("This route could not be exported."); return }
            guard let host = self.root.window?.rootViewController else { return }
            do {
                let url = try self.gpxFile(id, route.summary.name, route.points)
                let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                picker.delegate = self; self.exporting = true
                host.present(picker, animated: true)
            } catch { self.toast("GPX could not be prepared.") }
        }
    }
    private func renameRoute(_ route: RouteSummary) {
        Popups.input("Rename route", route.name, max: 80) { [weak self] name in
            do { try self?.controller.rename(route.id, name) } catch { self?.toast("\(error)") }
        }
    }
    private func deleteRoute(_ route: RouteSummary) {
        Popups.confirm("Delete \(route.name)?", "Delete", danger: true) { [weak self] in self?.controller.delete(route.id) }
    }

    // ---- GPX ----
    private var exporting = false
    func importGpx() {
        guard let host = root.window?.rootViewController else { return }
        let types: [UTType] = [UTType(filenameExtension: "gpx") ?? .xml, .xml, .data]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self; exporting = false
        host.present(picker, animated: true)
    }
    private func gpxFile(_ id: String?, _ name: String, _ points: [Coordinate]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("route-share", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(GpxCodec.exportName(name))
        try TrackLog.gpxOf(id, name, points).write(to: url, options: .atomic)
        return url
    }
    private func exportGpx() {
        let state = controller.state
        if state.points.count < 2 { toast("Add at least two waypoints first."); return }
        guard let host = root.window?.rootViewController else { return }
        do {
            let url = try gpxFile(state.id, state.name, state.points)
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
            let url = try gpxFile(state.id, state.name, state.points)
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
    // ---- Waypoints along the route ----
    /// Saved waypoints near a line (distance along, name, kind), shown on the profile.
    var nearWaypoints: ([Coordinate]) -> [(Double, String, Int)] = { _ in [] }
    /// "Add waypoint": the next map tap on the line places one; the callback reopens the route.
    var onPlaceWaypoint: ([Coordinate], @escaping () -> Void) -> Void = { _, _ in }
    /// The route sheet was closed (a waiting Add waypoint stops).
    var onRouteClosed: () -> Void = {}
    /// The tools row for drawing or for looking at the route.
    private func showWaypointButton() {
        guard let waypoint = waypoint else { return }
        let state = controller.state, drawing = state.drawing
        if waypoint.isHidden != drawing { waypoint.isHidden = drawing }
        if undo.isHidden == drawing { undo.isHidden = !drawing }
        if delete.isHidden == drawing { delete.isHidden = !drawing }
        waypoint.isEnabled = state.points.count >= 2 && state.id != nil && !state.busy
        if editPrimary != drawing {
            editPrimary = drawing
            edit.backgroundColor = drawing ? NativeUi.ink : NativeUi.surface
            edit.setTitleColor(drawing ? NativeUi.onInk : NativeUi.ink, for: .normal)
            edit.layer.borderColor = (drawing ? NativeUi.ink : NativeUi.line).cgColor
        }
    }
    private func addWaypoint() {
        let points = controller.state.points; if points.count < 2 { return }
        // The sheet is put away (the route stays drawn) while the place is tapped; Save or Cancel brings it back.
        if controller.state.id == nil { return }
        park()
        onPlaceWaypoint(points) { [weak self] in self?.unpark() }
    }
    /// The waypoints changed: the profile's pins follow.
    func refreshPins() { if profilePoints.count >= 2 { chart.pins = nearWaypoints(profilePoints) } }
    /// Closes the route; its saved id (to come back to with [reopen]), or nil.
    @discardableResult func closeRoute() -> String? {
        parked = false
        let key = controller.state.id, level = sheet.expanded() ? 2 : 1
        if controller.state.drawing { controller.drawing(false) }
        if controller.state.id != nil || !controller.state.points.isEmpty { controller.unload() }
        if key != nil { reopenLevel = level }
        return key
    }
    private var reopenLevel = 2
    /// Back to a route closed by [closeRoute] (a track, hut or waypoint tapped over it).
    func reopen(_ key: String) {
        guard controller.state.records.contains(where: { $0.id == key }) else { return }
        restoreId = key; controller.open(key); let level = reopenLevel
        DispatchQueue.main.async { [weak self] in self?.sheet.settle(level) }
    }
    /// The route stays loaded and drawn with its sheet put away (a waypoint being placed).
    private var parked = false, parkedLevel = 2
    private func park() {
        if parked { return }
        parkedLevel = sheet.expanded() ? 2 : 1
        if controller.state.drawing { controller.drawing(false) }; parked = true; sheet.show(false)
    }
    private func unpark() {
        if !parked { return }; parked = false
        let level = parkedLevel
        if routeSheetOpen { sheet.show(true); DispatchQueue.main.async { [weak self] in self?.sheet.settle(level) } }
    }
    /// A track or hut opened over the route: the route stays open and drawn, its sheet put
    /// away until [returnToRoute] (the track's × or Back). False when no route is open.
    func parkRoute() -> Bool { if !routeSheetOpen { return false }; park(); return true }
    func returnToRoute() { unpark() }
    /// Other routes are open (drawn blue).
    var hasOtherRoutes: Bool { let s = controller.state; return s.opened.contains { $0 != s.id } }
    /// The open route (blue) whose line is within a finger of [p], other than the one shown.
    func otherRouteAt(_ p: Coordinate) -> String? {
        let state = controller.state, limit = reach(p)
        return state.opened.filter { $0 != state.id }
            .compactMap { key -> (String, Double)? in guard let line = passive[key], line.count >= 2 else { return nil }; return (key, DocTracks.distanceTo(line, p)) }
            .filter { $0.1 <= limit }.min { $0.1 < $1.1 }?.0
    }
    /// Makes an open (blue) route the one shown, the map left where it is.
    /// The open route is to be followed by the recording (FieldUi.follow).
    var onFollow: () -> Void = {}
    private var toFollow: String?
    /// Opens a saved route, the map staying where it is, then follows it ([onFollow]).
    func openToFollow(_ key: String) {
        if controller.state.id == key && controller.state.points.count >= 2 && !controller.state.drawing { onFollow(); return }
        toFollow = key; switchTo(key)
    }
    func switchTo(_ key: String) { parked = false; if controller.state.drawing { controller.drawing(false) }; restoreId = key; controller.open(key) }
    func back() -> Bool {
        if dismissDrawer() { return true }
        if controller.state.drawing { controller.drawing(false); return true }
        if controller.state.id != nil || !controller.state.points.isEmpty { controller.unload(); return true }
        return false
    }
    func pause() { controller.cancelDrag(); controller.flush(); loader.cancelProfile(); profileDirty = true }
    func resume() { if profileDirty { controller.drawing(controller.state.drawing) } }
}
