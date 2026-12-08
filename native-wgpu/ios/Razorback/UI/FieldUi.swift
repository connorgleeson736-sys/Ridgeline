import CoreLocation
import UIKit

/// Tools for being out there (FieldUi.kt): press and hold the map for a point's grid
/// reference (Topo50 and NZTM), waypoints, a ruler with bearings, and GPS track recording.
/// They share one compact bottom bar, sized to what it shows; one bottom bar shows at a time.
final class FieldUi: NSObject, UIDocumentPickerDelegate {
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
    private enum Mode { case none, point, waypoint, edit, measure, record }
    private var mode = Mode.none
    /// After a waypoint added while recording, the recording bar comes back.
    private var returnToRecording = false

    // ---- Recording chip (left column, under locate; only while a track is recording) ----
    let recordChip = ActionButton(type: .custom)
    private weak var recordChipDrawn: DrawnView?
    private let recordChipLabel = UILabel()

    // ---- Pins over the map ----
    private let pinLayer = PassThroughView()
    private struct Pin { let at: Coordinate; let view: UIView; let ax: CGFloat; let ay: CGFloat }
    private var pins: [Pin] = []
    private var dropped: Coordinate?
    var showWaypoints = true { didSet { if oldValue != showWaypoints { rebuildPins() } } }

