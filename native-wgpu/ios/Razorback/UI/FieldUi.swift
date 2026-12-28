import CoreLocation
import UIKit

/// Tools for being out there (FieldUi.kt): press and hold the map for a point's grid
/// reference (Topo50 and NZTM), waypoints, a ruler with bearings, and GPS track recording.
/// They share one compact bottom bar, sized to what it shows; one bottom bar shows at a time.
final class FieldUi: NSObject, UIDocumentPickerDelegate, UIGestureRecognizerDelegate {
    private unowned let root: UIView
    private unowned let mapHost: UIView
    private unowned let terrain: TerrainView
    private unowned let planner: PlannerUi
    private var loader: TileLoader { terrain.loader }
    let waypoints = WaypointStore()
    private lazy var magnetic: MagneticModel? = loader.assets.text("wmm/WMM2025.COF").map { MagneticModel($0) }
    private let recorder = Recorder.shared
    /// A bar opened: the other bottom bars close.
    var onShown: () -> Void = {}
    var onCover: (CGFloat) -> Void = { _ in }
    var onInset: (CGFloat) -> Void = { _ in }
    /// The recording chip was shown or hidden.
    var onRecordChip: (Bool) -> Void = { _ in }
    static let RULER_LINE = Int32(bitPattern: 0xff2478d6)
    static let RECORD_LINE = Int32(bitPattern: 0xffe03e2d)

    // ---- The bar ----
    private let panel = BarView()
    private let content = NativeUi.column()
    private var panelBottom: NSLayoutConstraint!
    /// The content's foot: above the keyboard while a box in the bar is typed in.
    private var contentFoot: NSLayoutConstraint!
    private enum Mode { case none, point, waypoint, edit, measure, record }
    private var mode = Mode.none
    /// After a waypoint added while recording, the recording bar comes back.
    private var returnToRecording = false

    // ---- Recording chip (left column, under locate; only while a track is recording) ----
    let recordChip = ActionButton(type: .custom)
    private weak var recordChipDrawn: DrawnView?
    private let recordChipLabel = UILabel()

    // ---- Pictures fixed to the map (drawn by the renderer with the names) ----
    /// The map's pictures changed (MapViewController hands them to MapLayers).
    var onSprites: ([MapSprite]) -> Void = { _ in } { didSet { rebuildPins() } }
    /// The waypoints shown, and where they stand on screen (pixels), for taps on them.
    private var pins: [Waypoint] = []
    private var pinPositions: [Float] = []
    private var pinImages: [Int: MapSpriteImage] = [:]
    private var dotImages: [String: MapSpriteImage] = [:]
    private lazy var targetImage = MapSprites.drawn(CGSize(width: 34, height: 34)) { c, b in FieldUi.drawTarget(c, b) }
    /// While a new waypoint waits for its place: where a map tap puts it.
    private var onPlace: ((Coordinate) -> Void)?
    private weak var placeHint: UIView?
    private var dropped: Coordinate?
    var showWaypoints = true { didSet { if oldValue != showWaypoints { rebuildPins() } } }

    // ---- Ruler ----
    private var ruler: [Coordinate] = []
    private var rulerHeights: (Double, Double)?
    // ---- Recording ----
    private var tick: Timer?
    private var recordingLineAt = 0.0
    private var recordedLine = RecordedLine()
    /// The fixes on the map now. Nothing is drawn while the app is out of sight (another app in
    /// front, the screen off); its return catches up.
    private var recordingDrawn = -1
    private var inSight: Bool { UIApplication.shared.applicationState != .background }
    private var recorderListener = 0