    // ---- Ruler ----
    private var ruler: [Coordinate] = []
    private var rulerHeights: (Double, Double)?
    // ---- Recording ----
    private var tick: Timer?
    private var recordingLineAt = 0.0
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
        let grip = UIView()
        let notch = UIView(); notch.backgroundColor = NativeUi.grip; notch.layer.cornerRadius = 2
        grip.pin(notch, width: 32, height: 4, centerX: true); notch.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        let x = ActionButton(type: .system); x.setTitle("×", for: .normal); x.titleLabel?.font = NativeUi.buttonFont(19); x.setTitleColor(NativeUi.ink, for: .normal)
        x.accessibilityLabel = "Close"; x.action = { [weak self] in self?.hide() }
        grip.pin(x, top: 0, bottom: 0, trailing: 0, width: 46)
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: 28)
        panel.pin(content, leading: 16, trailing: 16)
        content.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
        content.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor, constant: -12).isActive = true
        root.pin(panel, leading: 0, trailing: 0)
        panelBottom = panel.bottomAnchor.constraint(equalTo: root.bottomAnchor); panelBottom.isActive = true
        panel.topAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.topAnchor).isActive = true
        panel.onHeight = { [weak self] in self?.reportCover() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        // Pins ride just above the map.
        mapHost.insertSubview(pinLayer, aboveSubview: terrain)
        mapHost.pin(pinLayer, top: 0, leading: 0, bottom: 0, trailing: 0)
        terrain.onPins = { [weak self] points, positions in self?.place(points, positions) }
        terrain.onLongPress = { [weak self] x, y in
            guard let self = self, let hit = self.terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1) else { return }
            self.longPress(p)
        }
        planner.interceptTap = { [weak self] x, y in self?.tapped(x, y) ?? false }
        waypoints.onChange = { [weak self] in self?.rebuildPins() }
        recorderListener = recorder.listen { [weak self] in self?.recordingChanged() }
        recorder.onPermission = { [weak self] ok in
            guard let self = self else { return }
            if ok { self.begin() } else { Toast.show(self.terrain, "Recording needs location. Allow it for Razorback Maps in Settings.") }
        }
        recorder.restore()
        showWaypoints = loader.mapSettings.state.waypoints
        recordingChanged()
        rebuildPins()
    }
    deinit { recorder.unlisten(recorderListener); tick?.invalidate() }

    private func reportCover() {
        let h = panel.isHidden ? 0 : panel.bounds.height
        onCover(h); onInset(h)
    }
    /// The bar rides above the keyboard while a field in it is typed in.
    @objc private func keyboardChanged(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, root.window != nil else { return }
        let overlap = max(0, root.bounds.maxY - root.convert(end, from: nil).minY)
        let target = panel.isHidden ? 0 : -overlap
        if panelBottom.constant == target { return }
        panelBottom.constant = target
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: duration) { self.root.layoutIfNeeded() }
    }
    private func open(_ next: Mode) {
        let wasOpen = !panel.isHidden
        if next != .measure && mode == .measure { endMeasure() }
        mode = next; panel.isHidden = false
        root.bringSubviewToFront(panel)
        for v in root.subviews where v is PassThroughView { root.bringSubviewToFront(v) }
        if !wasOpen { onShown() }
        DispatchQueue.main.async { [weak self] in self?.root.layoutIfNeeded(); self?.reportCover() }
    }
    private func clear() { content.arrangedSubviews.forEach { $0.removeFromSuperview() }; recordViews = nil }
    /// Closes the bar (a recording carries on; the ruler is cleared).
    func hide() {
        if mode == .none && panel.isHidden { return }
        if mode == .measure { endMeasure() }
        root.endEditing(true)
        mode = .none; returnToRecording = false; dropped = nil; panel.isHidden = true; clear(); rebuildPins(); panelBottom.constant = 0; reportCover()
    }
    var isShown: Bool { !panel.isHidden }
    func back() -> Bool {
        if panel.isHidden { return false }
        if mode == .edit && returnToRecording { showRecording(); return true }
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
        for b in items { row.addArrangedSubview(b) }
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

    // ---- Point card (press and hold the map) ----
    private func longPress(_ p: Coordinate) {
        if mode == .measure { addRulerPoint(p); return }
        showPoint(p)
    }
    func showPoint(_ p: Coordinate) {
        open(.point); dropped = p; rebuildPins(); clear()
        let g = NzGrid.nztm(p), topo = NzGrid.topo50(g)
        let right = muted("", 12); right.numberOfLines = 1
        let head = title(topo ?? "Outside Topo50"); head.accessibilityLabel = topo.map { "Topo50 grid reference \($0)" } ?? "Outside Topo50"
        content.addArrangedSubview(headRow(head, right))
        let line = muted("NZTM \(NzGrid.nztmText(g)) · \(NzGrid.latLonText(p))", 11.5)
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
    private func showWaypoint(_ w: Waypoint) {
        open(.waypoint); dropped = nil; rebuildPins(); clear()
        let icon = DrawnView { c, b in FieldUi.drawWaypoint(c, b, w.kind, pin: false) }
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true; icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let head = NativeUi.row(spacing: 8)
        head.addArrangedSubview(icon)
        let name = title(w.title); name.setContentHuggingPriority(.defaultLow, for: .horizontal); name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        head.addArrangedSubview(name)
        let kind = muted(Waypoint.KINDS[w.kind], 12); kind.setContentHuggingPriority(.required, for: .horizontal)
        head.addArrangedSubview(kind)
        content.addArrangedSubview(head)
        let away = here().map { FieldGeo.distance(FieldGeo.meters($0, w.point)) + " away" }
        content.addArrangedSubview(padded(muted([NzGrid.topo50(w.point), w.height.map(FieldGeo.height), away].compactMap { $0 }.joined(separator: " · "), 12), top: 3))
        if !w.note.trimmingCharacters(in: .whitespaces).isEmpty { content.addArrangedSubview(padded(NativeUi.text(w.note, 13.5), top: 6)) }
        let delete = button("Delete") { [weak self] in
            Popups.confirm("Delete \(w.title)?", "Delete", danger: true) { self?.waypoints.delete(w.id); self?.hide() }
        }
        delete.setTitleColor(NativeUi.link, for: .normal)
        content.addArrangedSubview(padded(buttons([
            button("Edit") { [weak self] in self?.editWaypoint(w, w.point, w.height) },
            button("Measure") { [weak self] in self?.startMeasure(w.point) },
            delete]), top: 10))
    }
    private func editWaypoint(_ existing: Waypoint?, _ at: Coordinate, _ knownHeight: Double?) {
        let fromRecording = returnToRecording
        open(.edit); returnToRecording = fromRecording; dropped = at; rebuildPins(); clear()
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
        func describe() { whereLabel.text = [NzGrid.topo50(at), height.map(FieldGeo.height)].compactMap { $0 }.joined(separator: " · ") }
        describe()
        if height == nil { heightAt(at) { [weak self] h in guard let self = self, self.mode == .edit, self.dropped == at else { return }; height = h; describe() } }
        content.addArrangedSubview(padded(whereLabel, top: 6, bottom: 6))
        let note = field("Note (optional)", existing?.note ?? "", 500); note.autocapitalizationType = .sentences; note.accessibilityLabel = "Waypoint note"
        content.addArrangedSubview(note)
        content.addArrangedSubview(padded(buttons([
            button("Cancel") { [weak self] in
                guard let self = self else { return }
                self.root.endEditing(true)
                if self.returnToRecording { self.showRecording() } else if let e = existing { self.showWaypoint(e) } else { self.hide() }
            },
            button("Save", primary: true) { [weak self] in
                guard let self = self else { return }
                self.root.endEditing(true)
                let w = Waypoint(id: existing?.id ?? UUID().uuidString, name: (name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                 note: (note.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), point: at, height: height,
                                 created: existing?.created ?? Recorder.now())
                self.waypoints.save(w)
                Toast.show(self.terrain, "Waypoint saved", long: false)
                if self.returnToRecording { self.showRecording() } else { self.showWaypoint(w) }
            }]), top: 10))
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
        if mode == .measure {
            if let hit = terrain.pick(x, y), let p = Coordinate.valid(hit.0, hit.1) { addRulerPoint(p) }
            return true
        }
        if mode == .point { hide(); return true }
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
        else if ruler.count == 1 { detail = "Tap the map to measure to (press and hold works too)." }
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
        recorder.start(); showRecording(); Toast.show(terrain, "Recording started", long: false)
    }
    private func showRecording() { returnToRecording = false; open(.record); dropped = nil; rebuildPins(); fillRecording() }
    private var recordViews: [UILabel]?, recordPaused: Bool?
    private func fillRecording() {
        if recorder.state == .IDLE { hide(); return }
        let paused = recorder.state == .PAUSED
        let headline = "\(paused ? "Paused" : "Recording") · \(FieldGeo.duration(recorder.elapsed()))"
        let gps = recorder.accuracy.map { "GPS ±\(Int($0.rounded())) m" } ?? "Finding GPS…"
        let values = [FieldGeo.distance(recorder.distance), FieldGeo.height(recorder.ascent), paused ? "—" : FieldGeo.speed(recorder.speed), recorder.altitude.map(FieldGeo.height) ?? "—"]
        if let views = recordViews, recordPaused == paused, !content.arrangedSubviews.isEmpty {
            views[0].text = headline; views[1].text = gps; for i in 0..<4 { views[i + 2].text = values[i] }
            return
        }
        clear(); recordPaused = paused
        let colour = paused ? NativeUi.muted : NativeUi.orange
        let dot = UIView(); dot.backgroundColor = colour; dot.layer.cornerRadius = 4.5
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true; dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
        let head = UILabel(); head.text = headline; head.font = NativeUi.buttonFont(13.5); head.textColor = colour
        head.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let acc = muted(gps, 11.5); acc.numberOfLines = 1; acc.setContentHuggingPriority(.required, for: .horizontal)
        let top = NativeUi.row(spacing: 7); top.addArrangedSubview(dot); top.addArrangedSubview(head); top.addArrangedSubview(acc)
        content.addArrangedSubview(top)
        let row = NativeUi.row(); row.distribution = .fillEqually; row.alignment = .top
        var valueViews: [UILabel] = []
        for (label, value) in zip(["Distance", "Ascent", "Speed", "Elevation"], values) { let (v, l) = stat(label, value); row.addArrangedSubview(v); valueViews.append(l) }
        content.addArrangedSubview(padded(row, top: 8, bottom: 10))
        recordViews = [head, acc] + valueViews
        content.addArrangedSubview(buttons([
            button(paused ? "Resume" : "Pause") { [weak self] in guard let self = self else { return }; if paused { self.recorder.resume() } else { self.recorder.pause() } },
            button("Waypoint") { [weak self] in
                guard let self = self else { return }
                guard let at = self.recorder.fixes.last else { Toast.show(self.terrain, "Waiting for a GPS fix.", long: false); return }
                self.returnToRecording = true; self.editWaypoint(nil, at.point, at.altitude)
            },
            button("Stop & save", primary: true) { [weak self] in self?.stopRecording() }]))
    }
    private func stopRecording() {
        let field = LimitedField(80)
        field.text = recorder.defaultName(); field.font = NativeUi.font(15); field.textColor = NativeUi.ink
        field.backgroundColor = NativeUi.surface; field.layer.cornerRadius = 10
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true; field.clearButtonMode = .whileEditing; field.returnKeyType = .done
        field.onReturn = { [weak field] in field?.resignFirstResponder() }
        let summary = "\(FieldGeo.distance(recorder.distance)) · \(FieldGeo.duration(recorder.elapsed())) · \(FieldGeo.height(recorder.ascent)) up"
        Popups.dialog("Save recording", message: summary, view: field, buttons: [
            Popups.Button("Discard") { [weak self] in
                Popups.confirm("Discard this recording? It cannot be recovered.", "Discard", danger: true) { _ = self?.recorder.stop(); self?.hide() }
            },
            Popups.Button("Keep recording"),
            Popups.Button("Save", .primary) { [weak self] in
                guard let self = self else { return }
                let typed = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = typed.isEmpty ? self.recorder.defaultName() : typed
                let points = self.recorder.stop().map { $0.point }
                self.hide()
                if points.count < 2 { Toast.show(self.terrain, "Too short to save: no distance recorded.") }
                else { self.planner.controller.importTrack(name, DocTracks.simplify(points)); Toast.show(self.terrain, "Saved to your routes", long: false) }
            }])
    }
    private func recordingChanged() {
        redrawButtons()
        if recorder.state != .IDLE {
            if tick == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    if self.mode == .record { self.fillRecording() }
                    self.updateRecordLabel()
                }
                RunLoop.main.add(t, forMode: .common); tick = t
            }
        } else { tick?.invalidate(); tick = nil }
        if mode == .record { fillRecording() }
        let now = CACurrentMediaTime()
        if now - recordingLineAt >= 2 || recorder.state == .IDLE { recordingLineAt = now; overlays(); rebuildPins() }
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
    /// The kea menu's Create new list: Route, Track, Waypoint, Offline map, Import GPX, then
    /// Measure under a divider. Each row closes the list and the menu, then acts.
    func showCreate() {
        let list = NativeUi.column(spacing: 0)
        var handle: Popups.Handle?
        func row(_ name: String, _ detail: String, _ description: String? = nil, _ draw: @escaping (CGContext, CGRect) -> Void, _ action: @escaping () -> Void) {
            let r = TapRow { [weak self] in handle?.dismiss(); self?.planner.dismissDrawer(); action() }
            r.isAccessibilityElement = true; r.accessibilityLabel = description ?? name; r.accessibilityTraits = .button
            let line = NativeUi.row(spacing: 14); line.isUserInteractionEnabled = false; line.alignment = .center
            let icon = DrawnView(draw)
            icon.widthAnchor.constraint(equalToConstant: 26).isActive = true; icon.heightAnchor.constraint(equalToConstant: 26).isActive = true
            let words = NativeUi.column(spacing: 1)
            words.addArrangedSubview(NativeUi.text(name, 15, bold: true))
            words.addArrangedSubview(NativeUi.text(detail, 12.5, color: NativeUi.detail))
            line.addArrangedSubview(icon); line.addArrangedSubview(words)
            r.pin(line, top: 9, leading: 2, bottom: 9, trailing: 2)
            list.addArrangedSubview(r)
        }
        let idle = recorder.state == .IDLE
        row("Route", "Draw it on the map", nil, { c, b in FieldUi.drawCreate(c, b, 0) }) { [weak self] in self?.planner.newRoute() }
        row("Track", idle ? "Record with GPS" : "Recording · \(FieldGeo.duration(recorder.elapsed()))", idle ? "Record a GPS track" : "Show recording",
            { [weak self] c, b in self?.drawRecordIcon(c, b) }) { [weak self] in self?.recordTapped() }
        row("Waypoint", "Here, or the map's centre", "Add a waypoint here", { c, b in
            let w = b.height * 0.74; FieldUi.drawWaypoint(c, CGRect(x: b.midX - w / 2, y: b.minY, width: w, height: b.height), 0, pin: true) }) { [weak self] in self?.waypointHere() }
        row("Offline map", "Paint, region or Te Araroa", "Create a new offline map", { c, b in FieldUi.drawCreate(c, b, 1) }) { [weak self] in self?.planner.onOffline() }
        row("Import GPX", "Routes and waypoints from a file", nil, { c, b in FieldUi.drawCreate(c, b, 2) }) { [weak self] in self?.planner.importGpx() }
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let ruleWrap = UIView(); ruleWrap.pin(rule, top: 4, leading: 0, bottom: 4, trailing: 0); list.addArrangedSubview(ruleWrap)
        row("Measure distance", "Lines with true and magnetic bearings", "Measure distance and bearing", { c, b in FieldUi.drawRuler(c, b, true) }) { [weak self] in self?.startMeasure(nil) }
        handle = Popups.dialog("Create new", view: list, buttons: [Popups.Button("Cancel")])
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
    /// A new waypoint at the current GPS position, else at the centre of the visible map.
    private func waypointHere() {
        if let p = here() { editWaypoint(nil, p, nil); return }
        let s = terrain.pixelScaleValue, w = Double(terrain.bounds.width) * s, h = Double(terrain.bounds.height) * s
        let visible = max(h / 3, h - Double(terrain.bottomInset))
        if let hit = terrain.pick(w / 2, visible / 2), let p = Coordinate.valid(hit.0, hit.1) { editWaypoint(nil, p, nil) }
    }

    // ---- Lines and pins on the map ----
    private func overlays() {
        var paths: [([Coordinate], Int32, Int32)] = []
        if recorder.state != .IDLE && recorder.fixes.count >= 2 { paths.append((DocTracks.simplify(recorder.fixes.map { $0.point }), FieldUi.RECORD_LINE, -1)) }
        if ruler.count >= 2 { paths.append((ruler, FieldUi.RULER_LINE, -1)) }
        planner.overlayPaths(paths)
    }
    private func dotView(_ fill: UIColor, _ ring: UIColor, _ size: CGFloat = 14) -> UIView {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        v.backgroundColor = fill; v.layer.cornerRadius = size / 2; v.layer.borderWidth = 2; v.layer.borderColor = ring.cgColor
        v.isUserInteractionEnabled = false
        return v
    }
    private func rebuildPins() {
        var out: [Pin] = []
        if showWaypoints {
            for w in waypoints.all {
                let v = ActionButton(type: .custom); v.frame = CGRect(x: 0, y: 0, width: 28, height: 38)
                let art = DrawnView { c, b in FieldUi.drawWaypoint(c, b, w.kind, pin: true) }; art.frame = v.bounds; art.isUserInteractionEnabled = false
                v.addSubview(art)
                v.accessibilityLabel = "Waypoint \(w.title)"
                v.action = { [weak self] in self?.showWaypoint(w) }
                out.append(Pin(at: w.point, view: v, ax: 0.5, ay: 1))
            }
        }
        if recorder.state != .IDLE, let f = recorder.fixes.last { out.append(Pin(at: f.point, view: dotView(NativeUi.argb(FieldUi.RECORD_LINE), .white), ax: 0.5, ay: 0.5)) }
        for (i, p) in ruler.enumerated() {
            let fill: UIColor = i == 0 ? NativeUi.rgb(46, 125, 70) : i == ruler.count - 1 ? NativeUi.rgb(216, 52, 43) : .white
            out.append(Pin(at: p, view: dotView(fill, fill == .white ? NativeUi.argb(FieldUi.RULER_LINE) : .white), ax: 0.5, ay: 0.5))
        }
        if ruler.count >= 2 {
            for i in 1..<ruler.count {
                let a = ruler[i - 1], b = ruler[i]
                guard let mid = Coordinate.valid((a.longitude + b.longitude) / 2, (a.latitude + b.latitude) / 2) else { continue }
                let label = PaddedLabel(); label.insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
                label.text = "\(FieldGeo.distance(FieldGeo.meters(a, b))) · \(FieldGeo.degrees(FieldGeo.bearing(a, b)))"
                label.font = NativeUi.buttonFont(11); label.textColor = NativeUi.ink; label.backgroundColor = NativeUi.glass
                label.layer.cornerRadius = 10; label.clipsToBounds = true; label.isAccessibilityElement = false; label.isUserInteractionEnabled = false
                label.sizeToFit()
                out.append(Pin(at: mid, view: label, ax: 0.5, ay: 0.5))
            }
        }
        if let p = dropped {
            let t = DrawnView { c, b in FieldUi.drawTarget(c, b) }; t.frame = CGRect(x: 0, y: 0, width: 34, height: 34); t.isUserInteractionEnabled = false; t.isAccessibilityElement = false
            out.append(Pin(at: p, view: t, ax: 0.5, ay: 0.5))
        }
        pinLayer.subviews.forEach { $0.removeFromSuperview() }
        for p in out { p.view.isHidden = true; pinLayer.addSubview(p.view) }
        pins = out
        terrain.pins(out.map { $0.at })
    }
    private func place(_ points: [Coordinate], _ positions: [Float]) {
        let list = pins
        if list.count != points.count { return }
        let scale = CGFloat(terrain.pixelScaleValue)
        for (i, p) in list.enumerated() {
            let visible = i * 3 + 2 < positions.count && positions[i * 3 + 2] > 0
            p.view.isHidden = !visible
            if !visible { continue }
            let size = p.view.bounds.size
            p.view.frame.origin = CGPoint(x: CGFloat(positions[i * 3]) / scale - size.width * p.ax, y: CGFloat(positions[i * 3 + 1]) / scale - size.height * p.ay)
        }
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

/// The field bar: reports its height as it changes (Android's layout listener).
final class BarView: UIView {
    var onHeight: () -> Void = {}
    private var lastHeight: CGFloat = -1
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height != lastHeight { lastHeight = bounds.height; if !isHidden { onHeight() } }
    }
}