    init(_ root: UIView, _ mapHost: UIView, _ terrain: TerrainView, _ planner: PlannerUi) {
        self.root = root; self.mapHost = mapHost; self.terrain = terrain; self.planner = planner
        super.init()
        recordChip.backgroundColor = NativeUi.surface; recordChip.layer.cornerRadius = 18; recordChip.elevate(2); recordChip.isHidden = true
        let chipIcon = DrawnView { [weak self] c, b in self?.drawRecordIcon(c, b) }; chipIcon.isUserInteractionEnabled = false
        recordChipLabel.font = NativeUi.font(13, bold: true); recordChipLabel.textColor = NativeUi.ink; recordChipLabel.isUserInteractionEnabled = false
        let chipRow = NativeUi.row(spacing: 6); chipRow.isUserInteractionEnabled = false; chipRow.alignment = .center
        chipIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true; chipIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        chipRow.addArrangedSubview(chipIcon); chipRow.addArrangedSubview(recordChipLabel)
        recordChip.pin(chipRow, top: 0, leading: 10, bottom: 0, trailing: 12)
        recordChip.action = { [weak self] in self?.showRecording() }
        recordChipDrawn = chipIcon
        // The bar: paper with a rounded top, a 28 pt grip row (notch, ×), then its content.
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.elevate(12); panel.isHidden = true
        let grip = UIView(); gripView = grip
        let notch = UIView(); notch.backgroundColor = NativeUi.grip; notch.layer.cornerRadius = 2
        grip.pin(notch, width: 32, height: 4, centerX: true); notch.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        let x = ActionButton(type: .system); x.setTitle("×", for: .normal); x.titleLabel?.font = NativeUi.buttonFont(19); x.setTitleColor(NativeUi.ink, for: .normal)
        x.accessibilityLabel = "Close"; x.action = { [weak self] in self?.closeTapped() }
        grip.pin(x, top: 0, bottom: 0, trailing: 0, width: 46)
        // Back to the route (or track) a waypoint was tapped over: an arrow just before the name.
        NativeUi.back(backArrow, "", to: "route"); backArrow.isHidden = true
        backArrow.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        backArrow.heightAnchor.constraint(equalToConstant: 26).isActive = true
        backArrow.action = { [weak self] in let back = self?.detour; self?.hide(); back?() }
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: SheetMotion.grip)
        // Dragged down on the grip row the bar lowers to its top row, as every bottom bar (only ×
        // closes it); vertical drags anywhere in the bar's top [DRAG_ZONE] pt move it too. A tap
        // on the grip row raises or lowers it.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragBar(_:))); pan.delegate = self
        panel.addGestureRecognizer(pan)
        grip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapGrip)))
        panel.pin(content, leading: 16, trailing: 16)
        content.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
        contentFoot = content.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor, constant: -12); contentFoot.isActive = true
        root.pin(panel, leading: 0, trailing: 0)
        panelBottom = panel.bottomAnchor.constraint(equalTo: root.bottomAnchor); panelBottom.isActive = true
        panel.topAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.topAnchor).isActive = true
        panel.onHeight = { [weak self] in self?.reportCover() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        terrain.onPins = { [weak self] points, positions in self?.place(points, positions) }
        terrain.onLongPress = { [weak self] x, y in
            guard let self = self, let hit = self.terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1) else { return }
            self.longPress(p)
        }
        planner.interceptTap = { [weak self] x, y in self?.tapped(x, y) ?? false }
        waypoints.onChange = { [weak self] in self?.rebuildPins(); self?.onWaypoints() }
        recorderListener = recorder.listen { [weak self] in self?.recordingChanged() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.recordingLineAt = 0; self?.recordingChanged() }
        }
        recorder.onPermission = { [weak self] ok in
            guard let self = self else { return }
            if ok { self.begin() } else { Toast.show(self.terrain, "Recording needs location. Allow it for Razorback Maps in Settings.") }
        }
        planner.onGuide = { [weak self] in self?.guideReady() }
        planner.onFollow = { [weak self] in self?.follow() }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.leaveChoosing() }
        recorder.restore()
        showWaypoints = loader.mapSettings.state.waypoints
        recordingChanged()
        rebuildPins()
    }
    deinit { recorder.unlisten(recorderListener); tick?.invalidate() }

    private func reportCover() { reportCover(drawnShift()) }
    private func reportCover(_ ty: CGFloat) {
        let h = panel.isHidden || closing ? 0 : max(0, panel.bounds.height - ty)
        onCover(h); onInset(h)
    }
    // ---- Moving the bar (SheetMotion, as every bottom bar): open, or lowered to its top row ----
    private var closing = false
    /** Lowered to its peek: only the grip and the top row show. */
    private var lowered = false
    /// The grip row (its notch first, then × and back).
    private var gripView: UIView?
    /// Height shown at the peek: the grip and the bar's top row.
    /// The grab handle only, above the home bar (× and the top row fade away).
    private func peek() -> CGFloat { min(panel.bounds.height, SheetMotion.strip + root.safeAreaInsets.bottom) }
    /// The grip row's × and back, and the bar's top row: faded at the peek.
    private func stripViews() -> [UIView] { Array((gripView?.subviews ?? []).dropFirst()) + (content.arrangedSubviews.first { !$0.isHidden }.map { [$0] } ?? []) }
    private func lowerShift() -> CGFloat { max(0, panel.bounds.height - peek()) }
    @objc private func tapGrip() {
        if closing || panel.isHidden { return }
        if graphOpen { graphOpen = false; slideGraph(); return }
        lowered = !lowered && lowerShift() > 1; SheetMotion.stripHeader(stripViews(), hidden: lowered); slideBar(lowered ? lowerShift() : 0)
    }
    private var dragStart: CGFloat = 0, dragBase: CGFloat = 0
    /// The stop a drag began at: 0 lowered, 1 open, 2 with the recording's graph.
    private var level: Int { lowered ? 0 : graphOpen ? 2 : 1 }
    private let follower = SlideFollower()
    private func closeTapped() { let back = afterTrack ?? detour; hide(); back?() }
    private func drawnShift() -> CGFloat { (panel.layer.presentation() ?? panel.layer).affineTransform().ty }
    private func slideBar(_ ty: CGFloat) {
        SheetMotion.slide(panel, to: ty, follower: follower, follow: { [weak self] t in self?.reportCover(t) }) { [weak self] in self?.reportCover() }
    }
    static let DRAG_ZONE: CGFloat = 114
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, pan.view === panel else { return true }
        let at = pan.location(in: panel), v = pan.velocity(in: panel)
        if at.y < SheetMotion.grip { return true }
        return at.y < FieldUi.DRAG_ZONE && abs(v.y) > abs(v.x) * 1.2
    }
    @objc private func dragBar(_ g: UIPanGestureRecognizer) {
        if closing { return }
        switch g.state {
        case .began:
            let drawn = drawnShift(); follower.stop(); panel.layer.removeAllAnimations()
            panel.transform = CGAffineTransform(translationX: 0, y: drawn); dragStart = graphHeight.constant - drawn; dragBase = panel.bounds.height - graphHeight.constant
        case .changed:
            // Down lowers the bar; a recording's goes on up, into its elevation graph.
            let at = (dragStart - g.translation(in: root).y).coerceIn(-max(0, dragBase - peek()), graphFull)
            panel.transform = CGAffineTransform(translationX: 0, y: max(0, -at)); showGraph(max(0, at)); reportCover(max(0, -at))
        case .ended, .cancelled, .failed:
            let down = max(0, dragBase - peek())
            if g.state == .ended {
                let i = SheetMotion.release([peek(), dragBase] + (graphFull > 0 ? [dragBase + graphFull] : []), shown: dragBase + graphHeight.constant - panel.transform.ty,
                                            speed: -g.velocity(in: root).y, moved: -g.translation(in: root).y, level: level, closable: false)
                lowered = i == 0 && down > 1; graphOpen = i == 2
            }
            SheetMotion.stripHeader(stripViews(), hidden: lowered)
            slideGraph(); slideBar(lowered ? down : 0)
        default: break
        }
    }
    // ---- The walk's elevation so far: the recording bar pulled up ----
    private static let GRAPH: CGFloat = 190
    private lazy var graphView: ElevationProfileView = {
        let v = ElevationProfileView(); v.tint = NativeUi.argb(FieldUi.RECORD_LINE); v.message = "Your elevation graph starts as you move"
        v.onInspect = { [weak self] p, _ in if self?.graphView.rangeEnds() == nil { self?.terrain.inspect(p.point) } }
        v.onLeave = { [weak self] in self?.terrain.inspect(nil); self?.terrain.rangeMarkers([]) }
        v.onRange = { [weak self] _ in
            guard let self = self else { return }
            if let ends = self.graphView.rangeEnds() { self.terrain.inspect(nil); self.terrain.rangeMarkers([ends.0, ends.1]) } else { self.terrain.rangeMarkers([]) }
        }
        return v
    }()
    /// Holds it at its full height, showing as much as the bar is pulled up.
    private lazy var graphBox: UIView = {
        let v = UIView(); v.clipsToBounds = true; v.isHidden = true
        v.pin(graphView, top: 0, leading: 0, trailing: 0, height: FieldUi.GRAPH - 10); return v
    }()
    private lazy var graphHeight: NSLayoutConstraint = { let c = graphBox.heightAnchor.constraint(equalToConstant: 0); c.isActive = true; return c }()
    private var graphOpen = false, graphCount = 0, graphOf: Int64 = 0, graphAt = 0.0, graphWay = ""
    private var graphFull: CGFloat { mode == .record && !choosing ? FieldUi.GRAPH : 0 }
    private func showGraph(_ h: CGFloat) {
        if h == graphHeight.constant { return }
        if graphHeight.constant == 0 { feedGraph(now: true) }
        if h == 0 { graphView.clearInspection() }
        graphBox.isHidden = h == 0; graphHeight.constant = h
    }
    private func slideGraph() {
        let h = graphOpen ? graphFull : 0
        if h == graphHeight.constant { return }
        if h > 0 { showGraph(max(1, graphHeight.constant)); root.layoutIfNeeded() }
        SheetMotion.animate(SheetMotion.slideTime, { self.graphHeight.constant = h; self.root.layoutIfNeeded() }) { [weak self] _ in
            guard let self = self, self.graphHeight.constant == 0 else { return }
            self.graphView.clearInspection(); self.graphBox.isHidden = true
        }
    }
    /// The graph with what has been recorded since, every few seconds while it shows; following a
    /// route, the whole of that route with what is walked of it and where the walk is now.
    private func feedGraph(now: Bool = false) {
        let route = recorder.guide.flatMap { $0.measured ? $0 : nil }, way = route.map { "\($0.id)|\($0.back)|\($0.length)" } ?? "", turned = way != graphWay
        graphWay = way
        if let route = route {
            if turned { graphView.tint = ElevationProfileView.END; graphView.data(route.walked()) }
            graphView.walk(route.done, on: route.on); return
        }
        if turned { graphView.tint = NativeUi.argb(FieldUi.RECORD_LINE); graphView.walk(nil); graphCount = 0 }
        let n = recorder.fixes.count, at = CACurrentMediaTime(), same = !turned && graphOf == recorder.started
        if same && n == graphCount || !now && graphCount > 2 && at - graphAt < 3 { return }
        graphView.data(TrackLog.profile(recorder.fixes), grown: same && graphCount >= 2 && n > graphCount)
        graphOf = recorder.started; graphCount = n; graphAt = at
    }
    @objc private func toggleGraph() {
        if closing || mode != .record || choosing { return }
        graphOpen.toggle(); lowered = false; SheetMotion.stripHeader(stripViews(), hidden: false); slideGraph(); slideBar(0)
    }
    /// Typing in a box, the bar grows up from the screen's foot so its content sits just above
    /// the keyboard and its paper runs on behind it (no gap at the keyboard's rounded corners);
    /// the map and everything else stay put.
    @objc private func keyboardChanged(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, root.window != nil else { return }
        let overlap = max(0, root.bounds.maxY - root.convert(end, from: nil).minY)
        let target = panel.isHidden ? -12 : -12 - max(0, overlap - root.safeAreaInsets.bottom)
        if contentFoot.constant == target { return }
        contentFoot.constant = target
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: duration) { self.root.layoutIfNeeded() }
    }
    private func open(_ next: Mode) {
        endChoosing()
        let wasOpen = !panel.isHidden && !closing
        if next != .measure && mode == .measure { endMeasure() }
        // From closed (or closing), the bar slides up from below the screen; lowered, it comes back up.
        let rising = !wasOpen
        if closing { closing = false; panel.layer.removeAllAnimations() }
        graphOpen = false; showGraph(0); mode = next; panel.isHidden = false; onPlace = nil; lowered = false; SheetMotion.stripHeader(Array((gripView?.subviews ?? []).dropFirst()), hidden: false)
        if rising {
            panel.transform = CGAffineTransform(translationX: 0, y: 600)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.closing else { return }
                self.root.layoutIfNeeded(); self.panel.transform = CGAffineTransform(translationX: 0, y: self.panel.bounds.height); self.slideBar(0)
            }
        } else if panel.transform.ty > 0 { slideBar(0) }
        if next != .waypoint { detour = nil }
        backArrow.isHidden = detour == nil
        root.bringSubviewToFront(panel)
        for v in root.subviews where v is PassThroughView { root.bringSubviewToFront(v) }
        if !wasOpen { onShown() }
        DispatchQueue.main.async { [weak self] in self?.root.layoutIfNeeded(); self?.reportCover() }
    }
    private func clear() { content.arrangedSubviews.forEach { $0.removeFromSuperview() }; recordViews = nil }
    /// Closes the bar (a recording carries on; the ruler is cleared).
    func hide() {
        endChoosing()
        endPlace(); onPlace = nil; snapLine = nil
        if mode == .none && (panel.isHidden || closing) { return }
        if mode == .measure { endMeasure() }
        root.endEditing(true)
        detour = nil; backArrow.isHidden = true; if graphHeight.constant > 0 { graphView.clearInspection() }
        mode = .none; returnToRecording = false; afterTrack = nil; onHidden(); dropped = nil; rebuildPins()
        // Slides down off the screen, then empties (a bar opening meanwhile keeps it).
        // The map follows it down (as the other bars'), not jumping back at once.
        closing = true; follower.stop()
        follower.follow(panel, for: SheetMotion.closeTime) { [weak self] ty in
            guard let self = self, self.closing else { return }
            let h = max(0, self.panel.bounds.height - ty); self.onCover(h); self.onInset(h)
        }
        SheetMotion.animate(SheetMotion.closeTime, {
            self.panel.transform = CGAffineTransform(translationX: 0, y: self.panel.bounds.height + 12)
        }) { [weak self] _ in
            guard let self = self, self.closing else { return }
            self.closing = false; self.graphOpen = false; self.showGraph(0); self.panel.isHidden = true; self.clear(); self.panel.transform = .identity; self.contentFoot.constant = -12; self.reportCover()
        }
    }
    var isShown: Bool { !panel.isHidden && !closing }
    func back() -> Bool {
        if panel.isHidden || closing { return false }
        if choosing { leaveChoosing(); return true }
        if mode == .edit && returnToRecording { showRecording(); return true }
        if mode == .edit, let back = afterTrack { root.endEditing(true); hide(); back(); return true }
        if let back = detour { hide(); back(); return true }
        hide(); return true
    }

    // ---- Small view helpers ----
    private func title(_ text: String, _ size: CGFloat = 17) -> UILabel {
        let l = NativeUi.text(text, size, bold: true); l.numberOfLines = 1; l.lineBreakMode = .byTruncatingTail; return l
    }
    private func muted(_ text: String, _ size: CGFloat = 12) -> UILabel {
        let l = NativeUi.text(text, size, color: NativeUi.muted); l.numberOfLines = 2; return l
    }
    private func padded(_ v: UIView, top: CGFloat = 0, bottom: CGFloat = 0) -> UIView {
        let wrap = UIView(); wrap.pin(v, top: top, leading: 0, bottom: bottom, trailing: 0); return wrap
    }
    private func headRow(_ left: UIView, _ right: UIView?) -> UIStackView {
        let row = NativeUi.row(spacing: 8)
        left.setContentHuggingPriority(.defaultLow, for: .horizontal); left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(left)
        if let r = right { r.setContentHuggingPriority(.required, for: .horizontal); r.setContentCompressionResistancePriority(.required, for: .horizontal); row.addArrangedSubview(r) }
        return row
    }
    private func buttons(_ items: [UIButton]) -> UIStackView {
        let row = NativeUi.row(spacing: 8); row.distribution = .fillEqually; row.alignment = .fill
        for b in items { row.addArrangedSubview(b); if items.count > 3 { b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3) } }
        row.heightAnchor.constraint(equalToConstant: 38).isActive = true
        return row
    }
    private func button(_ text: String, primary: Bool = false, enabled: Bool = true, _ action: @escaping () -> Void) -> UIButton {
        let b = ActionButton(type: .system)
        b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.buttonFont(12.5)
        b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.8
        b.setTitleColor(primary ? NativeUi.onInk : NativeUi.ink, for: .normal); b.setTitleColor(primary ? NativeUi.onInk : NativeUi.muted, for: .disabled)
        b.backgroundColor = primary ? NativeUi.ink : NativeUi.surface
        b.layer.cornerRadius = 7; b.layer.borderWidth = 1; b.layer.borderColor = NativeUi.line.cgColor
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        b.isEnabled = enabled; b.alpha = enabled ? 1 : 0.45
        b.action = action
        return b
    }
    private func stat(_ label: String, _ value: String) -> (UIView, UILabel) {
        let col = NativeUi.column(spacing: 1); col.alignment = .center
        let l = NativeUi.text(label, 10.5, color: NativeUi.muted); l.textAlignment = .center
        let v = UILabel(); v.text = value; v.font = NativeUi.buttonFont(15); v.textColor = NativeUi.ink; v.textAlignment = .center
        v.adjustsFontSizeToFitWidth = true; v.minimumScaleFactor = 0.75
        col.addArrangedSubview(l); col.addArrangedSubview(v)
        return (col, v)
    }

    // ---- Where am I (for "1.8 km away") ----
    private let locator = CLLocationManager()
    private func here() -> Coordinate? {
        if recorder.state != .IDLE, let f = recorder.fixes.last { return f.point }
        let status = locator.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways, let l = locator.location, -l.timestamp.timeIntervalSinceNow < 600 else { return nil }
        return Coordinate.valid(l.coordinate.longitude, l.coordinate.latitude).flatMap { $0.inNewZealand() ? $0 : nil }
    }
    private func heightAt(_ p: Coordinate, _ done: @escaping (Double?) -> Void) {
        guard let q = Coordinate.valid(min(180, p.longitude + 0.00002), p.latitude) else { done(nil); return }
        loader.trackProfile([p, q]) { values, fine in if fine || values.first?.height != nil { done(values.first?.height) } }
    }

    // ---- Point card (press and hold the map, held for TerrainGestures.LONG_PRESS) ----
    private func longPress(_ p: Coordinate) {
        Tips.done(Tips.press)
        if mode == .measure { addRulerPoint(p); return }
        showPoint(p)
    }
    func showPoint(_ p: Coordinate) {
        open(.point); dropped = p; rebuildPins(); clear()
        let g = NzGrid.nztm(p), topo = NzGrid.topo50(g)
        let right = muted("", 12); right.numberOfLines = 1
        let head = title(topo ?? "Outside Topo50"); head.accessibilityLabel = topo.map { "Topo50 grid reference \($0)" } ?? "Outside Topo50"
        content.addArrangedSubview(headRow(head, right))
        let line = muted("NZTM \(NzGrid.nztmText(g))\n\(NzGrid.latLonText(p))", 11.5)
        content.addArrangedSubview(padded(line, top: 2, bottom: 10))
        var height: Double?
        let away = here().map { FieldGeo.distance(FieldGeo.meters($0, p)) + " away" }
        func detail() { right.text = [height.map(FieldGeo.height), away].compactMap { $0 }.joined(separator: " · ") }
        detail()
        heightAt(p) { [weak self] h in guard let self = self, self.mode == .point, self.dropped == p else { return }; height = h; detail() }
        content.addArrangedSubview(buttons([
            button("Add waypoint", primary: true) { [weak self] in self?.editWaypoint(nil, p, height) },
            button("Measure") { [weak self] in self?.startMeasure(p) },
            button("Copy") { [weak self] in self?.copy(p, height) }]))
    }
    private func copy(_ p: Coordinate, _ height: Double?) {
        let g = NzGrid.nztm(p)
        let text = [NzGrid.topo50(g), "NZTM \(Int64(floor(g.easting))) \(Int64(floor(g.northing)))", NzGrid.latLonText(p), height.map(FieldGeo.height)].compactMap { $0 }.joined(separator: " · ")
        UIPasteboard.general.string = text
        Toast.show(terrain, "Copied \(text)", long: false)
    }

    // ---- Waypoints ----
    /// A place's coordinates as labelled rows between rules: Topo50 (inside the series), NZTM, lat/long.
    private func coordRows(_ p: Coordinate) -> UIView {
        let g = NzGrid.nztm(p)
        let box = NativeUi.column(spacing: 4)
        func rule() -> UIView { let v = UIView(); v.backgroundColor = NativeUi.line; v.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true; return v }
        box.addArrangedSubview(rule()); box.setCustomSpacing(6, after: box.arrangedSubviews.last!)
        for (k, v) in [("Topo50", NzGrid.topo50(g)), ("NZTM", NzGrid.nztmText(g)), ("Lat, long", NzGrid.latLonText(p))] {
            guard let v = v else { continue }
            let row = NativeUi.row(spacing: 14)
            let key = muted(k, 13); key.widthAnchor.constraint(equalToConstant: 64).isActive = true
            let value = UILabel(); value.text = v; value.font = .systemFont(ofSize: 13, weight: .semibold); value.textColor = NativeUi.ink
            value.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(key); row.addArrangedSubview(value)
            box.addArrangedSubview(row)
        }
        box.setCustomSpacing(6, after: box.arrangedSubviews.last!); box.addArrangedSubview(rule())
        return box
    }
    private func showWaypoint(_ w: Waypoint) {
        open(.waypoint); dropped = nil; rebuildPins(); clear()
        let icon = DrawnView { c, b in FieldUi.drawWaypoint(c, b, w.kind, pin: false) }
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true; icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let head = NativeUi.row(spacing: 8)
        head.addArrangedSubview(icon)
        let name = title(w.title); name.setContentHuggingPriority(.defaultLow, for: .horizontal); name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        head.addArrangedSubview(name)
        // Raised into the grip's strip (clear of the close button) so the bar is shorter.
        let raised = UIView(); raised.pin(head, top: -8, leading: 0, bottom: 0, trailing: 30)
        content.addArrangedSubview(raised)
        placeBack(head)
        let away = here().map { FieldGeo.distance(FieldGeo.meters($0, w.point)) + " away" }
        let detail = [w.height.map(FieldGeo.height), away].compactMap { $0 }.joined(separator: " · ")
        if !detail.isEmpty { content.addArrangedSubview(padded(muted(detail, 12), top: 3)) }
        content.addArrangedSubview(padded(coordRows(w.point), top: 8))
        if !w.note.trimmingCharacters(in: .whitespaces).isEmpty { content.addArrangedSubview(padded(NativeUi.text(w.note, 13.5), top: 8)) }
        let delete = button("Delete") { [weak self] in
            Popups.confirm("Delete \(w.title)?", "Delete", danger: true) { self?.waypoints.delete(w.id); self?.hide() }
        }
        delete.setTitleColor(NativeUi.link, for: .normal)
        content.addArrangedSubview(padded(buttons([
            button("Edit") { [weak self] in self?.editWaypoint(w, w.point, w.height) },
            button("Measure") { [weak self] in self?.startMeasure(w.point) },
            delete]), top: 10))
    }
    private func editWaypoint(_ existing: Waypoint?, _ place: Coordinate?, _ knownHeight: Double?) {
        let fromRecording = returnToRecording
        open(.edit); returnToRecording = fromRecording; dropped = place; rebuildPins(); clear()
        var at = place
        var kind = existing?.kind ?? 0, height = knownHeight
        content.addArrangedSubview(padded(title(existing == nil ? "New waypoint" : "Edit waypoint", 16), bottom: 8))
        func field(_ hint: String, _ value: String, _ max: Int) -> LimitedField {
            let f = LimitedField(max); f.placeholder = hint; f.text = value; f.font = NativeUi.font(14.5); f.textColor = NativeUi.ink
            f.backgroundColor = NativeUi.surface; f.layer.cornerRadius = 8; f.layer.borderWidth = 1; f.layer.borderColor = NativeUi.line.cgColor
            f.heightAnchor.constraint(equalToConstant: 40).isActive = true; f.returnKeyType = .done
            f.onReturn = { [weak f] in f?.resignFirstResponder() }
            return f
        }
        let name = field("Name", existing?.name ?? "", 80); name.autocapitalizationType = .words; name.accessibilityLabel = "Waypoint name"
        content.addArrangedSubview(name)
        let kinds = NativeUi.row(spacing: 6); kinds.distribution = .fillEqually; kinds.alignment = .fill
        var boxes: [TapRow] = []
        func styleKinds() {
            for (i, b) in boxes.enumerated() {
                b.layer.borderWidth = i == kind ? 2 : 1; b.layer.borderColor = (i == kind ? NativeUi.ink : NativeUi.line).cgColor
                b.accessibilityTraits = i == kind ? [.button, .selected] : .button
            }
        }
        for (i, k) in Waypoint.KINDS.enumerated() {
            let box = TapRow { kind = i; styleKinds() }
            box.backgroundColor = NativeUi.surface; box.layer.cornerRadius = 8
            box.isAccessibilityElement = true; box.accessibilityLabel = k
            let col = NativeUi.column(spacing: 3); col.alignment = .center; col.isUserInteractionEnabled = false
            let icon = DrawnView { c, b in FieldUi.drawWaypoint(c, b, i, pin: false) }
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true; icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let label = NativeUi.text(k, 11); label.numberOfLines = 1; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.8; label.textAlignment = .center
            col.addArrangedSubview(icon); col.addArrangedSubview(label)
            box.pin(col, top: 6, leading: 2, bottom: 5, trailing: 2)
            boxes.append(box); kinds.addArrangedSubview(box)
        }
        styleKinds()
        content.addArrangedSubview(padded(kinds, top: 8))
        let whereLabel = muted("", 12)
        func describe() {
            guard let p = at else { whereLabel.text = "Tap the map to place it"; return }
            whereLabel.text = [NzGrid.topo50(p), height.map(FieldGeo.height)].compactMap { $0 }.joined(separator: " · ")
        }
        func measure() {
            guard let p = at, height == nil else { return }
            heightAt(p) { [weak self] h in guard let self = self, self.mode == .edit, self.dropped == p else { return }; height = h; describe() }
        }
        describe(); measure()
        content.addArrangedSubview(padded(whereLabel, top: 6, bottom: 6))
        let note = field("Note (optional)", existing?.note ?? "", 500); note.autocapitalizationType = .sentences; note.accessibilityLabel = "Waypoint note"
        content.addArrangedSubview(note)
        content.addArrangedSubview(padded(buttons([
            button("Cancel") { [weak self] in
                guard let self = self else { return }
                self.root.endEditing(true)
                if let back = self.afterTrack { self.hide(); back() } else if self.returnToRecording { self.showRecording() } else if let e = existing { self.showWaypoint(e) } else { self.hide() }
            },
            button("Save", primary: true) { [weak self] in
                guard let self = self else { return }
                guard let at = at else { Toast.show(self.terrain, "Tap the map to place the waypoint first", long: false); return }
                self.root.endEditing(true); self.endPlace()
                let w = Waypoint(id: existing?.id ?? UUID().uuidString, name: (name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                 note: (note.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), point: at, height: height,
                                 created: existing?.created ?? Recorder.now())
                self.waypoints.save(w)
                Toast.show(self.terrain, "Waypoint saved", long: false)
                if let back = self.afterTrack { self.hide(); back() } else if self.returnToRecording { self.showRecording() } else { self.showWaypoint(w) }
            }]), top: 10))
        if place == nil {
            onPlace = { [weak self] p in
                guard let self = self else { return }
                at = p; height = nil; self.dropped = p; self.rebuildPins(); self.endPlace(); describe(); measure()
            }
        }
    }
    /// The Routes tab of the kea menu: saved waypoints under the routes, with Export GPX.
    func fillWaypoints(_ box: UIStackView, _ close: @escaping () -> Void) {
        box.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let list = waypoints.all.sorted { $0.created > $1.created }
        box.isHidden = list.isEmpty
        if list.isEmpty { return }
        let head = NativeUi.row(spacing: 8)
        let heading = title("Waypoints", 14); heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        head.addArrangedSubview(heading)
        let export = ActionButton(type: .system); export.setTitle("Export GPX", for: .normal); export.titleLabel?.font = NativeUi.font(13); export.setTitleColor(NativeUi.link, for: .normal)
        export.action = { [weak self] in close(); self?.exportWaypoints() }
        export.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        head.addArrangedSubview(export)
        box.addArrangedSubview(padded(head, top: 14, bottom: 4))
        for w in list {
            let row = TapRow { [weak self] in close(); self?.terrain.goTo(w.point, 13.5); self?.showWaypoint(w) }
            row.isAccessibilityElement = true; row.accessibilityLabel = "\(w.title), \(Waypoint.KINDS[w.kind])"; row.accessibilityTraits = .button
            let line = NativeUi.row(spacing: 10); line.isUserInteractionEnabled = false
            let icon = DrawnView { c, b in FieldUi.drawWaypoint(c, b, w.kind, pin: true) }
            icon.widthAnchor.constraint(equalToConstant: 26).isActive = true; icon.heightAnchor.constraint(equalToConstant: 34).isActive = true
            let words = NativeUi.column(spacing: 1)
            let name = NativeUi.text(w.title, 13.5, bold: true); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
            let detail = NativeUi.text([Waypoint.KINDS[w.kind], NzGrid.topo50(w.point)].compactMap { $0 }.joined(separator: " · "), 11.5, color: NativeUi.detail); detail.numberOfLines = 1
            words.addArrangedSubview(name); words.addArrangedSubview(detail)
            line.addArrangedSubview(icon); line.addArrangedSubview(words)
            row.pin(line, top: 8, leading: 0, bottom: 8, trailing: 0)
            box.addArrangedSubview(row)
            let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            box.addArrangedSubview(rule)
        }
    }
    private func exportWaypoints() {
        guard !waypoints.all.isEmpty, let host = root.window?.rootViewController else { return }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("waypoints-share", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("waypoints.gpx")
            try WaypointStore.gpx(waypoints.all).write(to: url, options: .atomic)
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            picker.delegate = self
            host.present(picker, animated: true)
        } catch { Toast.show(terrain, "GPX could not be prepared.") }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { Toast.show(terrain, "Waypoints saved", long: false) }

    // ---- Ruler ----
    private func startMeasure(_ from: Coordinate?) {
        ruler = from.map { [$0] } ?? []; rulerHeights = nil
        open(.measure); dropped = nil
        fillMeasure(); drawRuler()
    }
    private func endMeasure() { ruler = []; rulerHeights = nil; drawRuler() }
    private func addRulerPoint(_ p: Coordinate) { ruler.append(p); rulerHeights = nil; fillMeasure(); drawRuler(); measureHeights() }
    /// Map taps: the ruler takes them while measuring; a tap elsewhere closes a point card.
    private func tapped(_ x: Double, _ y: Double) -> Bool {
        if let line = snapLine {
            if let hit = terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1), snapLine == line { addAt(p, back: snapBack) }
            return true
        }
        if mode == .measure {
            if let hit = terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1) { addRulerPoint(p) }
            return true
        }
        if mode == .edit, let place = onPlace {
            if let hit = terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1) { place(p) }
            return true
        }
        if mode == .point { hide(); return true }
        // A waypoint pin (drawn by the renderer): its picture stands on its point.
        if let w = waypointAt(x, y) { showWaypoint(w); return true }
        return false
    }
    private func measureHeights() {
        if ruler.count < 2 { return }
        let points = ruler
        loader.trackProfile(points) { [weak self] values, fine in
            guard let self = self, self.mode == .measure, self.ruler == points, fine else { return }
            let t = NativeGeo.totals(values.map { $0.height })
            if t.complete { self.rulerHeights = (t.ascent, t.descent); self.fillMeasure() }
        }
    }
    private func declination(_ p: Coordinate) -> Double? { magnetic?.declination(p.latitude, p.longitude, MagneticModel.year(Recorder.now())) }
    private func bearings(_ a: Coordinate, _ b: Coordinate) -> String {
        let t = FieldGeo.bearing(a, b)
        return "\(FieldGeo.degrees(t)) T" + (declination(a).map { " · \(FieldGeo.degrees(t - $0)) M" } ?? "")
    }
    private func fillMeasure() {
        clear()
        let total = FieldGeo.length(ruler)
        let head = NativeUi.row(spacing: 10)
        let t = title(ruler.count < 2 ? "Measure" : FieldGeo.distance(total)); t.setContentHuggingPriority(.required, for: .horizontal)
        head.addArrangedSubview(t)
        if ruler.count >= 2 {
            let b = NativeUi.text(bearings(ruler[ruler.count - 2], ruler[ruler.count - 1]), 13.5); b.numberOfLines = 1
            b.setContentHuggingPriority(.defaultLow, for: .horizontal); b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            head.addArrangedSubview(b)
        } else { head.addArrangedSubview(UIView()) }
        content.addArrangedSubview(head)
        let detail: String
        if ruler.isEmpty { detail = "Tap the map where to measure from." }
        else if ruler.count == 1 { detail = "Tap the map to measure to." }
        else {
            let parts = [ruler.count > 2 ? "\(ruler.count - 1) legs · bearing of the last" : nil,
                         rulerHeights.map { "\(FieldGeo.height($0.0)) up · \(FieldGeo.height($0.1)) down" }].compactMap { $0 }
            detail = parts.isEmpty ? "Tap to add more points." : parts.joined(separator: " · ")
        }
        content.addArrangedSubview(padded(muted(detail, 12), top: 2, bottom: 10))
        let some = !ruler.isEmpty, line = ruler.count >= 2
        content.addArrangedSubview(buttons([
            button("Undo", enabled: some) { [weak self] in
                guard let self = self, !self.ruler.isEmpty else { return }
                self.ruler.removeLast(); self.rulerHeights = nil; self.fillMeasure(); self.drawRuler(); self.measureHeights()
            },
            button("Clear", enabled: some) { [weak self] in self?.ruler = []; self?.rulerHeights = nil; self?.fillMeasure(); self?.drawRuler() },
            button("Save as route", primary: true, enabled: line) { [weak self] in
                guard let self = self, self.ruler.count >= 2 else { return }
                let points = self.ruler; self.hide(); self.planner.importLine("Measured line", points)
            }]))
    }
    private func drawRuler() { overlays(); rebuildPins() }

    // ---- Recording ----
    private func recordTapped() { if recorder.state == .IDLE { startRecording() } else { showRecording() } }
    private func startRecording() {
        switch recorder.authorised() {
        case nil: recorder.requestPermission()
        case false?: Toast.show(terrain, "Recording needs location. Allow it for Razorback Maps in Settings.")
        case true?: begin()
        }
    }
    private func begin() {
        if recorder.reducedAccuracy { Toast.show(terrain, "Precise location is off: the track will be rough. Turn on Precise Location for Razorback Maps in Settings.") }
        // The route that is open is followed: the Lock Screen says what is left of it.
        let route = planner.guide()
        recorder.start(route); showRecording()
        Toast.show(terrain, route.map { "Recording started, following \($0.name)" } ?? "Recording started", long: false)
    }
    /// The route chosen for the recording to follow is open.
    private func follow() {
        guard recorder.state != .IDLE, let route = planner.guide() else { return }
        if recorder.guide?.id != route.id { recorder.follow(route); Toast.show(terrain, "Now following \(route.name)", long: false) }
        showRecording()
    }
    /// The recording's bar is the list of routes to follow; the recording waits meanwhile
    /// ([resumeAfter]: it was going, and goes on once the list is left).
    private var choosing = false, resumeAfter = false
    /// The list is left, however: a route chosen, back, another bar, or the app no longer in front.
    private func endChoosing() {
        guard choosing else { return }
        choosing = false; recordViews = nil; recordPaused = nil
        if resumeAfter { resumeAfter = false; recorder.resume() }
    }
    private func leaveChoosing() { if choosing { endChoosing(); fillRecording() } }
    /// Which saved route to follow: a list as "Paint along a route"'s, in the recording's place.
    private func chooseRoute() {
        let controller = planner.controller, now = recorder.guide?.id, records = controller.state.records
        if records.isEmpty { Toast.show(terrain, "No routes yet. Draw or import a route first."); return }
        if graphOpen { graphOpen = false; showGraph(0) }
        choosing = true; if recorder.state == .RECORDING { resumeAfter = true; recorder.pause() }
        clear()
        let heading = NativeUi.row(spacing: 10)
        let arrow = ActionButton(type: .custom); NativeUi.back(arrow, "", to: "Recording"); arrow.action = { [weak self] in self?.leaveChoosing() }
        arrow.contentEdgeInsets = UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 6)
        arrow.heightAnchor.constraint(equalToConstant: 40).isActive = true
        heading.addArrangedSubview(arrow)
        heading.addArrangedSubview(NativeUi.text("Follow a route", 16, bold: true))
        heading.addArrangedSubview(UIView())
        content.addArrangedSubview(heading)
        content.addArrangedSubview(padded(muted(resumeAfter ? "Recording paused while you choose" : "Recording paused", 12), bottom: 4))
        let list = NativeUi.column()
        for r in records {
            var points: [Coordinate] = []
            let thumb = DrawnView { c, b in OfflineUi.drawRoute(points, c, b) }
            thumb.backgroundColor = NativeUi.chip; thumb.layer.cornerRadius = 8; thumb.clipsToBounds = true; thumb.isUserInteractionEnabled = false
            thumb.widthAnchor.constraint(equalToConstant: 54).isActive = true; thumb.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let text = NativeUi.column()
            let name = NativeUi.text(r.name, 13.5, bold: true); name.numberOfLines = 2; text.addArrangedSubview(name)
            text.addArrangedSubview(NativeUi.text("\(FieldGeo.distance(r.lengthMeters)) · opened \(NativeUi.ago(r.updatedMillis))", 11.5, color: NativeUi.detail))
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let action = NativeUi.text(r.id == now ? "Following" : "Follow", 13, color: r.id == now ? NativeUi.muted : NativeUi.link, bold: true)
            action.setContentHuggingPriority(.required, for: .horizontal); action.setContentCompressionResistancePriority(.required, for: .horizontal)
            let stack = NativeUi.row(spacing: 12); stack.isUserInteractionEnabled = false
            stack.addArrangedSubview(thumb); stack.addArrangedSubview(text); stack.addArrangedSubview(action)
            let row = TapRow { [weak self] in self?.leaveChoosing(); if r.id != now { self?.planner.openToFollow(r.id) } }
            row.pin(stack, top: 6, leading: 0, bottom: 6, trailing: 4)
            row.isAccessibilityElement = true; row.accessibilityLabel = "Follow \(r.name)"; row.accessibilityTraits = .button
            list.addArrangedSubview(row)
            controller.loadOther(r.id) { route in if let route = route { points = route.points; thumb.setNeedsDisplay() } }
        }
        let scroll = UIScrollView(); scroll.pin(list, top: 0, leading: 0, bottom: 0, trailing: 0)
        list.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(280, 62 * CGFloat(records.count) + 8)).isActive = true
        content.addArrangedSubview(scroll)
        if now != nil {
            let stop = button("Stop following") { [weak self] in self?.recorder.unfollow(); self?.leaveChoosing() }
            stop.heightAnchor.constraint(equalToConstant: 38).isActive = true
            content.addArrangedSubview(padded(stop, top: 6))
        }
    }
    /// Its heights or huts came after the start.
    private func guideReady() {
        guard let had = recorder.guide, let next = planner.guide(), let a = had.line.first?.point, let b = next.line.first?.point,
              let y = had.line.last?.point, let z = next.line.last?.point else { return }
        let measured = had.line.contains { $0.height != nil }
        // The same line, as first read (a closer look at part of it changes nothing here).
        if had.id != next.id || !had.huts.isEmpty || (measured && next.huts.isEmpty) || !next.line.contains(where: { $0.height != nil }) { return }
        if a == b && FieldGeo.meters(y, z) < 1 && abs(had.length - next.length) < had.length * 0.02 + 5 { recorder.follow(next) }
    }
    // Rebuilt: after the waypoint editor the bar's views are not the recording's.
    private func showRecording() { returnToRecording = false; open(.record); dropped = nil; rebuildPins(); recordViews = nil; recordPaused = nil; fillRecording() }
    private var recordViews: [UILabel]?, recordPaused: Bool?, recordGuide: String?
    private func fillRecording() {
        if recorder.state == .IDLE { hide(); return }
        if choosing { return }
        let paused = recorder.state == .PAUSED
        let headline = "\(paused ? "Paused" : "Recording") · \(FieldGeo.duration(recorder.elapsed()))"
        let gps = recorder.accuracy.map { "GPS ±\(Int($0.rounded())) m" } ?? "Finding GPS…"
        let values = [FieldGeo.distance(recorder.distance), FieldGeo.height(recorder.ascent), paused ? "—" : FieldGeo.speed(recorder.speed), recorder.altitude.map(FieldGeo.height) ?? "—"]
        let way = recorder.guide.map { g -> String in
            let a = g.ahead(); return a.name == g.name ? "Following \(g.name) · \(a.note)" : "Following \(g.name) · \(a.name), \(a.note)"
        }
        // Built again when it is paused or follows another route.
        if let views = recordViews, recordPaused == paused, recordGuide == recorder.guide?.id, !content.arrangedSubviews.isEmpty, views[0].window != nil {
            views[0].text = headline; views[1].text = gps; for i in 0..<4 { views[i + 2].text = values[i] }
            if let way = way { views[6].text = way }
            if graphHeight.constant > 0 { feedGraph() }
            return
        }
        clear(); recordPaused = paused; recordGuide = recorder.guide?.id
        let colour = paused ? NativeUi.muted : NativeUi.orange
        let dot = UIView(); dot.backgroundColor = colour; dot.layer.cornerRadius = 4.5
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true; dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
        let head = UILabel(); head.text = headline; head.font = NativeUi.buttonFont(13.5); head.textColor = colour
        head.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let acc = muted(gps, 11.5); acc.numberOfLines = 1; acc.setContentHuggingPriority(.required, for: .horizontal)
        let top = NativeUi.row(spacing: 7); top.addArrangedSubview(dot); top.addArrangedSubview(head); top.addArrangedSubview(acc)
        content.addArrangedSubview(top)
        let along = NativeUi.text(way ?? "", 13); along.numberOfLines = 1; along.lineBreakMode = .byTruncatingTail
        if way != nil {
            let change = NativeUi.text("Change", 13); change.font = NativeUi.buttonFont(13); change.textColor = NativeUi.link
            along.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); change.setContentHuggingPriority(.required, for: .horizontal)
            let line = NativeUi.row(spacing: 10); line.addArrangedSubview(along); line.addArrangedSubview(change); line.isUserInteractionEnabled = false
            let tap = ActionButton(type: .system); tap.action = { [weak self] in self?.chooseRoute() }
            tap.pin(line, top: 0, leading: 0, bottom: 0, trailing: 0); tap.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            tap.isAccessibilityElement = true; tap.accessibilityLabel = "Change the route followed"
            content.addArrangedSubview(tap)
        }
        let row = NativeUi.row(); row.distribution = .fillEqually; row.alignment = .top
        var valueViews: [UILabel] = []
        for (label, value) in zip(["Distance", "Ascent", "Speed", "Elevation"], values) { let (v, l) = stat(label, value); row.addArrangedSubview(v); valueViews.append(l) }
        content.addArrangedSubview(padded(row, top: 8, bottom: 10))
        recordViews = [head, acc] + valueViews + [along]
        // The Elevation figure opens and closes the graph too (as pulling the bar up does).
        if let last = row.arrangedSubviews.last { last.isUserInteractionEnabled = true; last.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleGraph))) }
        if way == nil {
            let choose = button("Follow a route") { [weak self] in self?.chooseRoute() }
            choose.titleLabel?.font = NativeUi.buttonFont(13.5); choose.heightAnchor.constraint(equalToConstant: 40).isActive = true
            content.addArrangedSubview(padded(choose, bottom: 8))
        }
        content.addArrangedSubview(graphBox)
        let discard = button("Discard") { [weak self] in self?.discardRecording() }
        discard.setTitleColor(NativeUi.orange, for: .normal); discard.accessibilityLabel = "Discard recording"
        content.addArrangedSubview(buttons([
            discard,
            button(paused ? "Resume" : "Pause") { [weak self] in guard let self = self else { return }; if paused { self.recorder.resume() } else { self.recorder.pause() } },
            button("Waypoint") { [weak self] in
                guard let self = self else { return }
                guard let at = self.recorder.fixes.last else { Toast.show(self.terrain, "Waiting for a GPS fix.", long: false); return }
                self.returnToRecording = true; self.editWaypoint(nil, at.point, at.altitude)
            },
            button("Stop & save", primary: true) { [weak self] in self?.stopRecording() }]))
    }
    private func discardRecording() {
        Popups.confirm("Discard this recording? It cannot be recovered.", "Discard", danger: true) { [weak self] in
            guard let self = self else { return }
            self.recorder.discard(); if self.mode == .record { self.hide() }
        }
    }
    private func stopRecording() {
        let field = LimitedField(80)
        field.text = recorder.defaultName(); field.font = NativeUi.font(15); field.textColor = NativeUi.ink
        field.backgroundColor = NativeUi.surface; field.layer.cornerRadius = 10
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true; field.clearButtonMode = .whileEditing; field.returnKeyType = .done
        field.onReturn = { [weak field] in field?.resignFirstResponder() }
        let summary = "\(FieldGeo.distance(recorder.distance)) · \(FieldGeo.duration(recorder.elapsed())) · \(FieldGeo.height(recorder.ascent)) up"
        Popups.dialog("Save recording", message: summary, view: field, buttons: [
            Popups.Button("Discard", .danger) { [weak self] in self?.discardRecording() },
            Popups.Button("Keep recording"),
            Popups.Button("Save", .primary) { [weak self] in
                guard let self = self else { return }
                let typed = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = typed.isEmpty ? self.recorder.defaultName() : typed
                // The recording is kept (paused) until its route is stored: nothing is lost if that fails.
                self.recorder.pause()
                self.planner.controller.importTrack(self.recorder.routeId(), name, self.recorder.fixes.map { $0.point }) { [weak self] points, problem in
                    guard let self = self else { return }
                    if let points = points {
                        self.recorder.saved(points); if self.mode == .record { self.hide() }
                        Toast.show(self.terrain, "Saved to your routes", long: false)
                    } else { Toast.show(self.terrain, "Not saved. \(problem ?? "") Your recording is paused, not lost.") }
                }
            }])
        DispatchQueue.main.async { field.becomeFirstResponder(); field.selectAll(nil) }
    }
    private func recordingChanged() {
        if !inSight { return }
        redrawButtons(); planner.refreshWalk()
        if recorder.state != .IDLE {
            if tick == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.recorder.settle()
                    if !self.inSight { return }
                    self.drawRecording()
                    if self.mode == .record { self.fillRecording() }
                    self.updateRecordLabel()
                }
                RunLoop.main.add(t, forMode: .common); tick = t
            }
        } else { tick?.invalidate(); tick = nil }
        if mode == .record { fillRecording() }
        drawRecording()
    }
    /// The line and dot, at most every 2 s; the tick catches up when several fixes came at once.
    private func drawRecording() {
        let now = CACurrentMediaTime()
        let count = recorder.state == .IDLE ? 0 : recorder.fixes.count
        if count != recordingDrawn && (now - recordingLineAt >= 2 || count == 0) { recordingLineAt = now; recordingDrawn = count; overlays(); rebuildPins() }
    }
    private func updateRecordLabel() {
        let shown = recorder.state != .IDLE
        if recordChip.isHidden == shown { recordChip.isHidden = !shown; onRecordChip(shown) }
        guard shown else { return }
        let time = FieldGeo.duration(recorder.elapsed()), text = "\(time) · \(FieldGeo.distance(recorder.distance))"
        if recordChipLabel.text != text { recordChipLabel.text = text }
        recordChip.accessibilityLabel = recorder.state == .PAUSED ? "Recording paused. Show recording." : "Recording \(time). Show recording."
    }
    private func redrawButtons() { updateRecordLabel(); recordChipDrawn?.setNeedsDisplay() }

    // ---- Kea menu: Create new ----
    /// The kea menu's Create new: a small menu under the button (Route, Track, Waypoint,
    /// Offline map, Import GPX, then Measure under a line). A tap elsewhere closes it.
    func showCreate(_ anchor: UIView) {
        let idle = recorder.state == .IDLE
        func go(_ action: @escaping () -> Void) -> () -> Void { { [weak self] in self?.planner.dismissDrawer(); action() } }
        Popups.menu(anchor, [
            Popups.Item("Route", icon: { c, b in FieldUi.drawCreate(c, b, 0) }, go { [weak self] in self?.planner.newRoute() }),
            Popups.Item(idle ? "Record" : "Recording · \(FieldGeo.duration(recorder.elapsed()))", icon: { [weak self] c, b in self?.drawRecordIcon(c, b) },
                        description: idle ? "Record a GPS track" : "Show recording", go { [weak self] in self?.recordTapped() }),
            Popups.Item("Waypoint", icon: { c, b in FieldUi.drawWaypoint(c, b, 0, pin: false) }, description: "Add a waypoint here", go { [weak self] in self?.waypointHere() }),
            Popups.Item("Offline map", icon: { c, b in FieldUi.drawCreate(c, b, 1) }, description: "Create a new offline download", go { [weak self] in self?.planner.onOffline() }),
            Popups.Item("Import GPX", icon: { c, b in FieldUi.drawCreate(c, b, 2) }, go { [weak self] in self?.planner.importGpx() }),
            Popups.Item("Measure", icon: { c, b in FieldUi.drawRuler(c, b, true) }, divider: true, description: "Measure distance and bearing", go { [weak self] in self?.startMeasure(nil) }),
        ], alignStart: true)
    }
    /// Line icons for the Create new list (24-unit paths): 0 route, 1 offline map, 2 import.
    static func drawCreate(_ c: CGContext, _ b: CGRect, _ kind: Int) {
        let u = b.width / 24
        c.saveGState(); c.translateBy(x: b.minX, y: b.minY); c.scaleBy(x: u, y: u)
        c.setLineCap(.round); c.setLineJoin(.round)
        switch kind {
        case 0:
            c.setStrokeColor(NativeUi.argb(FieldUi.RECORD_LINE).cgColor); c.setLineWidth(2.4)
            c.move(to: CGPoint(x: 4, y: 18)); c.addCurve(to: CGPoint(x: 13, y: 14), control1: CGPoint(x: 7, y: 12), control2: CGPoint(x: 10, y: 20))
            c.addCurve(to: CGPoint(x: 20, y: 6), control1: CGPoint(x: 16, y: 8), control2: CGPoint(x: 18, y: 8)); c.strokePath()
            c.setFillColor(NativeUi.rgb(46, 125, 70).cgColor); c.fillEllipse(in: CGRect(x: 1.6, y: 15.6, width: 4.8, height: 4.8))
            c.setFillColor(NativeUi.rgb(216, 52, 43).cgColor); c.fillEllipse(in: CGRect(x: 17.6, y: 3.6, width: 4.8, height: 4.8))
        case 1:
            c.setStrokeColor(NativeUi.ink.cgColor); c.setLineWidth(2.2)
            c.move(to: CGPoint(x: 12, y: 4)); c.addLine(to: CGPoint(x: 12, y: 15))
            c.move(to: CGPoint(x: 7, y: 10)); c.addLine(to: CGPoint(x: 12, y: 15)); c.addLine(to: CGPoint(x: 17, y: 10))
            c.move(to: CGPoint(x: 5, y: 20)); c.addLine(to: CGPoint(x: 19, y: 20)); c.strokePath()
        default:
            c.setStrokeColor(NativeUi.ink.cgColor); c.setLineWidth(1.9)
            c.move(to: CGPoint(x: 6, y: 3)); c.addLine(to: CGPoint(x: 14, y: 3)); c.addLine(to: CGPoint(x: 18, y: 7)); c.addLine(to: CGPoint(x: 18, y: 21)); c.addLine(to: CGPoint(x: 6, y: 21)); c.closePath()
            c.move(to: CGPoint(x: 12, y: 10)); c.addLine(to: CGPoint(x: 12, y: 17))
            c.move(to: CGPoint(x: 9, y: 14)); c.addLine(to: CGPoint(x: 12, y: 17)); c.addLine(to: CGPoint(x: 15, y: 14)); c.strokePath()
        }
        c.restoreGState()
    }
    /// A new waypoint: its bar opens at once, and it goes where the map is tapped (a note at
    /// the top says so; tap it to cancel). Another tap moves it.
    private func waypointHere() {
        hide(); editWaypoint(nil, nil, nil)
        showHint("Tap the map to place a waypoint") { [weak self] in self?.hide() }
    }
    private func showHint(_ words: String, _ cancelled: @escaping () -> Void) {
        placeHint?.removeFromSuperview()
        let view = TapRow(cancelled)
        // One compact line (the words at their size), a little lower; Cancel in red.
        view.backgroundColor = NativeUi.glass; view.layer.cornerRadius = 14; view.elevate(6)
        let row = NativeUi.row(spacing: 10); row.isUserInteractionEnabled = false; row.alignment = .center
        let label = NativeUi.text(words, 13.5, color: NativeUi.ink); label.font = NativeUi.buttonFont(13.5); label.numberOfLines = 1
        row.addArrangedSubview(label)
        let cancel = NativeUi.text("Cancel", 13.5, color: NativeUi.orange, bold: true); cancel.numberOfLines = 1
        cancel.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(cancel)
        view.pin(row, top: 6, leading: 12, bottom: 6, trailing: 12)
        view.transform = CGAffineTransform(translationX: 16, y: 16)
        view.isAccessibilityElement = true; view.accessibilityLabel = "\(words). Cancel"
        Popups.add(view); placeHint = view
    }

    // ---- Waypoints along a track ----
    /// Saved waypoints within [max] metres of [line]: (distance along, name, kind) for its profile.
    func near(_ line: [Coordinate], max: Double = 50) -> [(Double, String, Int)] {
        if line.count < 2 { return [] }
        return waypoints.all.filter { DocTracks.distanceTo(line, $0.point) <= max }
            .map { (DocTracks.along(line, $0.point), $0.name.isEmpty ? Waypoint.KINDS[$0.kind] : $0.name, $0.kind) }
    }
    /// The waypoints changed (a track's profile redraws its pins).
    var onWaypoints: () -> Void = {}
    /// Where Save or Cancel goes after a waypoint added from a track (back to it).
    private var afterTrack: (() -> Void)?
    /// Waiting for a map tap to place a waypoint for a route (anywhere: on the line or off it).
    private var snapLine: [Coordinate]?, snapBack: () -> Void = {}
    /// A new waypoint at [p] for a route; Save and Cancel (and ×) go back with [back].
    func addAt(_ p: Coordinate, back: @escaping () -> Void) { snapLine = nil; endPlace(); afterTrack = back; editWaypoint(nil, p, nil) }
    /// A waypoint for a route is being placed or edited (the route stays open, its sheet put away).
    var forRoute: Bool { snapLine != nil || afterTrack != nil }
    private let backArrow = ActionButton(type: .custom)
    private var detour: (() -> Void)?
    /// Shows Back to [again] (the route this waypoint card was opened over) while the card is up.
    @discardableResult
    func backTo(_ again: @escaping () -> Void) -> Bool {
        if mode != .waypoint { return false }; detour = again
        if let head = content.arrangedSubviews.first?.subviews.first as? UIStackView { placeBack(head) }
        return true
    }
    /// The arrow leads the waypoint's name row (on the name's line, the name kept where it was).
    private func placeBack(_ head: UIStackView) {
        backArrow.removeFromSuperview()
        guard detour != nil else { backArrow.isHidden = true; return }
        backArrow.isHidden = false
        head.insertArrangedSubview(backArrow, at: 0)
    }
    /// The bar closed (×, Back, or another bar opening).
    var onHidden: () -> Void = {}
    /// "Add waypoint" on a track: the next map tap, moved onto [line], places a new waypoint.
    func placeOn(_ line: [Coordinate], back: @escaping () -> Void) {
        if line.count < 2 { return }
        snapLine = line; snapBack = back
        showHint("Tap the map to place a waypoint") { [weak self] in self?.cancelPlace(); back() }
    }
    /// Stops waiting for a tap on a track.
    func cancelPlace() { if snapLine != nil { snapLine = nil; endPlace() } }
    private func endPlace() { placeHint?.removeFromSuperview(); placeHint = nil }

    // ---- Lines and pins on the map ----
    private func overlays() {
        var paths: [([Coordinate], Int32, Int32)] = []
        if recorder.state != .IDLE && recorder.fixes.count >= 2 { paths.append((recordedLine.of(recorder.fixes), FieldUi.RECORD_LINE, -1)) }
        if ruler.count >= 2 { paths.append((ruler, FieldUi.RULER_LINE, -1)) }
        planner.overlayPaths(paths)
    }
    private func dot(_ fill: UIColor, _ ring: UIColor) -> MapSpriteImage {
        let key = "\(fill.description)|\(ring.description)"
        if let d = dotImages[key] { return d }
        let d = MapSprites.drawn(CGSize(width: 14, height: 14)) { c, b in
            c.setFillColor(fill.cgColor); c.fillEllipse(in: b.insetBy(dx: 1, dy: 1))
            c.setStrokeColor(ring.cgColor); c.setLineWidth(2); c.strokeEllipse(in: b.insetBy(dx: 1, dy: 1))
        }
        dotImages[key] = d; return d
    }
    private func pinImage(_ kind: Int) -> MapSpriteImage {
        if let p = pinImages[kind] { return p }
        let p = MapSprites.drawn(CGSize(width: 28, height: 38)) { c, b in FieldUi.drawWaypoint(c, b, kind, pin: true) }
        pinImages[kind] = p; return p
    }
    /// The pictures fixed to the map (waypoint pins, the recording dot, ruler points and their
    /// legs, a held point), drawn by the renderer with the map's names so they stay on the ground.
    private func rebuildPins() {
        var out: [MapSprite] = []
        let shown = showWaypoints ? waypoints.all : []
        for w in shown { out.append(MapSprite(point: w.point, image: pinImage(w.kind), bottom: true, minZoom: MapLayerRules.FAR_TRACKS_ZOOM)) }
        if recorder.state != .IDLE, let f = recorder.fixes.last { out.append(MapSprite(point: f.point, image: dot(NativeUi.argb(FieldUi.RECORD_LINE), .white))) }
        for (i, p) in ruler.enumerated() {
            let fill: UIColor = i == 0 ? NativeUi.rgb(46, 125, 70) : i == ruler.count - 1 ? NativeUi.rgb(216, 52, 43) : .white
            out.append(MapSprite(point: p, image: dot(fill, fill == .white ? NativeUi.argb(FieldUi.RULER_LINE) : .white)))
        }
        if ruler.count >= 2 {
            for i in 1..<ruler.count {
                let a = ruler[i - 1], b = ruler[i]
                guard let mid = Coordinate.valid((a.longitude + b.longitude) / 2, (a.latitude + b.latitude) / 2) else { continue }
                let label = PaddedLabel(); label.insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
                label.text = "\(FieldGeo.distance(FieldGeo.meters(a, b))) · \(FieldGeo.degrees(FieldGeo.bearing(a, b)))"
                label.font = NativeUi.buttonFont(11); label.textColor = NativeUi.ink; label.backgroundColor = NativeUi.glass
                label.layer.cornerRadius = 10; label.clipsToBounds = true
                label.sizeToFit()
                out.append(MapSprite(point: mid, image: MapSprites.of(label)))
            }
        }
        if let p = dropped { out.append(MapSprite(point: p, image: targetImage)) }
        pins = shown
        onSprites(out)
        // Where the pins stand on screen, for taps on them.
        terrain.pins(shown.map { $0.point })
    }
    private func place(_ points: [Coordinate], _ positions: [Float]) { if points.count == pins.count { pinPositions = positions } }
    /// The waypoint whose pin is under a tap (pixels), if any.
    private func waypointAt(_ x: Double, _ y: Double) -> Waypoint? {
        if terrain.pose.zoom < MapLayerRules.FAR_TRACKS_ZOOM { return nil }
        let s = Float(terrain.pixelScaleValue), fx = Float(x), fy = Float(y)
        var best: Waypoint?, bestD = Float.greatestFiniteMagnitude
        for (i, w) in pins.enumerated() {
            if i * 3 + 2 >= pinPositions.count || pinPositions[i * 3 + 2] <= 0 { continue }
            let px = pinPositions[i * 3], py = pinPositions[i * 3 + 1]
            if fx < px - 18 * s || fx > px + 18 * s || fy < py - 42 * s || fy > py + 6 * s { continue }
            let d = abs(fx - px) + abs(fy - (py - 22 * s))
            if d < bestD { bestD = d; best = w }
        }
        return best
    }

    // ---- Drawn icons ----
    /// A waypoint's symbol: on a teardrop pin ([pin]) or in a round badge.
    static func drawWaypoint(_ c: CGContext, _ b: CGRect, _ kind: Int, pin: Bool) {
        let colour = NativeUi.argb(Waypoint.COLOURS[kind]).cgColor
        let w = b.width
        let r = pin ? w * 0.46 : min(w, b.height) * 0.48
        let cx = b.midX, cy = pin ? b.minY + r + 1 : b.midY
        if pin {
            c.setFillColor(UIColor(white: 0, alpha: 0.27).cgColor)
            c.fillEllipse(in: CGRect(x: cx - r * 0.45, y: b.maxY - 4, width: r * 0.9, height: 4))
            c.setFillColor(colour)
            c.move(to: CGPoint(x: cx, y: b.maxY - 2)); c.addLine(to: CGPoint(x: cx - r * 0.62, y: cy + r * 0.72)); c.addLine(to: CGPoint(x: cx + r * 0.62, y: cy + r * 0.72)); c.closePath(); c.fillPath()
        }
        c.setFillColor(colour); c.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(1.8)
        let ri = r - 0.9; c.strokeEllipse(in: CGRect(x: cx - ri, y: cy - ri, width: 2 * ri, height: 2 * ri))
        symbol(c, kind, cx, cy, r * 0.52, colour)
    }
    private static func symbol(_ c: CGContext, _ kind: Int, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ colour: CGColor) {
        func tri(_ points: [(CGFloat, CGFloat)]) { c.move(to: CGPoint(x: points[0].0, y: points[0].1)); for p in points.dropFirst() { c.addLine(to: CGPoint(x: p.0, y: p.1)) }; c.closePath(); c.fillPath() }
        c.setFillColor(UIColor.white.cgColor)
        switch kind {
        case 0:  // Camp: a tent with its door
            tri([(x, y - s), (x + s * 1.05, y + s * 0.8), (x - s * 1.05, y + s * 0.8)])
            c.setFillColor(colour); tri([(x, y - s * 0.05), (x + s * 0.35, y + s * 0.8), (x - s * 0.35, y + s * 0.8)])
        case 1:  // Water: a drop
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x, y: y - s * 1.05))
            p.addCurve(to: CGPoint(x: x + s * 0.85, y: y + s * 0.3), control1: CGPoint(x: x + s * 0.4, y: y - s * 0.4), control2: CGPoint(x: x + s * 0.85, y: y))
            p.addCurve(to: CGPoint(x: x, y: y + s * 1.05), control1: CGPoint(x: x + s * 0.85, y: y + s * 0.8), control2: CGPoint(x: x + s * 0.45, y: y + s * 1.05))
            p.addCurve(to: CGPoint(x: x - s * 0.85, y: y + s * 0.3), control1: CGPoint(x: x - s * 0.45, y: y + s * 1.05), control2: CGPoint(x: x - s * 0.85, y: y + s * 0.8))
            p.addCurve(to: CGPoint(x: x, y: y - s * 1.05), control1: CGPoint(x: x - s * 0.85, y: y), control2: CGPoint(x: x - s * 0.4, y: y - s * 0.4))
            p.closeSubpath(); c.addPath(p); c.fillPath()
        case 2:  // Hazard: an exclamation mark
            c.addPath(CGPath(roundedRect: CGRect(x: x - s * 0.17, y: y - s * 0.95, width: s * 0.34, height: s * 1.3), cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil)); c.fillPath()
            c.fillEllipse(in: CGRect(x: x - s * 0.19, y: y + s * 0.56, width: s * 0.38, height: s * 0.38))
        case 3:  // Photo: a camera
            c.addPath(CGPath(roundedRect: CGRect(x: x - s, y: y - s * 0.55, width: s * 2, height: s * 1.35), cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)); c.fillPath()
            c.fill(CGRect(x: x - s * 0.35, y: y - s * 0.8, width: s * 0.7, height: s * 0.3))
            c.setFillColor(colour); c.fillEllipse(in: CGRect(x: x - s * 0.38, y: y + s * 0.12 - s * 0.38, width: s * 0.76, height: s * 0.76))
        default:  // Flag
            c.fill(CGRect(x: x - s * 0.7, y: y - s * 0.95, width: s * 0.22, height: s * 1.95))
            tri([(x - s * 0.5, y - s * 0.95), (x + s * 0.9, y - s * 0.55), (x - s * 0.5, y - s * 0.1)])
        }
    }
    /// The dropped pin: a red dot in a ring.
    static func drawTarget(_ c: CGContext, _ b: CGRect) {
        let cx = b.midX, cy = b.midY, r = b.width / 2 - 3
        c.setStrokeColor(UIColor(white: 1, alpha: 0.6).cgColor); c.setLineWidth(4); c.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        let red = NativeUi.rgb(216, 52, 43).cgColor
        c.setStrokeColor(red); c.setLineWidth(2); c.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        c.setFillColor(red); c.fillEllipse(in: CGRect(x: cx - 5.5, y: cy - 5.5, width: 11, height: 11))
        c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(1.8); c.strokeEllipse(in: CGRect(x: cx - 5.5, y: cy - 5.5, width: 11, height: 11))
    }
    /// Record: a red dot; recording: a red square on pale red (stop-like); paused: two bars.
    private func drawRecordIcon(_ c: CGContext, _ b: CGRect) {
        let cx = b.midX, cy = b.midY, u = b.width / 24
        let red = NativeUi.argb(FieldUi.RECORD_LINE)
        switch recorder.state {
        case .IDLE: c.setFillColor(red.cgColor); c.fillEllipse(in: CGRect(x: cx - 7 * u, y: cy - 7 * u, width: 14 * u, height: 14 * u))
        case .RECORDING:
            c.setFillColor(red.withAlphaComponent(0.2).cgColor); c.fillEllipse(in: CGRect(x: cx - 10 * u, y: cy - 10 * u, width: 20 * u, height: 20 * u))
            c.setFillColor(red.cgColor); c.addPath(CGPath(roundedRect: CGRect(x: cx - 5 * u, y: cy - 5 * u, width: 10 * u, height: 10 * u), cornerWidth: 1.5 * u, cornerHeight: 1.5 * u, transform: nil)); c.fillPath()
        case .PAUSED:
            c.setFillColor(red.cgColor)
            c.addPath(CGPath(roundedRect: CGRect(x: cx - 5.5 * u, y: cy - 6 * u, width: 4 * u, height: 12 * u), cornerWidth: u, cornerHeight: u, transform: nil))
            c.addPath(CGPath(roundedRect: CGRect(x: cx + 1.5 * u, y: cy - 6 * u, width: 4 * u, height: 12 * u), cornerWidth: u, cornerHeight: u, transform: nil)); c.fillPath()
        }
    }
    /// A ruler: a slanted bar with ticks (ink; blue while measuring).
    static func drawRuler(_ c: CGContext, _ b: CGRect, _ on: Bool) {
        let u = b.width / 24
        c.saveGState()
        c.translateBy(x: b.minX + 12 * u, y: b.minY + 12 * u); c.rotate(by: -.pi / 4); c.translateBy(x: -12 * u, y: -12 * u)
        c.setStrokeColor((on ? NativeUi.argb(RULER_LINE) : NativeUi.ink).cgColor); c.setLineWidth(1.8 * u); c.setLineCap(.round); c.setLineJoin(.round)
        c.addPath(CGPath(roundedRect: CGRect(x: 2.5 * u, y: 8.5 * u, width: 19 * u, height: 7 * u), cornerWidth: 1.5 * u, cornerHeight: 1.5 * u, transform: nil)); c.strokePath()
        for i in 1...5 {
            let x = 2.5 * u + CGFloat(i) * 19 * u / 6
            c.move(to: CGPoint(x: x, y: 8.5 * u)); c.addLine(to: CGPoint(x: x, y: 8.5 * u + (i % 2 == 0 ? 3.5 : 2.2) * u))
        }
        c.strokePath()
        c.restoreGState()
    }
}

/// Pictures for the map's label atlas (2 px per point, premultiplied RGBA rows top first).
enum MapSprites {
    static let SCALE: CGFloat = 2
    /// A picture drawn in a [size] (points) box.
    static func drawn(_ size: CGSize, _ draw: (CGContext, CGRect) -> Void) -> MapSpriteImage {
        let w = max(1, Int(ceil(size.width * SCALE))), h = max(1, Int(ceil(size.height * SCALE)))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            // UIKit's way up: y down from the top.
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: SCALE, y: -SCALE)
            UIGraphicsPushContext(c); draw(c, CGRect(origin: .zero, size: size)); UIGraphicsPopContext()
        }
        return MapSpriteImage(pixels, w, h)
    }
    /// [view] as laid out (its bounds) drawn into a picture.
    static func of(_ view: UIView) -> MapSpriteImage {
        view.layoutIfNeeded()
        return drawn(view.bounds.size) { c, _ in view.layer.render(in: c) }
    }
}

/// The field bar: reports its height as it changes (Android's layout listener).
final class BarView: UIView {
    var onHeight: () -> Void = {}
    private var lastHeight: CGFloat = -1
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height != lastHeight { lastHeight = bounds.height; if !isHidden { onHeight() } }
    }
}
