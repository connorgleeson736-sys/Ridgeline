import UIKit
import ImageIO

/// Offline maps (OfflineUi.kt): one bottom bar with two tabs. "Paint": paint the detail
/// you want onto the 2D or 3D map (press and hold, then drag; two fingers move it).
/// "Region": a page-shaped frame for regions and PDFs. Saved regions are listed in the
/// routes drawer.
final class OfflineUi: NSObject {
    private unowned let root: UIView
    private unowned let mapHost: UIView
    private unowned let terrain: TerrainView
    private var loader: TileLoader { terrain.loader }
    /// The opened and saved routes, for painting along a route.
    var routes: RouteController?
    private var downloading = false
    private var progressText = ""
    private let prefs = UserDefaults(suiteName: "offline-paint") ?? .standard
    private var regionName = ""
    /// A saved region open for editing on the Paint tab: Save changes downloads the new area as
    /// that region (what is already on the phone is reused) and then replaces it.
    private struct Editing {
        let id: String; let name: String; let base: MapSettings.Base; let overlays: Bool; let draft: [Int: Int]
        /// The maps it saves, as it was saved until changed.
        var maps: [MapSettings.Base] = []
        /// A rectangular region: it opens on the Region tab with its own bounds, detail
        /// and labels (the Region tab's own choices come back when the edit ends).
        var rect: GeoBounds? = nil; var zoomBefore = 0; var labelsBefore = true
    }
    private var editing: Editing?
    // The Paint tab's Maps row: what a painted area saves (PaintMaps). Until the user picks, it
    // follows the map on show; picking NZ Topo alone switches the map to it, and closing the page
    // brings back the map there was.
    private var paintChoice: [MapSettings.Base]?
    /// The map before the Paint tab switched it, and what it switched it to.
    private var paintSwitch: (from: MapSettings.Base, to: MapSettings.Base)?
    private func paintMaps() -> [MapSettings.Base] {
        if let e = editing { return e.maps }
        return paintChoice ?? PaintMaps.following(loader.settings.base, prefs.object(forKey: "paintTopo") as? Bool ?? true)
    }
    /// The base map a painted download is saved as (an old satellite region stays one).
    private func paintBase(_ maps: [MapSettings.Base]) -> MapSettings.Base {
        if !maps.contains(.LINZ) { return .TOPO }
        if let b = editing?.base, b != .TOPO { return b }
        return .LINZ
    }
    /// Names, tracks and huts are saved with the photos, unless the region being edited has none.
    private var paintLabels: Bool { editing.map { $0.base == .TOPO || $0.overlays } ?? true }
    private func setMap(_ base: MapSettings.Base) { loader.mapSettings.change { var s = $0; s.base = base; return s } }
    private func showPaintMap(_ base: MapSettings.Base) {
        let now = loader.settings.base
        if now == base { return }
        let from = paintSwitch.flatMap { $0.to == now ? $0.from : nil } ?? now
        paintSwitch = (from, base)
        setMap(base)
    }
    private func pickPaintMaps(_ maps: [MapSettings.Base]) {
        let before = paintMaps()
        if editing != nil { editing?.maps = maps } else {
            paintChoice = maps
            if maps.contains(.LINZ) { prefs.set(maps.contains(.TOPO), forKey: "paintTopo") }
        }
        showPaintMap(PaintMaps.show(loader.settings.base, before, maps))
        refreshPaintMaps()
    }
    private weak var paintMapsValue: UILabel?
    private weak var paintMapsRow: UIView?
    private var paintMapsShown: [MapSettings.Base]?
    /// Keeps the Maps row and the size with the maps chosen (the map can also be changed in Layers).
    private func refreshPaintMaps() {
        // A new painting saves the map it is painted on: one put on in Layers joins those picked.
        if editing == nil, draftId == nil, let c = paintChoice { paintChoice = PaintMaps.with(c, loader.settings.base) }
        let maps = paintMaps(), name = PaintMaps.name(maps)
        if paintMapsValue?.text != name { paintMapsValue?.text = name; paintMapsRow?.accessibilityValue = name }
        if maps != paintMapsShown { paintMapsShown = maps; if !area.isEmpty() { scheduleEstimate() } }
    }
    /// The Paint tab is done with: its choice is forgotten and the map is as it was before it.
    private func paintMapBack() {
        let s = paintSwitch
        paintSwitch = nil; paintChoice = nil
        if let s = s, loader.settings.base == s.to { setMap(s.from) }
    }
    /// What is painted and the maps it saves, to tell whether an opened painting was changed.
    private func paintState() -> String { area.encode() + "|" + PaintMaps.encode(paintMaps()) }
    private var topoTab = false

    init(_ root: UIView, _ mapHost: UIView, _ terrain: TerrainView) {
        self.root = root; self.mapHost = mapHost; self.terrain = terrain
        super.init()
        // What is painted lives only while the Paint page is open: leaving it in any way drops it,
        // so it never comes back unasked (an older version's saved draft is dropped too).
        prefs.removeObject(forKey: "cells")
        protectLines()
        brush = (prefs.object(forKey: "brush") as? Int ?? 2).coerceIn(0, 3)
        zoomChoice = (prefs.object(forKey: "regionZoom") as? Int ?? 2).coerceIn(0, 4)
        regionOverlays = prefs.object(forKey: "regionOverlays") as? Bool ?? true
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }
    /// The open bar's scrolling content and the constraints the keyboard changes. Typing in a
    /// box, the bar rises as far as its content needs (at most to just under the status bar,
    /// with no stretched gaps) and keeps its foot at the screen's foot, so its paper
    /// runs on behind the keyboard (no gap at the keyboard's rounded corners); the content above
    /// the keyboard scrolls the box into view. Nothing else moves.
    private var barBottom: NSLayoutConstraint?
    private weak var barScroll: UIScrollView?
    private var barScrollFoot: NSLayoutConstraint?
    private var barFull: NSLayoutConstraint?
    private var barLimits: [NSLayoutConstraint] = []
    private var barTyping: CGFloat = 0
    @objc private func keyboardChanged(_ note: Notification) {
        guard bar != nil, let foot = barScrollFoot, let full = barFull, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, root.window != nil else { return }
        let overlap = max(0, root.bounds.maxY - root.convert(end, from: nil).minY)
        if abs(overlap - barTyping) < 0.5 { return }
        let wasTyping = barTyping > 0; barTyping = overlap
        foot.constant = -12 - max(0, overlap - root.safeAreaInsets.bottom)
        // The size and Download wait below while a name is typed (the keyboard cut them in half).
        let typing = overlap > 0 && barScroll?.firstResponderView() != nil
        for f in footers { f.button.superview?.superview?.isHidden = typing }
        if overlap > 0 && !wasTyping {
            barLimits = barLimits.filter { $0.isActive }
            NSLayoutConstraint.deactivate(barLimits); full.isActive = true
        } else if overlap == 0 {
            full.isActive = false; NSLayoutConstraint.activate(barLimits)
        }
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: duration) { self.root.layoutIfNeeded() } completion: { [weak self] _ in
            guard overlap > 0, let scroll = self?.barScroll, let field = scroll.firstResponderView() else { return }
            scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -12), animated: true)
        }
    }

    // ---- Small controls, as Android's ----
    private func smallButton(_ title: String, primary: Bool = false, height: CGFloat = 36, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .system)
        b.setTitle(title, for: .normal); b.titleLabel?.font = NativeUi.buttonFont(12); b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.8
        b.setTitleColor(primary ? NativeUi.onInk : NativeUi.ink, for: .normal); b.setTitleColor(NativeUi.muted, for: .disabled)
        b.backgroundColor = primary ? NativeUi.ink : NativeUi.surface
        b.layer.cornerRadius = 7; b.layer.borderWidth = 1; b.layer.borderColor = NativeUi.line.cgColor
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        b.action = action
        return b
    }
    private func field(_ placeholder: String, _ text: String, height: CGFloat = 44) -> UITextField {
        let f = UITextField(); f.text = text; f.font = NativeUi.font(14); f.textColor = NativeUi.ink
        f.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: NativeUi.hint])
        f.borderStyle = .none; f.returnKeyType = .done; f.delegate = self; f.autocorrectionType = .no
        let underline = UIView(); underline.backgroundColor = NativeUi.line
        f.pin(underline, leading: 0, bottom: 2, trailing: 0, height: 1)
        f.heightAnchor.constraint(equalToConstant: height).isActive = true
        return f
    }
    private func pair(_ a: UIView, _ b: UIView, spacing: CGFloat = 8) -> UIStackView {
        let r = NativeUi.row(spacing: spacing); r.distribution = .fillEqually; r.alignment = .center
        r.addArrangedSubview(a); r.addArrangedSubview(b)
        return r
    }
    private func toast(_ text: String, long: Bool = true) { Toast.show(terrain, text, long: long) }
    private var presenter: UIViewController? {
        var top = root.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
    private func confirm(_ message: String, _ action: String, destructive: Bool = false, _ run: @escaping () -> Void) {
        Popups.confirm(message, action, danger: destructive, run)
    }
    /// Android's list dialog: one of [items], the app's own popup.
    private func choose(_ title: String, _ items: [String], selected: Int = -1, notes: [String]? = nil, _ picked: @escaping (Int) -> Void) {
        Popups.choose(title, items, selected: selected, notes: notes, picked)
    }
    /// Several choices: [done] with what is ticked when Done is pressed.
    private func checklist(_ title: String, _ items: [String], _ notes: [String], _ ticked: [Bool], _ done: @escaping ([Bool]) -> Void) {
        Popups.tick(title, items, notes: notes, ticked: ticked, done)
    }
    private func km(_ v: Double) -> String { String(format: v < 10 ? "%.1f" : "%.0f", v) }
    /// Width and height of [b] in kilometres (at its middle latitude).
    private func extentKm(_ b: GeoBounds) -> (Double, Double) {
        let lat = (b.south + b.north) / 2 * .pi / 180
        return ((b.east - b.west) * 111.32 * cos(lat), (b.north - b.south) * 110.57)
    }

    // ---- The bar ----
    private var bar: UIView?
    /// A saved region's detail key, on the map above its bar.
    private var mapKey: UIView?
    private var tick: Timer?
    private var paintPane: UIStackView?
    private var topoPane: UIStackView?
    /// Closes the offline bar (Android's back).
    func back() -> Bool { if bar == nil { return false }; if bar === regionBar { closeRegion() } else { closeBar(); discardDraft() }; return true }
    /// The Paint and Region page's bar (nil when another page shows).
    private weak var regionBar: UIView?
    /// Closing the Paint and Region page: with a painting not yet downloaded or saved, asks first.
    private func closeRegion() {
        // Nothing painted, or a draft or saved painting left as it was opened: closes without asking.
        if area.isEmpty() || (unchanged != nil && paintState() == unchanged) { closeBar(); discardDraft(); return }
        if let e = editing {
            _ = Popups.dialog("Discard your changes?", message: "Your changes to \(e.name) have not been saved.", buttons: [
                Popups.Button("Keep editing"), Popups.Button("Discard", .danger) { [weak self] in self?.closeBar(); self?.discardDraft() }])
        } else {
            _ = Popups.dialog("Discard this map?", message: "Your painted area hasn't been downloaded or saved as a draft.", buttons: [
                Popups.Button("Keep editing"),
                Popups.Button("Save draft") { [weak self] in self?.saveDraft(self?.nameField?.text ?? ""); self?.closeBar() },
                Popups.Button("Discard", .danger) { [weak self] in self?.closeBar(); self?.discardDraft() }])
        }
    }
    /// How to open the page shown now again, as it is (set by each page).
    private var reopen: (() -> Void)?
    /// A page put away for a track, waypoint or route tapped over it (its token).
    private var parked: Int?
    private var parkCount = 0
    private var reopening = false
    /// A track, waypoint or route opening over an offline page: the page goes away keeping
    /// what was painted (and a region being edited), and the call returned brings it back as
    /// it was (that bar's Back). Nil when no offline page is open. Any other offline page
    /// opening first drops what was kept, as closing the page does.
    func detour() -> (() -> Void)? {
        if bar == nil { return nil }
        guard let again = reopen else { _ = back(); return nil }
        // The map is glided back to where it was on the page, as a route or track opening glides.
        let view = terrain.pose
        closeBar(endEdit: false)
        parkCount += 1; let token = parkCount; parked = token
        return { [weak self] in
            guard let self = self, self.parked == token else { return }
            self.reopening = true; again(); self.reopening = false; self.parked = nil
            DispatchQueue.main.async { [weak self] in self?.terrain.glide(to: view) }
        }
    }
    /// What a page put away kept, dropped (its bar went another way).
    func dropParked() {
        guard parked != nil, bar == nil else { return }
        parked = nil; endEditing(); paintMapBack(); discardDraft(); regionName = ""; nameField = nil
    }
    /// Closing the offline page drops what was painted and not downloaded: it does not come
    /// back the next time the page opens.
    private func discardDraft() {
        draftWork?.cancel(); draftWork = nil
        if !area.isEmpty() { area.replace([:]) }
        forgetLines(); draftId = nil; unchanged = nil
        prefs.removeObject(forKey: "cells")
    }

    // ---- Drafts: a painting saved to finish later (Save draft on the Paint tab) ----
    private struct Draft: Codable {
        let id: String; var name: String; let cells: String; let saved: Int64
        /// The maps it is to save (nil: a draft from before the choice).
        var maps: String?
    }
    private let draftPrefs = UserDefaults(suiteName: "offline-drafts") ?? .standard
    /// The draft the Paint tab is showing (saved again in its place), or nil.
    private var draftId: String?
    /// The painting as a draft or saved region was opened (or last saved as a draft): closing
    /// with it unchanged does not ask to discard. Nil for a new painting.
    private var unchanged: String?
    private func drafts() -> [Draft] {
        guard let data = draftPrefs.data(forKey: "list"), let list = try? JSONDecoder().decode([Draft].self, from: data) else { return [] }
        return list.sorted { $0.saved > $1.saved }
    }
    private func storeDrafts(_ list: [Draft]) { if let data = try? JSONEncoder().encode(list) { draftPrefs.set(data, forKey: "list") } }
    /// Keeps what is painted (and its name) as a draft, in the menu under Drafts.
    private func saveDraft(_ name: String) {
        if area.isEmpty() { toast("Paint the area you want first.", long: false); return }
        let all = drafts(), id = draftId ?? UUID().uuidString
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = DateFormatter(); f.dateFormat = "d MMM"
        let title = !trimmed.isEmpty ? trimmed : all.first { $0.id == id }?.name ?? "Draft " + f.string(from: Date())
        storeDrafts([Draft(id: id, name: title, cells: area.encode(), saved: Int64(Date().timeIntervalSince1970 * 1000), maps: PaintMaps.encode(paintMaps()))] + all.filter { $0.id != id })
        paintChoice = paintMaps(); draftId = id; regionName = trimmed; unchanged = paintState()
        toast("Draft saved: \(title)", long: false)
        refreshRegions()
    }
    /// A draft back on the Paint tab, as it was saved, the map glided over it.
    private func openDraft(_ d: Draft) {
        guard let cells = PaintedArea.decode(d.cells) else { toast("This draft cannot be opened.", long: false); return }
        endEditing(); closeBar()
        // The painting in place before the page opens (as editing a saved region does), so the
        // map shows it and no "hold to paint" hint covers it.
        area.replace(cells); forgetLines(); topoTab = false; regionName = d.name
        paintChoice = PaintMaps.decode(d.maps); draftId = d.id; startRegion()
        showBrush(); areaChanged(true); unchanged = paintState()
        if let b = PaintedArea.boundsOf(cells) { terrain.focus([Coordinate(b.west, b.south), Coordinate(b.east, b.north)], maximumZoom: 17, animate: true, glide: true) }
    }
    private func dropDraft(_ id: String) { storeDrafts(drafts().filter { $0.id != id }); if draftId == id { draftId = nil }; refreshRegions() }
    /// A draft in the menu: its painted shape, name and when it was saved; tap to paint on, ⋯ for the rest.
    private func draftCard(_ d: Draft, _ close: @escaping () -> Void) -> UIView {
        let row = TapRow { [weak self] in close(); self?.openDraft(d) }
        row.isAccessibilityElement = true; row.accessibilityTraits = .button; row.accessibilityLabel = "\(d.name), draft"
        let line = NativeUi.row(spacing: 10)
        let image = UIImageView(); image.contentMode = .scaleAspectFill; image.clipsToBounds = true; image.layer.cornerRadius = 8
        image.backgroundColor = NativeUi.chip; image.layer.borderWidth = 1; image.layer.borderColor = NativeUi.line.cgColor
        image.widthAnchor.constraint(equalToConstant: 50).isActive = true; image.heightAnchor.constraint(equalToConstant: 42).isActive = true
        // As a saved region's: the map with the painted cells on top.
        if let cells = PaintedArea.decode(d.cells), let b = PaintedArea.boundsOf(cells) {
            let base = PaintMaps.decode(d.maps)?.first ?? loader.settings.base
            mapThumbnail("draft:\(d.id):\(d.saved)", b, base, loader.printMaxZoom(base), cells) { image.image = $0 }
        }
        line.addArrangedSubview(image)
        let details = NativeUi.column()
        let name = NativeUi.text(d.name, 13.5, bold: true); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
        details.addArrangedSubview(name)
        details.addArrangedSubview(NativeUi.text("Draft · saved \(NativeUi.ago(d.saved))", 11.5, color: NativeUi.detail))
        details.setContentHuggingPriority(.defaultLow, for: .horizontal); details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(details)
        let more = ActionButton(type: .custom); more.setTitle("⋯", for: .normal)
        more.titleLabel?.font = NativeUi.font(19); more.setTitleColor(NativeUi.muted, for: .normal); more.accessibilityLabel = "More for \(d.name)"
        more.widthAnchor.constraint(equalToConstant: 36).isActive = true; more.heightAnchor.constraint(equalToConstant: 36).isActive = true
        more.action = { [weak self, weak more] in
            guard let anchor = more else { return }
            Popups.menu(anchor, [
                Popups.Item("Rename") { [weak self] in
                    Popups.input("Rename draft", d.name, max: 60) { [weak self] n in
                        guard let self = self else { return }
                        self.storeDrafts(self.drafts().map { var x = $0; if x.id == d.id { x.name = n }; return x }); self.refreshRegions()
                    }
                },
                Popups.Item("Delete", danger: true) { [weak self] in self?.confirm("Delete the draft \(d.name)?", "Delete", destructive: true) { self?.dropDraft(d.id) } }])
        }
        line.addArrangedSubview(more)
        row.pin(line, top: 9, leading: 0, bottom: 9, trailing: 0)
        let view = NativeUi.column(); view.addArrangedSubview(row)
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.addArrangedSubview(rule)
        return view
    }
    /// An offline bar opening (other bottom bars close).
    var onOpened: () -> Void = {}
    /// Height of the map the offline bar covers (points): the map and its controls keep above it.
    var onCover: (CGFloat) -> Void = { _ in }
    var onInset: (CGFloat) -> Void = { _ in }
    var isOpen: Bool { bar != nil }
    private func closeBar(endEdit: Bool = true) {
        if !reopening { dropParked() }
        reopen = nil
        if endEdit { endEditing(); paintMapBack(); discardDraft() }
        // A closed page forgets its name: the next download starts without one.
        if endEdit { regionName = ""; nameField = nil }
        stopPainting(); removeFrame(); hintView?.removeFromSuperview(); hintView = nil; mapKey?.removeFromSuperview(); mapKey = nil
        if bar != nil { onInset(0) }
        // Closed, the bar slides down off the screen (a page opening in its place removes it at once).
        // The map follows it down, as the other bars', rather than jumping back at once.
        if let v = bar {
            leaving = v; v.isUserInteractionEnabled = false
            let start = v.bounds.height - (v.layer.presentation() ?? v.layer).affineTransform().ty
            closeFollower.follow(v, for: SheetMotion.closeTime) { [weak self, weak v] ty in
                guard let self = self, let v = v, self.leaving === v, self.bar == nil else { return }
                self.onCover(max(0, min(start, v.bounds.height - ty)))
            }
            SheetMotion.animate(SheetMotion.closeTime, {
                v.transform = CGAffineTransform(translationX: 0, y: v.bounds.height + 12)
            }) { [weak self] _ in
                if self?.leaving === v { self?.leaving = nil; if self?.bar == nil { self?.onCover(0) } }
                v.removeFromSuperview()
            }
        }
        bar = nil; footers.removeAll()
        // A constraint does not keep its views: one of a bar that has gone, switched on as the
        // keyboard next came up (a search in the menu), closed the app.
        barBottom = nil; barScroll = nil; barScrollFoot = nil; barFull = nil; barLimits = []; barTyping = 0
        tintSource = nil; tintTimer?.invalidate(); tintTimer = nil
        tick?.invalidate(); tick = nil
        restoreStyle(); loader.coverageOverride = false
        if taBarOpen { taBarOpen = false; onHighlight(nil); terrain.coverage(nil, nil) }
        root.endEditing(true)
        showStatusChip()
    }
    private func restoreStyle() {
        loader.mapSettings.flat(false)
    }
    private func removeFrame() { frame?.removeFromSuperview(); frame = nil; frameCover = nil }
    /// The bar's height the Region frame was last fitted above (nil until it is placed).
    private var frameCover: CGFloat?
    /// The ground under the frame's centre and the frame's width, before the bar moves.
    private func frameHold() -> (CameraMath.Anchor, CGFloat)? {
        guard let f = frame, frameCover != nil, !f.isDragging else { return nil }
        let c = f.corners(), s = terrain.pixelScaleValue, (w, h) = terrain.pixelDimensions
        guard c[2] > c[0], let a = CameraMath.anchor(terrain.pose, w, h, s, Double(c[0] + c[2]) * 0.5 * s, Double(c[1] + c[3]) * 0.5 * s, 0) else { return nil }
        return (a, c[2] - c[0])
    }
    /// The bar moved: the frame fills the map above it again and the map zooms with it, so
    /// the frame's corners stay on the same places on the ground (a lowered bar, a bigger frame).
    private func frameFollow(_ held: (CameraMath.Anchor, CGFloat)?, _ shown: CGFloat) {
        guard let held = held, let f = frame, let last = frameCover, abs(last - shown) >= 0.5 else { return }
        let anchor = held.0, before = held.1
        frameCover = shown
        f.bottomInset = shown; f.refit()
        // While the map glides (back from Te Araroa) the frame only refits: moving the map here
        // stopped the glide, leaving the map where Te Araroa had put it.
        if terrain.gliding { refreshTopoInfo(); return }
        let c0 = f.corners(), pose = terrain.pose
        guard c0[2] > c0[0], before > 0 else { return }
        let zoom = (pose.zoom + log2(Double((c0[2] - c0[0]) / before))).coerceIn(4.0, terrain.gestures.maxZoom)
        // At the zoom limit the frame grows only as far as the map does.
        f.scale(CGFloat(pow(2, zoom - pose.zoom)) * before / (c0[2] - c0[0]))
        let c = f.corners(), s = terrain.pixelScaleValue, (w, h) = terrain.pixelDimensions
        let next = pose.copy(zoom: zoom)
        terrain.pose = CameraMath.anchored(next, anchor, w, h, s, Double(c[0] + c[2]) * 0.5 * s, Double(c[1] + c[3]) * 0.5 * s) ?? next
    }
    /// Opens the offline bar: Paint, Topo map, and Te Araroa (its own page; ← comes back here).
    func startRegion(fromTab: Int? = nil) {
        closeBar(endEdit: false)
        let content = NativeUi.column()
        let paint = makePaintPane(), topo = NativeUi.column()
        paintPane = paint; topoPane = topo
        // The download bar at the foot of each tab, under Download.
        content.addArrangedSubview(paint); content.addArrangedSubview(topo); showProgress()
        // The same tabs while a saved region is edited: it can be redone as a painting or a frame.
        let tabs: UIView? = segmented(["Paint", "Region", "Te Araroa"], { [weak self] in self?.topoTab == true ? 1 : 0 }, from: fromTab) { [weak self] i in
            guard let self = self else { return }
            switch i {
            case 0: if self.topoTab { self.select(false, glide: true) }
            case 1: if !self.topoTab { self.select(true, glide: true) }
            default:
                let from = self.topoTab ? 1 : 0, view = self.terrain.pose
                DispatchQueue.main.async { [weak self] in self?.openTeAraroa(nil, fromTab: from); self?.taReturnView = view }
            }
        }
        let title = editing.map { NativeUi.text("Editing \($0.name)") }
        let panel = bottomPanel(title, "Close offline maps", 0.5, { [weak self] in self?.closeRegion() }, content, under: tabs)
        bar = panel; regionBar = panel; reopen = { [weak self] in self?.startRegion() }
        loader.coverageOverride = true
        select(topoTab)
        tick = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self = self, self.bar === panel else { return }
            if self.topoTab { self.refreshTopoInfo() } else { self.refreshPaintMaps(); self.refreshOverlay(false) }
        }
        loader.storedCoverage { [weak self] c in self?.stored = c; self?.refreshOverlay(true) }
        // The saved regions tune the size estimate to what downloads really come to.
        loader.regions { [weak self] _ in if let self = self, !self.area.isEmpty() { self.scheduleEstimate() } }
    }
    private func select(_ topo: Bool, glide: Bool = false) {
        topoTab = topo
        paintPane?.isHidden = topo; topoPane?.isHidden = !topo
        if topo { stopPainting(); if let pane = topoPane { openTopo(pane) } }
        else { removeFrame(); restoreStyle(); topoPane?.arrangedSubviews.forEach { $0.removeFromSuperview() }; startPainting() }
        // Switching tabs: the bar glides to its new height and the page fades in.
        if glide, let shown = topo ? topoPane : paintPane {
            shown.alpha = 0
            SheetMotion.animate(SheetMotion.slideTime, { [weak self] in shown.alpha = 1; self?.root.layoutIfNeeded() })
        }
    }

    // ---- Te Araroa: its own bottom bar. The trail as legs between food stops
    // (TeAraroaOffline.legs), for the whole trail or an island; tap a leg to see it on the
    // map and choose it; the chosen legs download at the chosen detail. ----
    /// The trail's data (TrackSheet's, once loaded).
    var teAraroaData: () -> TeAraroa? = { nil }
    /// Highlights a stretch of trail on the map (nil: none).
    var onHighlight: ([Coordinate]?) -> Void = { _ in }
    /// Downloads parts one after another (TrackSheet.downloadTaParts).
    var teAraroaParts: ([TrackSheet.TaPart], MapSettings.Base, @escaping (Bool, String) -> Void) -> Bool = { _, _, _ in false }
    /// Unfinished saved regions (partial), for the warning in the sidebar.
    var onUnfinished: (Int) -> Void = { _ in }
    private var taOpenIslands: Set<String> = ["NI"], taOpenRegions: Set<String> = [], taFocus: TeAraroaOffline.Leg?
    private var taDetail = 2, taChosen: [String] = [], taBarOpen = false, taEstimate = 0
    private let taWorker = DispatchQueue(label: "RazorbackTeAraroaOffline", qos: .userInitiated)
    private var taBase: MapSettings.Base { let s = loader.settings; return s.base == .TOPO ? s.lastPhoto : s.base }
    /// Opens the Te Araroa page; with [sectionSlug], on the leg holding that section. [back]:
    /// the page it was opened from (its ← returns there).
    /// The map's view on Paint or Region before their Te Araroa tab moved it: going back
    /// to Paint or Region glides there again (a tap on Te Araroa by mistake costs nothing).
    private var taReturnView: CameraPose?
    /// Returning from Te Araroa with a view to glide back to: Region skips its own north-up ease.
    private var returning = false
    func openTeAraroa(_ sectionSlug: String?, backLabel: String = "Back", back: (() -> Void)? = nil, fromTab: Int? = nil) {
        if fromTab == nil { taReturnView = nil }
        guard let d = teAraroaData() else { toast("Te Araroa is still loading. Try again in a moment.", long: false); return }
        // From the Paint or Region tab, what was painted stays for when that tab comes back.
        closeBar(endEdit: fromTab == nil)
        if !loader.settings.teAraroa { loader.mapSettings.change { var s = $0; s.teAraroa = true; return s } }
        let legs = TeAraroaOffline.legs(d)
        if let slug = sectionSlug, let s = d.bySlug[slug], let l = legs.first(where: { min($0.end, s.to) - max($0.start, s.from) > 0.3 }) {
            taChosen = [l.key]; taOpenIslands.insert(l.island); taFocus = l
        }
        if !(1...3).contains(taDetail) { taDetail = 2 }
        let content = NativeUi.column()
        let list = NativeUi.column()
        let estimate = NativeUi.text("", 12.5); estimate.numberOfLines = 3
        onTap(estimate) { [weak self, weak estimate] in
            guard let self = self, let e = estimate else { return }
            self.infoCard(e, "Saved with these legs", ["\(self.photoName(self.taBase)) photos (your photo map)", "NZ Topo50, the whole band along the trail",
                "DOC tracks you can tap, with their profiles", "Labels, huts and hut pages", "Elevation for 3D and profiles", "The Trust’s current alerts"],
                note: "Te Araroa’s sections, food stops and your own routes are always in the app.")
        }
        let download = smallButton("Download", primary: true, height: 46) {}
        download.titleLabel?.font = NativeUi.font(14, bold: true)
        download.widthAnchor.constraint(equalToConstant: 124).isActive = true
        var panelRef: UIView?
        let isOpen: () -> Bool = { [weak self] in self?.bar != nil && self?.bar === panelRef }
        let chosen: () -> [TeAraroaOffline.Leg] = { [weak self] in let keys = self?.taChosen ?? []; return legs.filter { keys.contains($0.key) } }
        // The map: the chosen legs shaded in the detail colours (overview band and detail strip),
        // as Paint shades a painting; with none chosen, the island's trail highlighted.
        let showOnMap: ([TeAraroaOffline.Leg], Bool) -> Void = { [weak self] ls, move in
            guard let self = self else { return }
            let open = legs.filter { self.taOpenIslands.contains($0.island) }
            let line = (ls.isEmpty ? (open.isEmpty ? legs : open) : ls).flatMap { TeAraroaOffline.legLine(d, $0) }
            if line.count >= 2 { self.onHighlight(line); if move { self.terrain.focus(line, maximumZoom: 13, animate: true) } }
            let pick = chosen(), detail = self.taDetail
            if pick.isEmpty { self.tintCells(nil); return }
            self.taWorker.async { [weak self] in
                let cells = TeAraroaOffline.legCells(d, pick, detail)
                DispatchQueue.main.async { if isOpen() { self?.tintCells(cells, isOpen) } }
            }
        }
        let refreshEstimate: () -> Void = { [weak self] in
            guard let self = self else { return }
            let pick = chosen(), detail = self.taDetail
            self.taEstimate += 1; let generation = self.taEstimate
            let ok = !pick.isEmpty || self.downloading; download.isEnabled = ok; download.alpha = ok ? 1 : 0.45
            if pick.isEmpty { estimate.textColor = NativeUi.muted; self.plain(estimate, "Tick legs or regions below."); return }
            estimate.textColor = NativeUi.ink
            let km = pick.reduce(0) { $0 + $1.length }
            let lo = Int(pick.reduce(0) { $0 + $1.days.0 }.rounded()), hi = Int(pick.reduce(0) { $0 + $1.days.1 }.rounded())
            let sub = "\(pick.count) leg\(pick.count == 1 ? "" : "s") · \(Int(km)) km · \(hi > lo ? "\(lo)–\(hi)" : "\(hi)") days · \(PaintedArea.NAMES[detail])"
            self.twoLines(estimate, "Working out the size…", sub)
            let loader = self.loader, base = self.taBase
            self.taWorker.async { [weak self] in
                let parts = TeAraroaOffline.legParts(d, pick, detail, TileLoader.MAX_PAINTED_TILES)
                var mib = 0.0
                for part in parts { mib += loader.estimate(PaintedArea.tilesOf(TeAraroaOffline.legCells(d, part, detail)), base, true).mib }
                DispatchQueue.main.async {
                    guard let self = self, generation == self.taEstimate, isOpen() else { return }
                    self.twoLines(estimate, String(format: "About %@ MB", TileLoader.grouped(Int(mib.rounded()))), sub + (parts.count > 1 ? " · \(parts.count) parts" : ""))
                }
            }
        }
        // Which legs are saved, and at what detail: from the saved regions' names ("Te Araroa ·
        // A → B", a part's own ends) and their painted cells (the strip's detail is their highest).
        var saved: [String: Int] = [:]
        let legLabel: (TeAraroaOffline.Leg) -> String = { "\($0.from) to \($0.to)" }
        let regionOf: (TeAraroaOffline.Leg) -> String = { l in
            let mid = (l.start + l.end) / 2
            if let r = d.mains.first(where: { mid >= $0.from && mid <= $0.to })?.region, !r.isEmpty { return r }
            if let r = l.sections.first?.region, !r.isEmpty { return r }
            return l.island == "SI" ? "South Island" : "North Island"
        }
        let islands = [("NI", "North Island"), ("SI", "South Island")]
        // Each island's regions in trail order, each with its legs.
        let groups: [(String, [(String, [TeAraroaOffline.Leg])])] = islands.map { isl, _ in
            var order: [String] = [], by: [String: [TeAraroaOffline.Leg]] = [:]
            for l in legs where l.island == isl { let r = regionOf(l); if by[r] == nil { order.append(r) }; by[r, default: []].append(l) }
            return (isl, order.map { ($0, by[$0] ?? []) })
        }
        if let f = taFocus { taOpenRegions.insert("\(f.island):\(regionOf(f))"); taFocus = nil }
        let savedNote: (Int) -> NSAttributedString = { detail in
            let k = max(0, min(3, detail))
            let s = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: OfflineUi.color(PaintedArea.COLORS[k]), .font: NativeUi.font(11.5)])
            s.append(NSAttributedString(string: "Saved · \(PaintedArea.NAMES[k])", attributes: [.foregroundColor: NativeUi.muted, .font: NativeUi.font(11.5)]))
            return s
        }
        let muted: (String) -> NSMutableAttributedString = { NSMutableAttributedString(string: $0, attributes: [.foregroundColor: NativeUi.muted, .font: NativeUi.font(11.5)]) }
        let kmText: ([TeAraroaOffline.Leg]) -> String = { "\(TileLoader.grouped(Int($0.reduce(0) { $0 + $1.length }))) km" }
        // A tick box: filled with ✓ (all), – (some) or empty.
        let tick: (Int) -> UIView = { state in
            let box = UILabel(); box.text = state == 2 ? "✓" : state == 1 ? "–" : ""; box.font = NativeUi.font(14, bold: true); box.textColor = .white; box.textAlignment = .center
            box.backgroundColor = state > 0 ? NativeUi.orange : .clear; box.layer.cornerRadius = 5; box.clipsToBounds = true
            box.layer.borderWidth = state > 0 ? 0 : 2; box.layer.borderColor = NativeUi.hint.cgColor
            box.widthAnchor.constraint(equalToConstant: 20).isActive = true; box.heightAnchor.constraint(equalToConstant: 20).isActive = true
            return box
        }
        let rule: (CGFloat) -> UIView = { indent in
            let wrap = UIView(); let line = UIView(); line.backgroundColor = NativeUi.line
            wrap.pin(line, top: 0, leading: indent, bottom: 0, trailing: 0); line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            return wrap
        }
        // A row: a tick box (its own tap), a name over a muted line, and a chevron or a detail bar.
        let row: (CGFloat, Int, String, NSAttributedString, CGFloat, UIView?, @escaping () -> Void, @escaping () -> Void, String) -> UIView = { indent, state, title, sub, size, end, onTick, onRow, description in
            let r = TapRow(onRow)
            let boxTap = TapRow(onTick); boxTap.isAccessibilityElement = true; boxTap.accessibilityLabel = (state == 2 ? "Unchoose " : "Choose ") + title
            let box = tick(state); box.isUserInteractionEnabled = false
            boxTap.pin(box, width: 20, height: 20, centerX: true); box.centerYAnchor.constraint(equalTo: boxTap.centerYAnchor).isActive = true
            boxTap.widthAnchor.constraint(equalToConstant: 36).isActive = true; boxTap.heightAnchor.constraint(equalToConstant: 36).isActive = true
            let text = NativeUi.column(spacing: 1)
            let name = NativeUi.text(title, size, bold: true); name.numberOfLines = 2
            let line = UILabel(); line.attributedText = sub; line.numberOfLines = 2
            text.addArrangedSubview(name); text.addArrangedSubview(line)
            let stack = NativeUi.row(spacing: 4); stack.alignment = .center
            stack.addArrangedSubview(boxTap); stack.addArrangedSubview(text)
            if let e = end { stack.addArrangedSubview(e) }
            r.pin(stack, top: 6, leading: indent - 8, bottom: 6, trailing: 0)
            r.accessibilityLabel = description
            return r
        }
        let chevron: (Bool) -> UIView = { open in
            let l = NativeUi.text(open ? "⌄" : "›", 17, color: NativeUi.muted); l.textAlignment = .center
            l.widthAnchor.constraint(equalToConstant: 28).isActive = true
            return l
        }
        var fillList: () -> Void = {}
        fillList = { [weak self] in
            guard let self = self else { return }
            list.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (isl, regions) in groups {
                let all = regions.flatMap { $0.1 }; if all.isEmpty { continue }
                let open = self.taOpenIslands.contains(isl), islandName = isl == "SI" ? "South Island" : "North Island"
                let picked = all.filter { self.taChosen.contains($0.key) }.count
                let savedRegions = regions.filter { $0.1.allSatisfy { saved[$0.key] != nil } }.count
                var meta = "\(regions.count) regions · \(kmText(all))"
                if picked > 0 { meta += " · \(picked) chosen" }; if savedRegions > 0 { meta += " · \(savedRegions) saved" }
                // The island: a grey heading that opens and closes.
                let head = TapRow { [weak self] in
                    guard let self = self else { return }
                    if self.taOpenIslands.contains(isl) { self.taOpenIslands.remove(isl) } else { self.taOpenIslands.insert(isl) }
                    fillList(); showOnMap(chosen().isEmpty ? all : chosen(), true)
                }
                let words = NativeUi.column(spacing: 1)
                words.addArrangedSubview(NativeUi.text(islandName, 15, color: NativeUi.muted, bold: true))
                words.addArrangedSubview(NativeUi.text(meta, 12, color: NativeUi.muted))
                let hrow = NativeUi.row(spacing: 4); hrow.alignment = .bottom
                hrow.addArrangedSubview(words)
                let arrow = NativeUi.text(open ? "⌃" : "⌄", 17, color: NativeUi.muted); arrow.textAlignment = .center
                arrow.widthAnchor.constraint(equalToConstant: 28).isActive = true; hrow.addArrangedSubview(arrow)
                head.pin(hrow, top: 14, leading: 0, bottom: 8, trailing: 0)
                head.isAccessibilityElement = true; head.accessibilityLabel = "\(islandName), \(meta). \(open ? "Close" : "Open")"
                list.addArrangedSubview(head)
                if !open { continue }
                for (name, ls) in regions {
                    let n = ls.filter { self.taChosen.contains($0.key) }.count, state = n == 0 ? 0 : n == ls.count ? 2 : 1
                    let key = "\(isl):\(name)", rOpen = self.taOpenRegions.contains(key)
                    let details = ls.compactMap { saved[$0.key] }
                    let sub = muted("\(ls.count) leg\(ls.count == 1 ? "" : "s") · \(kmText(ls))")
                    if n > 0 { sub.append(muted(" · \(n) chosen")) } else if details.count == ls.count, let low = details.min() { sub.append(muted(" · ")); sub.append(savedNote(low)) }
                    let toggleAll = { [weak self] in
                        guard let self = self else { return }
                        if state == 2 { self.taChosen.removeAll { k in ls.contains { $0.key == k } } } else { for l in ls where !self.taChosen.contains(l.key) { self.taChosen.append(l.key) } }
                        fillList(); refreshEstimate(); showOnMap(ls, true)
                    }
                    let openRegion = { [weak self] in
                        guard let self = self else { return }
                        if self.taOpenRegions.contains(key) { self.taOpenRegions.remove(key) } else { self.taOpenRegions.insert(key) }
                        fillList(); showOnMap(ls, true)
                    }
                    list.addArrangedSubview(row(14, state, name, sub, 15, chevron(rOpen), toggleAll, openRegion, "\(name), \(ls.count) legs. \(rOpen ? "Close" : "Open")"))
                    list.addArrangedSubview(rule(14))
                    if !rOpen { continue }
                    for l in ls {
                        let on = self.taChosen.contains(l.key)
                        let days = l.days.1 - l.days.0 < 0.5 ? "\(Int(l.days.1.rounded())) days" : "\(Int(l.days.0.rounded()))–\(Int(l.days.1.rounded())) days"
                        let lsub = muted("\(Int(l.length)) km · \(days)")
                        if let k = saved[l.key] { lsub.append(muted(" · ")); lsub.append(savedNote(k)) }
                        // The chosen detail's colour beside a chosen leg (the map shades it the same).
                        let stripe = UIView(); stripe.backgroundColor = on ? OfflineUi.color(PaintedArea.COLORS[self.taDetail]) : .clear; stripe.layer.cornerRadius = 3
                        stripe.widthAnchor.constraint(equalToConstant: 6).isActive = true; stripe.heightAnchor.constraint(equalToConstant: 28).isActive = true
                        let choose = { [weak self] in
                            guard let self = self else { return }
                            if let i = self.taChosen.firstIndex(of: l.key) { self.taChosen.remove(at: i) } else { self.taChosen.append(l.key) }
                            fillList(); refreshEstimate(); showOnMap([l], true)
                        }
                        list.addArrangedSubview(row(48, on ? 2 : 0, legLabel(l), lsub, 14.5, stripe, choose, choose, "\(legLabel(l)), \(Int(l.length)) kilometres. \(on ? "Chosen" : "Not chosen")."))
                        list.addArrangedSubview(rule(48))
                    }
                }
            }
        }
        loader.regions { [weak self] rows in
            self?.taWorker.async {
                var found: [String: Int] = [:]
                for r in rows where r.name.hasPrefix("Te Araroa · ") {
                    var name = String(r.name.dropFirst("Te Araroa · ".count))
                    if let part = name.range(of: " · part ") { name = String(name[..<part.lowerBound]) }
                    let span = name.components(separatedBy: " → "); if span.count != 2 { continue }
                    guard let a = legs.firstIndex(where: { $0.from == span[0] }), let b = legs.lastIndex(where: { $0.to == span[1] }), b >= a,
                          let detail = r.metadata?.cells.flatMap({ PaintedArea.decode($0) })?.values.max() else { continue }
                    for k in a...b { found[legs[k].key] = max(found[legs[k].key] ?? 0, detail) }
                }
                DispatchQueue.main.async { if isOpen() { saved = found; fillList() } }
            }
        }
        // The offline tabs on top, as on Paint and Region (Te Araroa chosen; the pill slides over from [fromTab]).
        let tabs = segmented(["Paint", "Region", "Te Araroa"], { 2 }, from: fromTab) { [weak self] i in
            guard let self = self, i < 2 else { return }
            self.topoTab = i == 1
            let topo = self.topoTab
            let view = self.taReturnView.map { topo ? $0.copy(bearing: 0, pitch: 0) : $0 }; self.taReturnView = nil
            // Back to Region: the map glides to the earlier view, already north up and flat (no ease of its own).
            DispatchQueue.main.async { [weak self] in
                self?.returning = view != nil
                self?.startRegion(fromTab: 2)
                self?.returning = false
                if let v = view { DispatchQueue.main.async { [weak self] in self?.terrain.glide(to: v) } }
            }
        }
        let cards = NativeUi.row(spacing: 6); cards.alignment = .fill; cards.distribution = .fillEqually
        var detailCards: [TapRow] = []
        let styleDetails: () -> Void = { [weak self] in for (i, c) in detailCards.enumerated() { self?.styleCard(c, i + 1 == self?.taDetail) } }
        for k in 1...3 {
            let c = detailCard(k) { [weak self] in self?.taDetail = k; styleDetails(); fillList(); refreshEstimate(); showOnMap(chosen(), false) }
            detailCards.append(c); cards.addArrangedSubview(c)
        }
        styleDetails()
        let detailHead = UIView(); detailHead.pin(NativeUi.text("Detail for new downloads", 14.5, color: NativeUi.muted, bold: true), top: 8, leading: 2, bottom: 6, trailing: 0)
        content.addArrangedSubview(detailHead); content.addArrangedSubview(cards)
        content.addArrangedSubview(NativeUi.space(4))
        let listScroll = UIScrollView(); listScroll.pin(list, top: 0, leading: 0, bottom: 0, trailing: 0)
        list.widthAnchor.constraint(equalTo: listScroll.widthAnchor).isActive = true
        let listHeight = listScroll.heightAnchor.constraint(equalToConstant: 230); listHeight.isActive = true
        content.addArrangedSubview(listScroll)
        download.action = { [weak self] in
            guard let self = self else { return }
            if self.downloading { self.stopDownload(); return }
            if self.justFinished { return }
            let pick = chosen(); if pick.isEmpty { return }
            let detail = self.taDetail, base = self.taBase
            download.isEnabled = false; self.twoLines(estimate, "Preparing…", "")
            self.taWorker.async { [weak self] in
                let parts = TeAraroaOffline.legParts(d, pick, detail, TileLoader.MAX_PAINTED_TILES)
                let name = pick.count == 1 ? "\(pick[0].from) → \(pick[0].to)" : "\(pick.first!.from) → \(pick.last!.to)"
                let tasks = parts.enumerated().map { k, part -> TrackSheet.TaPart in
                    let title = "Te Araroa · " + (parts.count == 1 ? name : "\(part.first!.from) → \(part.last!.to) · part \(k + 1) of \(parts.count)")
                    var seen = Set<String>()
                    let sections = TeAraroaOffline.withBypasses(d, part.flatMap { $0.sections }.filter { seen.insert($0.slug).inserted })
                    return TrackSheet.TaPart(title: title, sections: sections) { TeAraroaOffline.legCells(d, part, detail) }
                }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    let started = self.teAraroaParts(tasks, base) { [weak self] ok, message in
                        if !ok { self?.toast(message) }; self?.refreshRegions(); if isOpen() { refreshEstimate() }
                    }
                    if !started { self.toast("Another map download is running. Try again when it finishes."); refreshEstimate() }
                }
            }
        }
        // The download bar at the foot, under Download, as on every offline page.
        let footerWrap = UIView(); footerWrap.pin(footer(estimate, download), top: 10, leading: 0, bottom: 0, trailing: 0); content.addArrangedSubview(footerWrap)
        // No back arrow: the tabs lead to the other offline pages; × closes.
        let panel = bottomPanel(nil, "Close Te Araroa offline", 0.62, { [weak self] in self?.closeBar(); self?.discardDraft() }, content, under: tabs,
                                tallFraction: OfflineUi.TALL_FRACTION) { [weak self] on in
            let screen = self?.root.safeAreaLayoutGuide.layoutFrame.height ?? 700
            listHeight.constant = 230 + (on ? (OfflineUi.TALL_FRACTION - 0.62) * screen : 0)
        }
        panelRef = panel
        bar = panel; taBarOpen = true; reopen = { [weak self] in self?.openTeAraroa(sectionSlug, backLabel: backLabel, back: back) }
        loader.coverageOverride = true
        fillList(); refreshEstimate(); showProgress()
        showOnMap(chosen(), true)
    }
    /// Bottom bar in the route bar's style: paper, rounded top, a 28 pt grip row holding
    /// [heading] and ✕ (as the route and track bars), scrolling content up to [maxFraction]
    /// of the screen. Drags on the top of the bar tuck it down to its grip row and back.
    private func bottomPanel(_ heading: UILabel?, _ closeLabel: String, _ maxFraction: CGFloat, _ close: @escaping () -> Void, _ content: UIStackView, back: (() -> Void)? = nil, backLabel: String = "Back", under: UIView? = nil,
                             tallFraction: CGFloat? = nil, onTall: @escaping (Bool) -> Void = { _ in }) -> UIView {
        onOpened()
        // A page replacing another takes its place at once; from closed, it slides up.
        // The page it replaces stays under it a moment, where it is drawn, so the bar glides from
        // its height to the new one.
        let old = leaving, replacing = old != nil; leaving = nil
        var oldShown: CGFloat = 0
        if let o = old {
            let ty = (o.layer.presentation() ?? o.layer).affineTransform().ty
            o.layer.removeAllAnimations(); o.transform = CGAffineTransform(translationX: 0, y: ty); oldShown = max(0, o.bounds.height - ty)
        }
        let panel = UIView(); panel.backgroundColor = NativeUi.paper
        panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]; panel.elevate(12)
        panel.tag = OfflineUi.BAR
        // The grip row exactly as the track bar's: the notch in the middle, × at the end, and at
        // the start "‹ page" back (orange) or the page's name.
        let grip = UIView(); grip.isAccessibilityElement = false; grip.accessibilityLabel = "Move the panel"
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        grip.pin(bar, width: 32, height: 4, centerX: true); bar.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        let x = ActionButton(type: .system); x.setTitle("×", for: .normal); x.titleLabel?.font = NativeUi.buttonFont(19); x.setTitleColor(NativeUi.ink, for: .normal)
        x.accessibilityLabel = closeLabel; x.action = close
        grip.pin(x, top: 0, bottom: 0, trailing: 0, width: 46)
        if let b = back {
            let backButton = ActionButton(type: .custom); NativeUi.back(backButton, "", to: backLabel); backButton.action = b
            grip.pin(backButton, top: 0, leading: 0, bottom: 0); backButton.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        } else if let l = heading {
            l.font = NativeUi.font(13.5, bold: true); l.textColor = NativeUi.ink; l.numberOfLines = 1; l.lineBreakMode = .byTruncatingTail
            grip.pin(l, leading: 16); l.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
            l.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        }
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: OfflineUi.GRIP)
        let scroll = UIScrollView(); scroll.showsVerticalScrollIndicator = true; scroll.keyboardDismissMode = .interactive
        scroll.pin(content, top: 0, leading: 0, bottom: 0, trailing: 0)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        let fit = scroll.heightAnchor.constraint(equalTo: content.heightAnchor); fit.priority = UILayoutPriority(749); fit.isActive = true
        panel.pin(scroll, leading: 16, trailing: 16)
        if let u = under {
            // Full width under the grip row, as Android's (16 pt each side, 6 pt below).
            panel.pin(u, leading: 16, trailing: 16); u.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
            scroll.topAnchor.constraint(equalTo: u.bottomAnchor, constant: 6).isActive = true
        } else { scroll.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true }
        let scrollFoot = scroll.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor, constant: -12); scrollFoot.isActive = true
        root.pin(panel, leading: 0, trailing: 0)
        let foot = panel.bottomAnchor.constraint(equalTo: root.bottomAnchor); foot.isActive = true
        barBottom = foot; barScroll = scroll; barScrollFoot = scrollFoot; barTyping = 0
        barFull = panel.topAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.topAnchor, constant: 12)
        // With the keyboard up the bar keeps below the status bar: its content scrolls instead.
        panel.topAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.topAnchor).isActive = true
        // A fraction of the whole height under the top bar, as Android (its root includes the gesture area).
        let normal = scroll.heightAnchor.constraint(lessThanOrEqualTo: root.heightAnchor, multiplier: maxFraction); normal.isActive = true
        let tall = tallFraction.map { scroll.heightAnchor.constraint(lessThanOrEqualTo: root.heightAnchor, multiplier: $0) }
        barLimits = [normal] + (tall.map { [$0] } ?? [])
        // Drags: on the grip row anywhere, and vertical drags in the bar's top [DRAG_ZONE] pt.
        let drag = PanelDrag(panel, grip: grip); panelDrag = drag
        drag.close = close
        // Lowered: the grip row and the tabs under it only.
        // Lowered: the grab handle only, above the home bar; the heading, back, × and tabs fade away.
        drag.peek = { [weak self] in SheetMotion.strip + (self?.root.safeAreaInsets.bottom ?? 0) }
        drag.strip = { [weak grip, weak under] in Array((grip?.subviews ?? []).dropFirst()) + (under.map { [$0] } ?? []) }
        // The map keeps to the space above the bar, as with the route and track bars.
        drag.onMove = { [weak self, weak panel, weak drag] in
            guard let self = self, let p = panel, self.bar === p else { return }
            let shown = max(0, p.frame.height - (drag?.slideTy ?? p.transform.ty))
            let held = self.frameHold()
            self.onCover(shown); self.onInset(shown)
            self.frameFollow(held, shown)
        }
        if let t = tall { drag.setTall = { [weak self] on in normal.isActive = !on; t.isActive = on; onTall(on); self?.root.layoutIfNeeded() } }
        let pan = UIPanGestureRecognizer(target: drag, action: #selector(PanelDrag.pan(_:))); pan.delegate = drag
        panel.addGestureRecognizer(pan)
        grip.addGestureRecognizer(UITapGestureRecognizer(target: drag, action: #selector(PanelDrag.tap)))
        // Under the menus (the layers panel and the routes drawer stay in front).
        root.bringSubviewToFront(panel)
        for v in root.subviews where v is PassThroughView || v.tag == NativeSheet.FRONT { root.bringSubviewToFront(v) }
        // From closed it slides up into place, as every bottom bar.
        if !replacing {
            root.layoutIfNeeded()
            panel.transform = CGAffineTransform(translationX: 0, y: panel.bounds.height)
            drag.slideIn()
        } else if let o = old {
            root.layoutIfNeeded()
            let h = panel.bounds.height
            // Taller: it rises from the old page's top. Shorter: the old page slides down behind it.
            if h > oldShown + 1 { o.removeFromSuperview(); panel.transform = CGAffineTransform(translationX: 0, y: h - oldShown); drag.slideIn() }
            else { SheetMotion.animate(SheetMotion.slideTime, { o.transform = CGAffineTransform(translationX: 0, y: max(0, o.bounds.height - h)) }) { _ in o.removeFromSuperview() } }
            // The new page's content fades in.
            for v in panel.subviews where v !== grip && v !== under { v.alpha = 0 }
            SheetMotion.animate(SheetMotion.slideTime, { for v in panel.subviews where v !== grip && v !== under { v.alpha = 1 } })
        }
        return panel
    }
    /// A closed bar sliding away.
    private var leaving: UIView?
    private let closeFollower = SlideFollower()
    static let GRIP: CGFloat = 28
    static let DRAG_ZONE: CGFloat = 114
    /// The Te Araroa page's tall stop: its content up to this much of the screen.
    static let TALL_FRACTION: CGFloat = 0.86
    private var panelDrag: PanelDrag?
    /// Moves an offline bar: open, tall, or lowered to its grip row and tabs (only × closes it).
    private final class PanelDrag: NSObject, UIGestureRecognizerDelegate {
        weak var panel: UIView?; weak var grip: UIView?
        private var start: CGFloat = 0
        /// Its height on screen changed (the map moves with it).
        var onMove: () -> Void = {}
        /// The bar's slide as drawn, while it animates to a stop (nil: as set).
        var slideTy: CGFloat?
        private let slide = SlideFollower()
        /// The tall stop (nil: only open).
        var setTall: ((Bool) -> Void)?
        private var tall = false
        /// Lowered to [peek].
        private var lowered = false
        private var dragging = false
        /// Height shown when lowered.
        var peek: () -> CGFloat = { OfflineUi.GRIP + 10 }
        /// The header faded at the lowest stop (SheetMotion.stripHeader).
        var strip: () -> [UIView] = { [] }
        private func lowShift() -> CGFloat { guard let p = panel else { return 0 }; return max(0, p.bounds.height - peek()) }
        private var watch: NSKeyValueObservation?
        init(_ panel: UIView, grip: UIView) {
            self.panel = panel; self.grip = grip; super.init()
            watch = panel.observe(\.bounds, options: [.new]) { [weak self] p, _ in
                // Lowered, it keeps to its tabs as its page grows or shrinks.
                if let self = self, self.lowered, !self.dragging, abs(p.transform.ty - self.lowShift()) > 1 { p.transform = CGAffineTransform(translationX: 0, y: self.lowShift()) }
                self?.onMove()
            }
        }
        private func tallStop(_ on: Bool) { guard tall != on, let set = setTall else { return }; tall = on; set(on) }
        /// The bar's × (kept for callers; a drag no longer closes it).
        var close: (() -> Void)?
        func slideIn() { settle(0) }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let p = panel else { return false }
            let at = pan.location(in: p), v = pan.velocity(in: p)
            if let gr = grip, at.y < gr.frame.maxY { return true }
            return at.y < OfflineUi.DRAG_ZONE && abs(v.y) > abs(v.x) * 1.2
        }
        private func settle(_ y: CGFloat) {
            SheetMotion.animate(SheetMotion.slideTime, { self.panel?.transform = CGAffineTransform(translationX: 0, y: y) }) { _ in self.slideTy = nil; self.onMove() }
            // The map follows the bar as it springs to its stop, as on Android.
            guard let p = panel else { return }
            slide.follow(p, for: SheetMotion.slideTime) { [weak self] ty in self?.slideTy = ty; self?.onMove(); self?.slideTy = nil }
        }
        @objc func tap() {
            guard panel != nil else { return }
            // Lowered → open; open ⇄ tall (where there is a tall stop), else open → lowered.
            if lowered { lowered = false } else if setTall != nil { tallStop(!tall) } else { lowered = lowShift() > 1 }
            SheetMotion.stripHeader(strip(), hidden: lowered)
            settle(lowered ? lowShift() : 0)
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let p = panel else { return }
            switch g.state {
            case .began:
                // Caught mid-slide: it stays where it is drawn.
                let drawn = (p.layer.presentation() ?? p.layer).affineTransform().ty
                slide.stop(); p.layer.removeAllAnimations(); p.transform = CGAffineTransform(translationX: 0, y: drawn); start = drawn; dragging = true
            case .changed: p.transform = CGAffineTransform(translationX: 0, y: min(max(0, start + g.translation(in: p.superview).y), lowShift())); onMove()
            case .ended, .cancelled, .failed:
                dragging = false
                let v = g.velocity(in: p.superview).y, dy = g.translation(in: p.superview).y
                if g.state != .ended { settle(lowered ? lowShift() : 0); return }
                // Pulled up from open: the tall stop; pulled down from it: open.
                if !lowered && setTall != nil && !tall && (dy < -30 || v < -300) { tallStop(true); settle(0); return }
                if tall && (dy > 30 || v > 300) { tallStop(false); settle(0); return }
                // As every bar: pulled down it lowers to the tabs; up again it opens.
                let h = p.bounds.height
                let i = SheetMotion.release([h - lowShift(), h], shown: h - p.transform.ty, speed: -v, moved: -dy, level: lowered ? 0 : 1, closable: false)
                lowered = i == 0 && lowShift() > 1
                SheetMotion.stripHeader(strip(), hidden: lowered)
                settle(lowered ? lowShift() : 0)
            default: break
            }
        }
    }
    /// The offline bar's tag (other bars keep the menus and this in front of them).
    static let BAR = 7302
    /// Each page's footer: its size line or, while downloading, the download bar in its place, and
    /// its Download button, which becomes Stop.
    private struct Footer { let info: UIView; let progress: UIView; let title: UILabel; let bar: UIProgressView; let count: UILabel; let button: UIButton; let label: String; var region: String? = nil }
    private var footers: [Footer] = []
    private func showProgress() {
        let complete = !downloading && Date() < completeUntil
        // While a saved region is edited its footer keeps its size and Save changes (which stops the
        // running download first); a region's page shows the bar only for its own download.
        // Editing the region that is downloading: the Paint page shows its download, as just after Download.
        for f in footers {
            let busy = downloading && (editing == nil ? f.region == nil || f.region == activeRegion() : f.region == nil && editing?.id == activeRegion())
            let done = complete && f.region == nil
            f.progress.isHidden = !(busy || done); f.info.isHidden = busy || done
            f.title.text = complete ? completeTitle : (downloadTitle.isBlank ? "Map" : downloadTitle)
            f.count.text = busy ? withPercent(progressText) : complete ? "✓ Downloaded" : ""
            if complete { f.bar.setProgress(1, animated: false) } else { showFraction(f.bar) }
            f.button.setTitle(busy ? "Stop" : f.label, for: .normal)
            f.button.accessibilityLabel = busy ? "Stop the download" : nil
            if busy { f.button.isEnabled = true; f.button.alpha = 1 }
            else if f.region != nil { f.button.isEnabled = !downloading; f.button.alpha = downloading ? 0.45 : 1 }
        }
        if downloading, let ring = sidebarRing { ring.fraction = CGFloat(mapFraction ?? 0) }
        showStatusChip()
    }
    /// The download's name, for the download bar and the status on the map.
    private var downloadTitle = ""
    /// A footer: [info] (the size) with the download bar in its place while downloading, then
    /// [extra] buttons (with their widths) and [download] (Stop while a download runs).
    private func footer(_ info: UIView, _ download: UIButton, _ extra: [(UIView, CGFloat)] = [], region: String? = nil) -> UIView {
        let slot = UIView()
        slot.pin(info, leading: 0, trailing: 0); info.centerYAnchor.constraint(equalTo: slot.centerYAnchor).isActive = true
        info.topAnchor.constraint(greaterThanOrEqualTo: slot.topAnchor).isActive = true
        let progress = NativeUi.column(); progress.isHidden = true
        let title = NativeUi.text("", 13, bold: true); title.numberOfLines = 1; title.lineBreakMode = .byTruncatingTail
        let bar = downloadBar(); let count = NativeUi.text("", 11.5, color: NativeUi.muted); count.numberOfLines = 1
        progress.addArrangedSubview(title)
        let barWrap = UIView(); barWrap.pin(bar, top: 5, leading: 0, bottom: 4, trailing: 0, height: 6); progress.addArrangedSubview(barWrap)
        progress.addArrangedSubview(count)
        slot.pin(progress, leading: 0, trailing: 0); progress.centerYAnchor.constraint(equalTo: slot.centerYAnchor).isActive = true
        progress.topAnchor.constraint(greaterThanOrEqualTo: slot.topAnchor).isActive = true
        slot.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        // The slot is as tall as the size text (at least 46): without this the text could stretch.
        info.setContentHuggingPriority(.required, for: .vertical); progress.setContentHuggingPriority(.required, for: .vertical)
        let fitInfo = slot.heightAnchor.constraint(equalTo: info.heightAnchor); fitInfo.priority = .defaultHigh; fitInfo.isActive = true
        footers.append(Footer(info: info, progress: progress, title: title, bar: bar, count: count, button: download, label: download.title(for: .normal) ?? "Download", region: region))
        let row = NativeUi.row(spacing: 8)
        slot.setContentHuggingPriority(.defaultLow, for: .horizontal); slot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(slot)
        for (v, w) in extra { v.widthAnchor.constraint(equalToConstant: w).isActive = true; v.heightAnchor.constraint(equalToConstant: 46).isActive = true; row.addArrangedSubview(v) }
        download.widthAnchor.constraint(equalToConstant: extra.isEmpty ? 124 : 104).isActive = true; download.heightAnchor.constraint(equalToConstant: 46).isActive = true
        row.addArrangedSubview(download); row.setCustomSpacing(extra.isEmpty ? 10 : 8, after: extra.last?.0 ?? slot)
        return row
    }
    private func downloadBar() -> UIProgressView {
        let b = UIProgressView(progressViewStyle: .default); b.progressTintColor = NativeUi.orange; b.trackTintColor = NativeUi.chip
        b.layer.cornerRadius = 3; b.clipsToBounds = true; b.isAccessibilityElement = false
        return b
    }
    /// Done so far (0..1) from "1,234 / 5,678", or nil while it cannot be told (preparing, huts and pages).
    private func fraction(_ text: String) -> Double? {
        guard let r = text.range(of: "([\\d,]+) / ([\\d,]+)", options: .regularExpression) else { return nil }
        let parts = text[r].components(separatedBy: " / ").map { Double($0.replacingOccurrences(of: ",", with: "")) }
        guard parts.count == 2, let done = parts[0], let total = parts[1], total > 0 else { return nil }
        return min(1, max(0, done / total))
    }
    /// The same bar on every page: it fills as files arrive, and waits empty while the huts,
    /// pages and DOC tracks come first.
    private func showFraction(_ bar: UIProgressView) {
        bar.alpha = 1; bar.setProgress(Float(mapFraction ?? 0), animated: mapFraction != nil)
    }
    /// The map's own part done (nil while the huts, pages and DOC tracks come first).
    private var mapFraction: Double? { progressText.hasPrefix("Map") ? fraction(progressText) : nil }
    /// One figure for how far it is: "42%" (the map), or the step before it ("DOC tracks"), and
    /// what it is waiting for.
    private func withPercent(_ text: String) -> String {
        guard let f = fraction(text) else { return text }
        let parts = text.components(separatedBy: " · "), now = parts[0] == "Map" ? "\(Int(f * 100))%" : parts[0]
        return ([now] + parts.dropFirst(2)).joined(separator: " · ")
    }
    /// Download status on the map, wherever you are, while the Offline maps panel (which shows
    /// its own download bar) is closed; tap it to open the panel.
    private var statusChip: UIView?, statusText: UILabel?, statusBar: UIProgressView?
    private func showStatusChip() {
        if !downloading || bar != nil { statusChip?.removeFromSuperview(); statusChip = nil; statusText = nil; statusBar = nil; return }
        if statusChip == nil {
            let chip = TapRow { [weak self] in self?.openActive() }
            chip.backgroundColor = NativeUi.glass; chip.layer.cornerRadius = 14; chip.elevate(4)
            chip.isAccessibilityElement = true; chip.accessibilityLabel = "Download status. Opens the region."
            let t = NativeUi.text("", 12); t.numberOfLines = 2; statusText = t
            let b = downloadBar(); statusBar = b
            chip.pin(t, top: 7, leading: 12, trailing: 12)
            chip.pin(b, leading: 12, bottom: 8, trailing: 12, height: 4); b.topAnchor.constraint(equalTo: t.bottomAnchor, constant: 5).isActive = true
            chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
            Popups.add(chip, first: true)
            statusChip = chip
        }
        statusText?.text = "Downloading \(downloadTitle.isBlank ? "map" : downloadTitle) · \(withPercent(progressText))"
        if let b = statusBar { showFraction(b) }
    }
    /// A segmented choice's holder: [restyle] shows the current choice again. The chosen one sits
    /// on a filled pill that slides to it.
    final class SegmentBox: UIView {
        var restyle: () -> Void = {}
        let pill = UIView()
        var row: UIStackView?
        /// The choice the pill is on (nil: not placed yet).
        var at: Int?
        /// Where the pill starts before sliding to the choice, once laid out (a tab switch).
        var from: Int?
        func frameFor(_ i: Int) -> CGRect? {
            guard let r = row, i >= 0, i < r.arrangedSubviews.count, r.bounds.width > 0, r.arrangedSubviews[i].frame.width > 0 else { return nil }
            return r.convert(r.arrangedSubviews[i].frame, to: self)
        }
        /// The pill to choice [i]: slid there, or put there at once.
        func pillTo(_ i: Int, slide: Bool) {
            at = i
            guard let f = frameFor(i) else { return }
            if slide && !pill.isHidden && pill.frame.width > 0 {
                SheetMotion.animate(SheetMotion.slideTime, { self.pill.frame = f })
            } else { pill.frame = f; pill.isHidden = false }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            // The tabs inside the row are placed by the row's own layout, which runs after this:
            // laid out now, or on first opening the pill took an empty frame and never showed.
            row?.layoutIfNeeded()
            guard let i = at else { return }
            if let start = from, start != i, let f = frameFor(start) {
                from = nil; pill.frame = f; pill.isHidden = false
                DispatchQueue.main.async { [weak self] in self?.pillTo(i, slide: true) }
            } else if pill.layer.animationKeys()?.isEmpty ?? true, let f = frameFor(i) { pill.frame = f; pill.isHidden = false }
        }
    }
    /// A small heading above a group (LEGS BETWEEN FOOD STOPS), with optional links on the right.
    private func label(_ text: String, _ links: [(String, () -> Void)] = []) -> UIView {
        let row = NativeUi.row(spacing: 0)
        let l = UILabel(); l.attributedText = NSAttributedString(string: text.uppercased(), attributes: [.kern: 0.4, .font: NativeUi.font(11.5, bold: true), .foregroundColor: NativeUi.muted])
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(l)
        for (t, a) in links { row.addArrangedSubview(link(t, a)) }
        let wrap = UIView(); wrap.pin(row, top: 6, leading: 2, bottom: 4, trailing: 0)
        return wrap
    }
    private static let CARD_NAME = 7401, CARD_MARK = 7402
    /// A detail choice: its colour, name and zoom; the chosen one outlined.
    private func detailCard(_ d: Int, _ tap: @escaping () -> Void) -> TapRow {
        let c = TapRow(tap)
        let dot = DetailMark(OfflineUi.color(PaintedArea.COLORS[d])); dot.tag = OfflineUi.CARD_MARK
        dot.widthAnchor.constraint(equalToConstant: 16).isActive = true; dot.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let name = NativeUi.text(PaintedArea.NAMES[d], 11.5); name.textAlignment = .center; name.numberOfLines = 1; name.adjustsFontSizeToFitWidth = true; name.minimumScaleFactor = 0.75; name.tag = OfflineUi.CARD_NAME
        let stack = NativeUi.column(spacing: 3); stack.alignment = .center; stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(dot); stack.addArrangedSubview(name)
        c.pin(stack, top: 9, leading: 2, bottom: 8, trailing: 2)
        c.layer.cornerRadius = 11; c.backgroundColor = NativeUi.surface
        c.isAccessibilityElement = true; c.accessibilityTraits = .button
        c.accessibilityLabel = "\(PaintedArea.NAMES[d]) detail"
        return c
    }
    /// [brush]: a brush dipped in the card's colour in place of its dot (what a finger paints with now).
    private func styleCard(_ card: UIView, _ on: Bool, brush: Bool = false) {
        (card.viewWithTag(OfflineUi.CARD_MARK) as? DetailMark)?.brush = on && brush
        card.layer.borderWidth = on ? 2.5 : 1.5; card.layer.borderColor = (on ? NativeUi.ink : NativeUi.line).cgColor
        (card.viewWithTag(OfflineUi.CARD_NAME) as? UILabel)?.font = NativeUi.font(11.5, bold: on)
        card.accessibilityTraits = on ? [.button, .selected] : .button
    }
    /// Segmented choice (tabs; Whole trail / North / South): the chosen one filled.
    private func segmented(_ labels: [String], _ selected: @escaping () -> Int, height: CGFloat = 34, size: CGFloat = 13, from: Int? = nil, _ choose: @escaping (Int) -> Void) -> SegmentBox {
        let box = SegmentBox(); box.backgroundColor = NativeUi.chip; box.layer.cornerRadius = height < 34 ? 9 : 11
        // The chosen tab filled, as in the builds before the sliding pill (which could miss its place).
        let row = UIStackView(); row.axis = .horizontal; row.distribution = .fillEqually
        box.pin(row, top: 3, leading: 3, bottom: 3, trailing: 3); box.row = row
        var views: [TapRow] = []
        func style() {
            let sel = selected()
            for (i, v) in views.enumerated() {
                let on = i == sel
                v.backgroundColor = on ? NativeUi.ink : .clear
                (v.viewWithTag(1) as? UILabel)?.textColor = on ? NativeUi.onInk : NativeUi.ink
                (v.viewWithTag(1) as? UILabel)?.font = NativeUi.font(size, bold: on)
                v.accessibilityTraits = on ? [.button, .selected] : .button
            }
        }
        for (i, text) in labels.enumerated() {
            let v = TapRow { choose(i); style() }
            v.layer.cornerRadius = 8
            let l = NativeUi.text(text, size); l.textAlignment = .center; l.numberOfLines = 1; l.adjustsFontSizeToFitWidth = true; l.minimumScaleFactor = 0.8; l.tag = 1
            v.pin(l, leading: 4, trailing: 4); l.centerYAnchor.constraint(equalTo: v.centerYAnchor).isActive = true
            v.heightAnchor.constraint(equalToConstant: height).isActive = true
            v.isAccessibilityElement = true; v.accessibilityLabel = text
            views.append(v); row.addArrangedSubview(v)
        }
        style(); box.restyle = style
        return box
    }
    /// Bold first line (the size), plain second (files, legs).
    /// Each size label's own text size: setting attributed text makes the label's font that of
    /// its first run (the larger bold heading), so reading it back would grow on every refresh.
    private var baseSizes: [ObjectIdentifier: CGFloat] = [:]
    private func baseSize(_ view: UILabel) -> CGFloat {
        let id = ObjectIdentifier(view)
        if let s = baseSizes[id] { return s }
        baseSizes[id] = view.font.pointSize; return view.font.pointSize
    }
    /// One plain line in a size label, at its own size.
    private func plain(_ view: UILabel, _ text: String) {
        view.font = NativeUi.font(baseSize(view)); view.text = text
    }
    private func twoLines(_ view: UILabel, _ head: String, _ sub: String) {
        let size = baseSize(view)
        let text = NSMutableAttributedString(string: head, attributes: [.font: NativeUi.font(size * 1.18, bold: true), .foregroundColor: view.textColor ?? NativeUi.ink])
        withDot(text, size)
        if !sub.isEmpty { text.append(NSAttributedString(string: "\n" + sub, attributes: [.font: NativeUi.font(size), .foregroundColor: view.textColor ?? NativeUi.ink])) }
        view.attributedText = text
    }
    /// A small ⓘ after [text]: its label opens what the download saves.
    @discardableResult private func withDot(_ text: NSMutableAttributedString, _ size: CGFloat) -> NSMutableAttributedString {
        let dot = NSTextAttachment()
        dot.image = UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: size + 1, weight: .regular))?.withTintColor(NativeUi.muted, renderingMode: .alwaysOriginal)
        text.append(NSAttributedString(string: "  ")); text.append(NSAttributedString(attachment: dot))
        return text
    }
    /// Taps on a label (its ⓘ): a closure held for the label's life.
    private final class Tapper: NSObject { let run: () -> Void; init(_ run: @escaping () -> Void) { self.run = run }; @objc func fire() { run() } }
    private var tappers: [Tapper] = []
    private func onTap(_ label: UILabel, _ run: @escaping () -> Void) {
        let t = Tapper(run); tappers.append(t)
        label.isUserInteractionEnabled = true; label.addGestureRecognizer(UITapGestureRecognizer(target: t, action: #selector(Tapper.fire)))
        label.accessibilityHint = "Shows what the download saves"
    }
    /// What a download saves, in a small dark card above [anchor]; a tap anywhere closes it.
    private func infoCard(_ anchor: UIView, _ title: String, _ items: [String], note: String? = nil) {
        let shade = TapRow {}
        root.pin(shade, top: 0, leading: 0, bottom: 0, trailing: 0)
        shade.addAction(UIAction { [weak shade] _ in shade?.removeFromSuperview() }, for: .touchUpInside)
        let card = UIView(); card.backgroundColor = NativeUi.surface; card.layer.cornerRadius = 14; card.elevate(10); card.isUserInteractionEnabled = false
        let column = NativeUi.column(spacing: 3)
        column.addArrangedSubview(NativeUi.text(title, 13.5, color: NativeUi.ink, bold: true)); column.setCustomSpacing(6, after: column.arrangedSubviews[0])
        for item in items {
            let dot = UIView(); dot.backgroundColor = NativeUi.orange; dot.layer.cornerRadius = 3.5
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true; dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            let row = NativeUi.row(spacing: 9); row.alignment = .center
            row.addArrangedSubview(dot); row.addArrangedSubview(NativeUi.text(item, 13, color: NativeUi.ink))
            column.addArrangedSubview(row)
        }
        if let n = note { let l = NativeUi.text(n, 11.5, color: NativeUi.ink); l.alpha = 0.7; column.setCustomSpacing(7, after: column.arrangedSubviews.last!); column.addArrangedSubview(l) }
        card.pin(column, top: 13, leading: 15, bottom: 12, trailing: 15)
        shade.pin(card, leading: 12, trailing: 12)
        let top = anchor.convert(anchor.bounds, to: root).minY
        card.bottomAnchor.constraint(equalTo: root.topAnchor, constant: max(80, top - 8)).isActive = true
        card.isAccessibilityElement = true; card.accessibilityLabel = ([title] + items + [note].compactMap { $0 }).joined(separator: ". ")
        UIAccessibility.post(notification: .layoutChanged, argument: card)
    }
    private func photoName(_ base: MapSettings.Base) -> String { base == .SATELLITE ? "Satellite" : "LINZ aerial" }
    /// The detail colours of [cells] shaded on the map, as the Paint tab shades a painting.
    /// The detail colours of [cells] shaded on the map, as the Paint tab shades a painting: drawn for
    /// the area in view (as sharp at any zoom however much is chosen), again when the map moves.
    private var tintSource: [Int: Int]?, tintDone: () -> Bool = { true }
    private var tintArea: (Double, Double, Double)?, tintBusy = false, tintAgain = false, tintTimer: Timer?, tintGeneration = 0
    private func tintCells(_ cells: [Int: Int]?, _ done: @escaping () -> Bool = { true }) {
        tintTimer?.invalidate(); tintTimer = nil
        guard let cells = cells, !cells.isEmpty else { tintSource = nil; tintArea = nil; terrain.coverage(nil, nil); return }
        tintSource = cells; tintDone = done; tintArea = nil; tintGeneration += 1; tint(true)
        tintTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.tint(false) }
    }
    private func tint(_ force: Bool) {
        guard let cells = tintSource else { tintTimer?.invalidate(); tintTimer = nil; return }
        if !tintDone() { tintSource = nil; tintTimer?.invalidate(); tintTimer = nil; return }
        guard let b = PaintedArea.boundsOf(cells) else { return }
        let x0 = (b.west + 180) / 360, x1 = (b.east + 180) / 360, y0 = CameraMath.mercatorY(b.north), y1 = CameraMath.mercatorY(b.south)
        let whole = max(x1 - x0, y1 - y0) / 2 * 1.04
        let pose = terrain.pose, view = 4.0 / pow(2.0, pose.zoom)
        // All of it when it fits the view's window; else the window around the view.
        let (cx, cy, half) = whole <= view ? ((x0 + x1) / 2, (y0 + y1) / 2, whole) : ((pose.longitude + 180) / 360, CameraMath.mercatorY(pose.latitude), view)
        let moved = tintArea.map { a in abs(a.0 - cx) > a.2 / 4 || abs(a.1 - cy) > a.2 / 4 || abs(log2(a.2 / half)) >= 0.5 } ?? true
        if !force && !moved { return }
        if tintBusy { tintAgain = true; return }
        tintBusy = true
        let generation = tintGeneration, done = tintDone
        overlayWorker.async { [weak self] in
            let (out, bounds) = PaintedArea.raster(cells, cx, cy, half, CacheCoverage.SIZE, 120)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.tintBusy = false
                if self.tintSource != nil && generation == self.tintGeneration && done() {
                    self.terrain.coverage(out, bounds); self.tintArea = (cx, cy, half)
                }
                if self.tintAgain { self.tintAgain = false; self.tint(true) }
            }
        }
    }
    /// A short note at the top of the map, as the map status.
    private var hintView: PaddedLabel?
    private var hintHide: DispatchWorkItem?
    private func hint(_ text: String) {
        hintHide?.cancel()
        let view: PaddedLabel
        if let existing = hintView { view = existing } else {
            let l = PaddedLabel(); l.insets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            l.font = NativeUi.font(12); l.textColor = NativeUi.ink; l.backgroundColor = NativeUi.glass; l.layer.cornerRadius = 14; l.clipsToBounds = true
            l.numberOfLines = 2; l.textAlignment = .center
            Popups.add(l)
            hintView = l; view = l
        }
        view.text = text; view.alpha = 0
        UIView.animate(withDuration: 0.2) { view.alpha = 1 }
        let hide = DispatchWorkItem { [weak self] in
            guard let v = self?.hintView else { return }
            UIView.animate(withDuration: 0.25, animations: { v.alpha = 0 }) { _ in if self?.hintView === v { v.removeFromSuperview(); self?.hintView = nil } }
        }
        hintHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: hide)
    }
    /// "Hold, then drag to paint": shown over the map when the Paint tab opens.
    private var paintHintView: UIView?
    private var paintHintHide: DispatchWorkItem?
    private func paintHint() {
        paintHintHide?.cancel(); paintHintView?.removeFromSuperview()
        let view = TapRow { [weak self] in self?.paintHintHide?.perform() }
        // In the light or dark theme, below the map's buttons (clear of the compass and layers), until
        // the first stroke (or a tap on it).
        view.backgroundColor = NativeUi.glass; view.layer.cornerRadius = 18; view.elevate(6)
        let words = NativeUi.text("Hold, then drag to paint", 13.5, color: NativeUi.ink, bold: true); words.isUserInteractionEnabled = false
        view.pin(words, top: 9, leading: 16, bottom: 9, trailing: 16)
        view.isAccessibilityElement = true; view.accessibilityLabel = "Hold, then drag to paint."
        root.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                                     view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: OfflineUi.PAINT_HINT_TOP)])
        paintHintView = view; view.alpha = 0
        UIView.animate(withDuration: 0.2) { view.alpha = 1 }
        let hide = DispatchWorkItem { [weak self, weak view] in
            guard let v = view else { return }
            if self?.paintHintView === v { self?.paintHintView = nil }
            UIView.animate(withDuration: 0.25, animations: { v.alpha = 0 }) { _ in v.removeFromSuperview() }
        }
        paintHintHide = hide
    }
    /// The paint hint's top: below the layers button (52 + 34) on the map.
    static let PAINT_HINT_TOP: CGFloat = 96
    /// Adds [view] over the map (under the controls' bars and menus).
    private func addOverMap(_ view: UIView) {
        mapHost.insertSubview(view, aboveSubview: terrain)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: terrain.leadingAnchor), view.trailingAnchor.constraint(equalTo: terrain.trailingAnchor),
                                     view.topAnchor.constraint(equalTo: terrain.topAnchor), view.bottomAnchor.constraint(equalTo: terrain.bottomAnchor)])
    }
    /// Height of the map (points) the bar covers.
    private var barInset: CGFloat {
        guard let b = bar else { return 0 }
        root.layoutIfNeeded()
        let top = b.convert(CGPoint.zero, to: terrain).y
        return max(0, terrain.bounds.height - top)
    }

    // ---- Saved regions (the routes drawer's list) ----
    private var refreshRegions: () -> Void = {}
    /// Saved downloads' weather, updated where older than 3 hours (Weather.refreshRegions).
    func refreshWeather() { Weather.refreshRegions(loader) { [weak self] in self?.refreshRegions() } }
    private let thumbs = DispatchQueue(label: "RazorbackRegionThumbs", qos: .utility)
    private var thumbCache: [String: UIImage] = [:], thumbOrder: [String] = []
    /// Fills [list] with saved-region cards: an overview image, name, status and size;
    /// View, Resume, Rename and Delete. [close] closes the drawer (before View).
    func fillSavedRegions(_ list: UIStackView, _ close: @escaping () -> Void) {
        refreshRegions = { [weak self, weak list] in if let l = list { self?.fillSavedRegions(l, close) } }
        loader.regions { [weak self, weak list] rows in
            guard let self = self, let list = list, list.window != nil || list.superview != nil else { return }
            list.arrangedSubviews.forEach { $0.removeFromSuperview() }
            // Unfinished (stopped, interrupted or failed part way): flagged in the sidebar.
            self.onUnfinished(rows.filter { self.unfinished($0) }.count)
            // Drafts first: paintings saved to finish later.
            let saved = self.drafts()
            if !saved.isEmpty {
                let heading = NativeUi.text("Drafts", 17, bold: true)
                let wrap = UIView(); wrap.pin(heading, top: 16, leading: 0, bottom: 2, trailing: 0); list.addArrangedSubview(wrap)
                for d in saved { list.addArrangedSubview(self.draftCard(d, close)) }
            }
            if rows.isEmpty {
                // Nothing saved: what goes here, and a button to start a download.
                if saved.isEmpty {
                    list.addArrangedSubview(NativeUi.emptyState(.map, "No offline maps yet", "Download an area before you go. The map, terrain and track weather then work with no signal.", "Download an area") { [weak self] in close(); self?.startRegion() })
                }
                return
            }
            let heading = NativeUi.text("Saved regions", 17, bold: true)
            let wrap = UIView(); wrap.pin(heading, top: 16, leading: 0, bottom: 2, trailing: 0); list.addArrangedSubview(wrap)
            for region in rows { list.addArrangedSubview(self.regionCard(region, close)) }
        }
    }
    /// Stopped, interrupted or failed part way (not the one downloading now).
    private func unfinished(_ region: OfflineStore.Region) -> Bool { region.status.hasPrefix("Partial") || region.status.hasPrefix("Downloading") && !downloading }
    /// How far an unfinished download got (the store keeps "… · 41%").
    private func percentOf(_ region: OfflineStore.Region) -> Int? { region.status.range(of: "\\d+(?=%)", options: .regularExpression).flatMap { Int(region.status[$0]) } }
    /// Why an unfinished download stopped (the bar under it says how far it got).
    private func stoppedNote(_ region: OfflineStore.Region) -> String {
        let s = region.status
        if s.contains("storage full") { return "Phone storage full" }
        if s.contains("missing") {
            let n = s.range(of: "\\d+(?= tiles missing)", options: .regularExpression).map { String(s[$0]) } ?? "Some"
            return n == "1" ? "1 map tile missing" : "\(n) map tiles missing"
        }
        return s.contains("cancelled") ? "Download stopped" : s.contains("interrupted") || s.hasPrefix("Downloading") ? "Download interrupted" : "Download failed"
    }
    /// The sidebar row's ring for the download now running.
    private weak var sidebarRing: ProgressRing?
    private func link(_ text: String, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .custom); b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.font(13); b.setTitleColor(NativeUi.link, for: .normal)
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 14); b.heightAnchor.constraint(equalToConstant: 36).isActive = true
        b.action = action
        return b
    }
    /// A saved region: its overview, name and size; tap to see it on the map, ⋯ for the rest.
    /// Downloading: a ring filling as it goes; unfinished: ⚠.
    private func regionCard(_ region: OfflineStore.Region, _ close: @escaping () -> Void) -> UIView {
        let meta = region.metadata
        let size = String(format: "%.0f MB", Double(region.bytes) / 1048576)
        let row = TapRow { [weak self] in if let m = meta { close(); self?.viewRegion(region, m) } }
        row.isAccessibilityElement = true; row.accessibilityTraits = .button
        row.accessibilityLabel = "\(region.name), \(size)\(unfinished(region) ? ", unfinished" : "")"
        let line = NativeUi.row(spacing: 10)
        let image = UIImageView(); image.contentMode = .scaleAspectFill; image.clipsToBounds = true; image.layer.cornerRadius = 8
        image.backgroundColor = NativeUi.chip; image.layer.borderWidth = 1; image.layer.borderColor = NativeUi.line.cgColor
        image.widthAnchor.constraint(equalToConstant: 50).isActive = true; image.heightAnchor.constraint(equalToConstant: 42).isActive = true
        line.addArrangedSubview(image)
        let details = NativeUi.column()
        let name = NativeUi.text(region.name, 13.5, bold: true); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
        details.addArrangedSubview(name)
        let partial = unfinished(region)
        let sub = partial ? "\(size) · " + (percentOf(region).map { "\($0)% downloaded" } ?? "part downloaded") : meta?.saved.map { "\(size) · saved \(NativeUi.ago($0))" } ?? size
        details.addArrangedSubview(NativeUi.text(sub, 11.5, color: partial ? NativeUi.orange : NativeUi.detail))
        details.setContentHuggingPriority(.defaultLow, for: .horizontal); details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(details)
        let active = downloading && region.status.hasPrefix("Downloading")
        if active {
            let ring = ProgressRing(); ring.fraction = CGFloat(mapFraction ?? 0); ring.accessibilityLabel = "Downloading"
            ring.widthAnchor.constraint(equalToConstant: 22).isActive = true; ring.heightAnchor.constraint(equalToConstant: 22).isActive = true
            sidebarRing = ring
            let holder = UIView(); holder.pin(ring, top: 0, leading: 0, bottom: 0, trailing: 7); line.addArrangedSubview(holder)
        } else {
            let warn = unfinished(region)
            let more = ActionButton(type: .custom); more.setTitle(warn ? "⚠" : "⋯", for: .normal)
            more.titleLabel?.font = NativeUi.font(warn ? 15 : 19); more.setTitleColor(warn ? NativeUi.orange : NativeUi.muted, for: .normal)
            more.accessibilityLabel = warn ? "Unfinished. More for \(region.name)" : "More for \(region.name)"
            more.widthAnchor.constraint(equalToConstant: 36).isActive = true; more.heightAnchor.constraint(equalToConstant: 36).isActive = true
            more.action = { [weak self, weak more] in if let m = more { self?.regionMenu(m, region, close) } }
            line.addArrangedSubview(more)
        }
        row.pin(line, top: 9, leading: 0, bottom: 9, trailing: 0)
        let view = NativeUi.column()
        view.addArrangedSubview(row)
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.addArrangedSubview(rule)
        if let m = meta { thumbnail(region.id, m) { image.image = $0 } }
        return view
    }
    /// A saved region's ⋯: Resume (when unfinished), Rename and Delete.
    private func regionMenu(_ anchor: UIView, _ region: OfflineStore.Region, _ close: @escaping () -> Void) {
        var items: [Popups.Item] = []
        if unfinished(region) { items.append(Popups.Item(stoppedNote(region), note: true)) }
        if let m = region.metadata, !downloading, unfinished(region) { items.append(Popups.Item("Resume") { [weak self] in self?.resume(region, m) }) }
        items.append(Popups.Item("Rename") { [weak self] in self?.renameRegion(region) })
        items.append(Popups.Item("Delete", danger: true) { [weak self] in
            self?.confirm("Delete \(region.name) from this device?", "Delete", destructive: true) {
                guard let self = self else { return }
                self.thumbCache[region.id] = nil
                self.loader.removeRegion(region.id) { [weak self] in
                    self?.refreshRegions()
                    self?.loader.storedCoverage { c in self?.stored = c; self?.refreshOverlay(true) }
                }
            }
        })
        Popups.menu(anchor, items)
    }
    /// A saved region on the map: framed, its area shaded in the detail colours it was
    /// saved at (as on the Paint tab), with its name and a key. ✕ or Back closes.
    private func viewRegion(_ region: OfflineStore.Region, _ meta: OfflineStore.Metadata) {
        closeBar()
        let b = meta.bounds
        let cells = meta.cells.flatMap { PaintedArea.decode($0) }
        let whole = max(0, PaintedArea.detailForZoom(meta.zoom))
        let x0 = (b.west + 180) / 360, x1 = (b.east + 180) / 360, y0 = CameraMath.mercatorY(b.north), y1 = CameraMath.mercatorY(b.south)
        let cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, half = max(x1 - x0, y1 - y0) / 2 * 1.02
        let content = NativeUi.column()
        func padded(_ v: UIView, top: CGFloat) -> UIView { let w = UIView(); w.pin(v, top: top, leading: 0, bottom: 0, trailing: 0); return w }
        // Name on its own line (room above it), then what was saved and when.
        let name = NativeUi.text(region.name, 18, bold: true); name.numberOfLines = 2
        // The name up beside the close button (over the grip row).
        let nameRow = UIView(); nameRow.pin(name, top: -14, leading: 0, bottom: 2, trailing: 30)
        func mapName(_ n: String) -> String { n == "SATELLITE" ? "Satellite" : n == "TOPO" ? "NZ Topo" : "Aerial" }
        var maps = [mapName(meta.basemap)] + meta.also.map(mapName)
        if meta.basemap != "TOPO" && (meta.topo ?? meta.overlays) { maps.append("NZ Topo") }
        var seen = Set<String>(); maps = maps.filter { seen.insert($0).inserted }
        let sub = ([maps.joined(separator: " + ")] + (meta.saved.map { ["saved \(NativeUi.ago($0))"] } ?? [])).joined(separator: " · ")
        content.addArrangedSubview(NativeUi.text(sub, 12.5, color: NativeUi.muted))
        if let wx = Weather.regionLine(region.id) { content.addArrangedSubview(NativeUi.text(wx, 12.5, color: NativeUi.muted)) }
        // Size, area, best detail and status between rules, as the route and track bars' stats.
        var counts: [Int: Int] = [:]
        if let cells = cells { for d in cells.values { counts[d, default: 0] += 1 } } else { counts[whole] = 1 }
        let km2: Double
        if let cells = cells { let side = 40075.017 * cos((b.south + b.north) / 2 * .pi / 180) / Double(PaintedArea.GRID); km2 = Double(cells.count) * side * side }
        else { let e = extentKm(b); km2 = e.0 * e.1 }
        let status = (region.status.components(separatedBy: " ·").first ?? region.status).trimmingCharacters(in: .whitespaces)
        let stats = NativeUi.row(spacing: 0); stats.distribution = .fillEqually
        for (k, v) in [("Size", String(format: "%.0f MB", Double(region.bytes) / 1048576)), ("Area", "\(km(km2)) km²"),
                       ("Best detail", PaintedArea.NAMES[counts.keys.max() ?? whole]), ("Status", unfinished(region) || activeRegion() == region.id ? "" : status.isEmpty ? "Saved" : status)] where !v.isEmpty {
            // (How far a download has got is said once, beside its bar below.)
            let cell = NativeUi.column(spacing: 1)
            cell.addArrangedSubview(NativeUi.text(k, 11.5, color: NativeUi.muted))
            let value = NativeUi.text(v, 15, bold: true); value.numberOfLines = 1; value.adjustsFontSizeToFitWidth = true; value.minimumScaleFactor = 0.8
            cell.addArrangedSubview(value)
            stats.addArrangedSubview(cell)
        }
        func rule() -> UIView { let v = UIView(); v.backgroundColor = NativeUi.line; v.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true; return v }
        content.addArrangedSubview(padded(rule(), top: 12)); content.addArrangedSubview(padded(stats, top: 8)); content.addArrangedSubview(padded(rule(), top: 8))
        let edit = smallButton("Edit area", primary: true, height: 40) { [weak self] in self?.editRegion(region, meta) }
        edit.accessibilityLabel = "Edit \(region.name)"
        let rename = smallButton("Rename", height: 40) { [weak self] in
            Popups.input("Rename region", region.name, max: 60) { [weak self] n in
                guard let self = self else { return }
                self.loader.renameRegion(region.id, n) { [weak self] in self?.refreshRegions() }
                self.viewRegion(OfflineStore.Region(id: region.id, name: n, status: region.status, bytes: region.bytes, resources: region.resources, metadata: region.metadata), meta)
            }
        }
        let delete = smallButton("Delete", height: 40) { [weak self] in
            self?.confirm("Delete \(region.name) from this device?", "Delete", destructive: true) {
                guard let self = self else { return }
                self.closeBar(); self.thumbCache[region.id] = nil
                self.loader.removeRegion(region.id) { [weak self] in
                    self?.refreshRegions()
                    self?.loader.storedCoverage { c in self?.stored = c; self?.refreshOverlay(true) }
                }
            }
        }
        delete.setTitleColor(NativeUi.link, for: .normal)
        let buttons = NativeUi.row(spacing: 8); buttons.distribution = .fillEqually
        for v in [edit, rename, delete] { buttons.addArrangedSubview(v) }
        // Unfinished, or downloading now: how far it got and Resume (Stop while it runs), as the
        // other offline pages' footers.
        if activeRegion() == region.id || unfinished(region) {
            let percent = percentOf(region)
            let info = NativeUi.column()
            let note = NativeUi.text(stoppedNote(region), 13, color: NativeUi.orange, bold: true); note.numberOfLines = 1; note.lineBreakMode = .byTruncatingTail
            info.addArrangedSubview(note)
            let bar = downloadBar(); bar.setProgress(Float(percent ?? 0) / 100, animated: false)
            let barWrap = UIView(); barWrap.pin(bar, top: 5, leading: 0, bottom: 4, trailing: 0, height: 6); info.addArrangedSubview(barWrap)
            let detail = NativeUi.text("\(percent ?? 0)% downloaded", 11.5, color: NativeUi.muted)
            detail.numberOfLines = 1; detail.lineBreakMode = .byTruncatingTail
            info.addArrangedSubview(detail)
            let go = smallButton("Resume", primary: true, height: 46) { [weak self] in
                guard let self = self else { return }
                if self.downloading { if self.activeRegion() == region.id { self.stopDownload() } } else { self.resume(region, meta) }
            }
            go.titleLabel?.font = NativeUi.font(14, bold: true); go.accessibilityLabel = "Resume downloading \(region.name)"
            content.addArrangedSubview(padded(footer(info, go, region: region.id), top: 12))
        }
        content.addArrangedSubview(padded(buttons, top: 12))
        let panel = bottomPanel(nil, "Close \(region.name)", 0.4, { [weak self] in self?.closeBar() }, content, under: nameRow)
        // The detail key sits on the map, above the bar's top left: each detail and its share of the area.
        let total = max(1, counts.values.reduce(0, +))
        let key = NativeUi.column(spacing: 4)
        for d in counts.keys.sorted(by: >) {
            let line = NativeUi.row(spacing: 7); line.alignment = .center
            let dot = UIView(); dot.backgroundColor = OfflineUi.color(PaintedArea.COLORS[d]); dot.layer.cornerRadius = 5.5
            dot.widthAnchor.constraint(equalToConstant: 11).isActive = true; dot.heightAnchor.constraint(equalToConstant: 11).isActive = true
            let text = NSMutableAttributedString(string: PaintedArea.NAMES[d], attributes: [.font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: NativeUi.ink])
            // Its share of the area, where there is more than one (a lone "100%" read as the download's progress).
            if counts.count > 1 { text.append(NSAttributedString(string: " · \(max(1, Int((Double(counts[d]!) * 100 / Double(total)).rounded())))% of area", attributes: [.font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: NativeUi.muted])) }
            let label = UILabel(); label.attributedText = text
            line.addArrangedSubview(dot); line.addArrangedSubview(label)
            key.addArrangedSubview(line)
        }
        let card = UIView(); card.backgroundColor = NativeUi.paper.withAlphaComponent(0.94); card.layer.cornerRadius = 12
        card.layer.shadowColor = UIColor.black.cgColor; card.layer.shadowOpacity = 0.25; card.layer.shadowRadius = 3; card.layer.shadowOffset = CGSize(width: 0, height: 1)
        card.pin(key, top: 7, leading: 11, bottom: 7, trailing: 11)
        card.translatesAutoresizingMaskIntoConstraints = false
        root.insertSubview(card, belowSubview: panel)
        NSLayoutConstraint.activate([card.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 12), card.bottomAnchor.constraint(equalTo: panel.topAnchor, constant: -40)])
        mapKey = card
        bar = panel; reopen = { [weak self] in self?.viewRegion(region, meta) }; showProgress()
        loader.coverageOverride = true
        terrain.coverage(nil, nil)
        terrain.focus([Coordinate(b.west, b.south), Coordinate(b.east, b.north)], maximumZoom: 17, animate: true, glide: true)
        overlayWorker.async { [weak self] in
            let rect = (PaintedArea.COLORS[max(0, whole)] & 0xffffff) | UInt32(120) << 24
            let (out, bounds) = PaintedArea.raster(cells ?? [:], cx, cy, half, CacheCoverage.SIZE, 120,
                                                   under: cells == nil ? { mx, my in mx >= x0 && mx <= x1 && my >= y0 && my <= y1 ? rect : 0 } : nil)
            DispatchQueue.main.async {
                guard let self = self, self.bar === panel else { return }
                self.terrain.coverage(out, bounds)
            }
        }
    }
    /// Opens [region] on the Paint tab, its area painted at the detail it was saved at, to paint
    /// more, erase or change detail; Save changes replaces it. A rectangular region opens as its
    /// painted cells.
    private func editRegion(_ region: OfflineStore.Region, _ meta: OfflineStore.Metadata) {
        let cells = meta.cells.flatMap { PaintedArea.decode($0) } ?? rectangleCells(meta)
        if cells.isEmpty && meta.cells != nil { toast("This region cannot be edited.", long: false); return }
        closeBar()
        editing = Editing(id: region.id, name: region.name, base: MapSettings.Base(rawValue: meta.basemap) ?? .LINZ, overlays: meta.overlays, draft: area.snapshot())
        if let base = editing?.base { editing?.maps = PaintMaps.of(base, meta.topo ?? meta.overlays) }
        area.replace(cells); forgetLines(); topoTab = false; unchanged = meta.cells != nil ? paintState() : nil
        // A rectangle opens on the Region tab (Paint and Te Araroa a tab away), as it was made.
        if meta.cells == nil, var e = editing {
            e.rect = meta.bounds; e.zoomBefore = zoomChoice; e.labelsBefore = regionOverlays
            editing = e
            zoomChoice = zooms.firstIndex { $0 >= meta.zoom } ?? zooms.count - 1; regionOverlays = meta.overlays
            topoTab = true
        }
        // Painted along a track or route: opens in Line mode, its cards recolouring the line.
        if let line = meta.line.flatMap({ PaintedArea.decode($0) })?.keys.filter({ cells[$0] != nil }), !line.isEmpty {
            lineCells.formUnion(line); lineMode = true; erasing = false
            var tally: [Int: Int] = [:]; for k in line { tally[cells[k]!, default: 0] += 1 }
            lineDetail = tally.max { $0.value < $1.value }!.key
        }
        startRegion(); scheduleEstimate()
        terrain.focus([Coordinate(meta.bounds.west, meta.bounds.south), Coordinate(meta.bounds.east, meta.bounds.north)], maximumZoom: 17, animate: true, glide: true)
    }
    /// A rectangular region as painted cells, at the paint detail that keeps its zoom (zoom 16 becomes Maximum).
    private func rectangleCells(_ meta: OfflineStore.Metadata) -> [Int: Int] {
        let b = meta.bounds, grid = Double(PaintedArea.GRID)
        let detail = PaintedArea.DETAILS.firstIndex { $0 >= meta.zoom } ?? PaintedArea.DETAILS.count - 1
        let x0 = Int(floor((b.west + 180) / 360 * grid)), x1 = Int(floor((b.east + 180) / 360 * grid))
        let y0 = Int(floor(CameraMath.mercatorY(b.north) * grid)), y1 = Int(floor(CameraMath.mercatorY(b.south) * grid))
        if x1 < x0 || y1 < y0 || (x1 - x0 + 1) * (y1 - y0 + 1) > 400_000 { return [:] }
        var out: [Int: Int] = [:]
        for y in y0...y1 { for x in x0...x1 { out[PaintedArea.key(x, y)] = detail } }
        return out
    }
    /// Ends an edit without saving (or after Save changes started): the user's own painting returns.
    private func endEditing() {
        guard let e = editing else { return }
        editing = nil; unchanged = nil; paintMapBack()
        if e.rect != nil { zoomChoice = e.zoomBefore; regionOverlays = e.labelsBefore }
        area.replace(e.draft); forgetLines(); undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
        scheduleEstimate(); refreshOverlay(true)
    }
    private func renameRegion(_ region: OfflineStore.Region) {
        Popups.input("Rename region", region.name, max: 60) { [weak self] name in self?.loader.renameRegion(region.id, name) { self?.refreshRegions() } }
    }
    private static let NAME_FIELD = 6001
    /// A small overview: the region's imagery (from its own saved tiles) with the
    /// painted cells or the region's outline on top.
    private func thumbnail(_ id: String, _ meta: OfflineStore.Metadata, _ show: @escaping (UIImage) -> Void) {
        mapThumbnail(id, meta.bounds, MapSettings.Base(rawValue: meta.basemap) ?? .LINZ, meta.zoom, meta.cells.flatMap { PaintedArea.decode($0) }, show)
    }
    /// The thumbnail of a region or draft: the map's imagery over [b] (memory, disk, saved
    /// regions or network) with [cells] shaded on top, or the whole bounds when there are none.
    private func mapThumbnail(_ id: String, _ b: GeoBounds, _ base: MapSettings.Base, _ zoom: Int, _ cells: [Int: Int]?, _ show: @escaping (UIImage) -> Void) {
        if let cached = thumbCache[id] { show(cached); return }
        let loader = self.loader
        thumbs.async { [weak self] in
            let padX = (b.east - b.west) * 0.08, padY = (b.north - b.south) * 0.08
            let area = GeoBounds(max(165, b.west - padX), max(-49, b.south - padY), min(180, b.east + padX), min(-33, b.north + padY))
            guard let plan = try? PrintPlan.plan(area, 160 / PrintPlan.DPI * 72, min(loader.printMaxZoom(base), zoom), maxTiles: 6, maxPixels: 40_000),
                  let map = PrintRender.render(plan, { z, x, y in loader.printTile(base, z, x, y) }, [], 0, { _, _ in true }) else { return }
            func px(_ mx: Double) -> CGFloat { CGFloat((mx - plan.x0) / (plan.x1 - plan.x0) * Double(plan.width)) }
            func py(_ my: Double) -> CGFloat { CGFloat((my - plan.y0) / (plan.y1 - plan.y0) * Double(plan.height)) }
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            let image = UIGraphicsImageRenderer(size: CGSize(width: plan.width, height: plan.height), format: format).image { ctx in
                UIImage(cgImage: map).draw(in: CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
                let c = ctx.cgContext
                if let cells = cells {
                    let n = Double(PaintedArea.GRID)
                    for (k, d) in cells where d >= 0 {
                        let x = Double(k & 0xffff) / n, y = Double(k >> 16) / n
                        let rgb = PaintedArea.COLORS[d]
                        c.setFillColor(UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: CGFloat(0x88) / 255).cgColor)
                        c.fill(CGRect(x: px(x), y: py(y), width: max(px(x + 1 / n) - px(x), 1), height: max(py(y + 1 / n) - py(y), 1)))
                    }
                } else {
                    // A whole region: its area shaded in the detail colour it was saved at, as painted ones are.
                    let rgb = PaintedArea.COLORS[max(0, PaintedArea.detailForZoom(zoom))]
                    c.setFillColor(UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: CGFloat(0x88) / 255).cgColor)
                    let x0 = px((b.west + 180) / 360), y0 = py(CameraMath.mercatorY(b.north)), x1 = px((b.east + 180) / 360), y1 = py(CameraMath.mercatorY(b.south))
                    c.fill(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.thumbCache[id] = image; self.thumbOrder.removeAll { $0 == id }; self.thumbOrder.append(id)
                while self.thumbOrder.count > 24 { self.thumbCache[self.thumbOrder.removeFirst()] = nil }
                show(image)
            }
        }
    }
    private func resume(_ region: OfflineStore.Region, _ meta: OfflineStore.Metadata) {
        let base = MapSettings.Base(rawValue: meta.basemap) ?? .LINZ
        let cells = meta.cells.flatMap { PaintedArea.decode($0) }
        if meta.cells != nil && cells == nil { toast("This region can't be resumed."); return }
        downloading = true; downloadTitle = region.name; progressText = "Preparing…"; currentReplaces = meta.replaces; showProgress()
        // The region's own choices, not the panel's current ones.
        do {
            try loader.downloadRegion(region.name, meta.bounds, meta.zoom, base: base, includeTopo: meta.topo ?? meta.overlays, resume: region.id, painted: cells, replaces: meta.replaces,
                                      also: meta.also.compactMap { MapSettings.Base(rawValue: $0) }, labels: meta.topo != nil ? meta.overlays : nil,
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress() }) { [weak self] in self?.downloadDone() }
        } catch { downloading = false; currentReplaces = nil; showProgress(); toast("\(error)"); return }
        refreshRegions()
        toast("Resuming \(region.name)", long: false)
    }
    /// A download started elsewhere (a Te Araroa section's): painted [cells] with
    /// [extra] walker data and [profiles]. False when one is already running.
    func startCorridor(_ title: String, _ cells: [Int: Int], _ base: MapSettings.Base, _ extra: @escaping ((String) -> Data?) -> Void, _ profiles: [[Coordinate]],
                       _ progress: @escaping (String) -> Void, _ done: @escaping () -> Void) throws -> Bool {
        if downloading { return false }
        guard let bounds = PaintedArea.boundsOf(cells), let top = cells.values.max() else { return false }
        downloading = true; downloadTitle = title; progressText = "Preparing…"; showProgress(); progress(progressText)
        do {
            try loader.downloadRegion(title, bounds, PaintedArea.DETAILS[top], base: base, includeTopo: true, painted: cells, extra: extra, profiles: profiles,
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress(); progress(p) }) { [weak self] in self?.downloadDone(); done() }
        } catch { downloading = false; showProgress(); throw error }
        return true
    }
    /// A download just finished: "Download complete" in the footer for a few seconds (and a message).
    private var completeUntil = Date.distantPast, completeTitle = ""
    /// Stop turned back into Download a moment ago: a tap meant for Stop starts nothing.
    private var finishedAt = Date.distantPast
    private var justFinished: Bool { Date().timeIntervalSince(finishedAt) < 1.2 }
    private func downloadDone() {
        let outcome = loader.lastDownloadOutcome, id = loader.downloadRegionId, original = currentReplaces
        let next = afterStop, discard = discardStopped
        afterStop = nil; discardStopped = false; currentReplaces = nil
        if next == nil { finishedAt = Date() }
        if outcome != "Ready" && next == nil {
            // Stopped or failed: its own page (percent and Resume), not the page it was started from.
            // A discarded edit goes, and the region it was an edit of shows (unchanged).
            let show: (String?) -> Void = { [weak self] target in
                guard let self = self, let target = target, self.bar != nil, !self.taBarOpen, self.editing == nil else { return }
                self.loader.regions { [weak self] rows in
                    guard let self = self, !self.downloading, self.bar != nil, !self.taBarOpen, self.editing == nil else { return }
                    if let r = rows.first(where: { $0.id == target }), let m = r.metadata { self.viewRegion(r, m) }
                }
            }
            if discard, let id = id {
                thumbCache[id] = nil
                loader.removeRegion(id) { [weak self] in
                    guard let self = self else { return }
                    self.refreshRegions(); self.loader.storedCoverage { [weak self] c in self?.stored = c; self?.refreshOverlay(true) }
                    show(original); self.toast("Changes discarded", long: false)
                }
            } else { show(id) }
        }
        if outcome == "full" { toast("The phone's storage is full. Free some space, then resume \(downloadTitle).") }
        if outcome == "Ready", let id = id {
            loader.regions { [weak self] rows in
                guard let self = self, let m = rows.first(where: { $0.id == id })?.metadata else { return }
                Weather.saveRegion(self.loader, id, m) { [weak self] in self?.refreshRegions() }
            }
        }
        if outcome == "Ready" {
            completeTitle = downloadTitle.isBlank ? "Map" : downloadTitle; completeUntil = Date().addingTimeInterval(4)
            toast("\(completeTitle) downloaded", long: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in self?.showProgress() }
            // A second later, the new region's own page (while the offline pages are still open
            // and no further part has started).
            let title = downloadTitle
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self = self, !self.downloading, self.bar != nil, self.editing == nil else { return }
                self.loader.regions { [weak self] rows in
                    guard let self = self, !self.downloading, self.bar != nil, self.editing == nil else { return }
                    let byId = rows.first(where: { $0.id == id && $0.status == "Ready" && $0.metadata != nil })
                    if let r = byId ?? rows.filter({ $0.name == title && $0.status == "Ready" && $0.metadata != nil }).max(by: { ($0.metadata?.saved ?? 0) < ($1.metadata?.saved ?? 0) }), let m = r.metadata { self.viewRegion(r, m) }
                }
            }
        }
        downloading = false; progressText = ""; showProgress(); updatePaintInfo(); refreshRegions()
        loader.storedCoverage { [weak self] c in self?.stored = c; self?.refreshOverlay(true) }
        // Save changes was waiting for that download to stop: the edit starts now.
        if let next = next, editing != nil { next() }
    }
    /// The region the running download replaces when complete (an edit), or nil.
    private var currentReplaces: String?
    /// Runs once the running download has stopped (an edit's Save changes waiting for it).
    private var afterStop: (() -> Void)?
    /// The stopped edit's copy is to be deleted (Discard).
    private var discardStopped = false
    /// The Region tab's Save changes (run again once the running download has stopped).
    private var regionSave: (() -> Void)?
    /// Stop: an edit's download asks whether to keep what it has (to resume later) or discard it.
    private func stopDownload() {
        if !downloading { return }
        if currentReplaces == nil { loader.cancelDownload(); return }
        let name = TileLoader.stripUnsaved(downloadTitle)
        _ = Popups.dialog("Stop saving changes?", message: "\(name) stays as it was before the edit. Keep the changes downloaded so far to resume later, or discard them.", buttons: [
            Popups.Button("Continue"),
            Popups.Button("Discard", .danger) { [weak self] in guard let self = self, self.downloading else { return }; self.discardStopped = true; self.loader.cancelDownload() },
            Popups.Button("Keep", .primary) { [weak self] in guard let self = self, self.downloading else { return }; self.loader.cancelDownload() }])
    }
    /// Save changes while another download runs: that one stops (kept to resume), then [save] runs.
    private func saveAfterStop(_ save: @escaping () -> Void) {
        let other = downloadTitle.isBlank ? "The download" : downloadTitle
        _ = Popups.dialog("Stop the current download?", message: "\(other) stops and is kept to resume later. Then the changes to \(editing?.name ?? "this region") download.", buttons: [
            Popups.Button("Cancel"),
            Popups.Button("Stop and save", .primary) { [weak self] in guard let self = self else { return }; if self.downloading { self.afterStop = save; self.loader.cancelDownload() } else { self.finishedAt = .distantPast; save() } }])
    }
    /// The running download's own page (the offline pages when it has not begun yet).
    private func openActive() {
        guard let id = loader.downloadRegionId else { startRegion(); return }
        loader.regions { [weak self] rows in
            guard let self = self else { return }
            if let r = rows.first(where: { $0.id == id }), let m = r.metadata { self.viewRegion(r, m) } else { self.startRegion() }
        }
    }
    /// The saved region being downloaded now (nil when none, or not yet begun).
    private func activeRegion() -> String? { downloading ? loader.downloadRegionId : nil }

    // ---- Paint tab ----
    private let area = PaintedArea()
    private var brush = 2
    private var erasing = false
    /// Cells painted along tracks and routes, which the cards recolour in Line mode; a
    /// brush stroke over one makes it the brush's, so the line keeps what was added.
    private var lineCells = Set<Int>()
    private var lineMode = false
    private var lineDetail = 1
    private weak var lineToggle: SegmentBox?
    private func forgetLines() { lineCells.removeAll(); lineMode = false }
    /// A brush over a track's line only raises its detail: a lower (or the same) detail leaves the line as it is.
    private func protectLines() {
        area.keep = { [weak self] key, detail, current in
            guard let self = self else { return false }
            return detail <= current && self.lineCells.contains(key)
        }
    }
    /// Paints along [points] at the line detail (or erases along it) and starts Line mode.
    private func addLine(_ points: [Coordinate], _ erase: Bool) {
        let keys = PaintedArea.corridorKeys(points, OfflineUi.ROUTE_HALF_WIDTH)
        // A new line starts at Standard detail (its cards then recolour it).
        if !erase && lineCells.isEmpty { lineDetail = 1 }
        area.corridor(points, OfflineUi.ROUTE_HALF_WIDTH, erase ? -1 : lineDetail)
        if erase { lineCells.subtract(keys) } else { lineCells.formUnion(keys); lineMode = true; erasing = false }
        showBrush(); areaChanged(true)
    }
    private var stored: CacheCoverage?
    private var info: UILabel?
    private var undoButton: UIButton?
    private var swatches: [UIControl] = []
    private var eraseChip: UIButton?
    private var cursor: BrushCursor?
    private let brushPt = 26.0
    private var paintTabOn = false
    private var nameField: UITextField?
    private var paintDownload: UIButton?
    private var paintControls: UIView?
    private var routesPane: UIStackView?
    private func makePaintPane() -> UIStackView {
        let pane = NativeUi.column()
        // The paint controls, and in their place while choosing one, the routes to paint along.
        let controls = NativeUi.column(); paintControls = controls
        let routesTab = NativeUi.column(); routesTab.isHidden = true; routesPane = routesTab
        // A card per detail colour (the brush), under the maps saved.
        let cards = NativeUi.row(spacing: 6); cards.alignment = .fill; cards.distribution = .fillEqually
        swatches = PaintedArea.NAMES.indices.map { i in
            detailCard(i) { [weak self] in
                guard let self = self else { return }
                if self.lineMode && !self.lineCells.isEmpty {
                    self.lineDetail = i
                    self.area.recolor(self.lineCells.filter { self.area.detailAt($0) >= 0 }, i); self.areaChanged(true); self.showBrush()
                } else { self.brush = i; self.erasing = false; self.prefs.set(i, forKey: "brush"); self.showBrush() }
            }
        }
        for v in swatches { cards.addArrangedSubview(v) }
        // Line | Brush, once a track or route is painted: Line recolours the whole line.
        // Small, and centred between the tabs above and the cards below (equal space each side).
        let heading = NativeUi.row(spacing: 8)
        let mapsRow = TapRow { [weak self] in
            guard let self = self else { return }
            let now = self.paintMaps()
            self.checklist("Maps to download", ["LINZ aerial", "NZ Topo"], ["Photos of the ground, with 3D and labels", "The Topo50 map, smallest to save"],
                           PaintMaps.ALL.map { now.contains($0) }) { [weak self] ticked in
                let chosen = PaintMaps.ALL.indices.filter { ticked[$0] }.map { PaintMaps.ALL[$0] }
                if !chosen.isEmpty { self?.pickPaintMaps(chosen) }
            }
        }
        mapsRow.isAccessibilityElement = true; mapsRow.accessibilityTraits = .button; mapsRow.accessibilityLabel = "Maps to download"
        let mapsTitle = NativeUi.text("Maps", 14.5), mapsValue = NativeUi.text("", 14, color: NativeUi.muted), mapsArrow = NativeUi.text("›", 18, color: NativeUi.hint)
        paintMapsValue = mapsValue; paintMapsRow = mapsRow
        for l in [mapsTitle, mapsValue, mapsArrow] { l.numberOfLines = 1; l.setContentHuggingPriority(.required, for: .horizontal) }
        mapsValue.lineBreakMode = .byTruncatingTail; mapsValue.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let mapsLine = NativeUi.row(spacing: 7); mapsLine.isUserInteractionEnabled = false
        mapsLine.addArrangedSubview(mapsTitle); mapsLine.setCustomSpacing(11, after: mapsTitle); mapsLine.addArrangedSubview(mapsValue); mapsLine.addArrangedSubview(mapsArrow)
        mapsRow.pin(mapsLine, leading: 0)
        mapsLine.centerYAnchor.constraint(equalTo: mapsRow.centerYAnchor).isActive = true
        mapsLine.trailingAnchor.constraint(lessThanOrEqualTo: mapsRow.trailingAnchor).isActive = true
        mapsRow.heightAnchor.constraint(equalToConstant: 34).isActive = true
        mapsRow.setContentHuggingPriority(.defaultLow, for: .horizontal)
        heading.addArrangedSubview(mapsRow)
        let toggle = segmented(["Line", "Brush"], { [weak self] in self?.lineMode == true ? 0 : 1 }, height: 22, size: 12) { [weak self] i in
            guard let self = self else { return }
            self.lineMode = i == 0; if self.lineMode { self.erasing = false }; self.showBrush()
        }
        toggle.widthAnchor.constraint(equalToConstant: 118).isActive = true; lineToggle = toggle
        heading.addArrangedSubview(toggle)
        let headingWrap = UIView(); headingWrap.pin(heading, top: -4, leading: 0, bottom: 0, trailing: 0) // no taller than the small heading that was here
        controls.addArrangedSubview(headingWrap); controls.addArrangedSubview(cards)
        // Tools: Undo, the eraser (on or off), Clear, and painting along a route.
        let undo = smallButton("Undo", height: 40) { [weak self] in
            guard let self = self, self.area.undo() else { return }
            self.lineCells = self.lineCells.filter { self.area.detailAt($0) >= 0 }; self.showBrush(); self.areaChanged(true)
        }
        undoButton = undo
        let erase = smallButton("Erase", height: 40) { [weak self] in guard let self = self else { return }; self.erasing.toggle(); if self.erasing { self.lineMode = false }; self.showBrush() }
        erase.accessibilityLabel = "Eraser"; eraseChip = erase
        let clear = smallButton("Clear", height: 40) { [weak self] in
            guard let self = self, !self.area.isEmpty() else { return }
            self.confirm("Clear the painted area?", "Clear", destructive: true) { self.area.clear(); self.showBrush(); self.areaChanged(true) }
        }
        let route = smallButton("Route…", height: 40) { [weak self] in self?.paintRoute() }
        route.accessibilityLabel = "Paint along a route"
        for b in [undo, erase, clear, route] { b.titleLabel?.font = NativeUi.buttonFont(13); b.contentEdgeInsets = .zero }
        // A drawn undo arrow at icon size beside the word, both centred.
        undo.setImage(UIImage(systemName: "arrow.uturn.backward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        undo.tintColor = NativeUi.ink; undo.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: -5); undo.accessibilityLabel = "Undo"
        let tools = NativeUi.row(spacing: 6); tools.alignment = .fill
        tools.addArrangedSubview(undo); tools.addArrangedSubview(erase); tools.addArrangedSubview(clear); tools.addArrangedSubview(route)
        erase.widthAnchor.constraint(equalTo: undo.widthAnchor).isActive = true; clear.widthAnchor.constraint(equalTo: undo.widthAnchor).isActive = true
        // Four columns, as the detail cards above.
        route.widthAnchor.constraint(equalTo: undo.widthAnchor).isActive = true
        let toolsWrap = UIView(); toolsWrap.pin(tools, top: 6, leading: 0, bottom: 0, trailing: 0); controls.addArrangedSubview(toolsWrap)
        let name = field("Name (optional)", editing?.name ?? regionName, height: 40); nameField = name
        let nameWrap = UIView(); nameWrap.pin(name, top: 0, leading: 0, bottom: 0, trailing: 0); controls.addArrangedSubview(nameWrap)
        // The size and Download, at the bottom.
        let line = NativeUi.text("", 12.5); line.numberOfLines = 3; info = line
        onTap(line) { [weak self, weak line] in
            guard let self = self, let l = line else { return }
            let maps = self.paintMaps(), base = self.paintBase(maps)
            var items = [base == .TOPO ? "NZ Topo50 at each colour’s detail" : "\(self.photoName(base)) photos at each colour’s detail"]
            if base != .TOPO && maps.contains(.TOPO) { items.append("NZ Topo50") }
            items.append("DOC tracks you can tap, with their profiles")
            if base == .TOPO { items.append("No photos or 3D: tick LINZ aerial in Maps for those") } else {
                if self.paintLabels { items.append("Labels and huts") }
                items.append("Elevation for 3D and profiles")
            }
            self.infoCard(l, "Saved with the painted area", items)
        }
        line.setContentHuggingPriority(.defaultLow, for: .horizontal); line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let download = smallButton(editing != nil ? "Save changes" : "Download", primary: true, height: 46) { [weak self] in self?.downloadPainted(name.text ?? "") }
        download.titleLabel?.font = NativeUi.font(14, bold: true); paintDownload = download
        // Save draft beside Download: what is painted kept to finish later (not while a saved
        // region is being edited: Save changes is its save).
        var extra: [(UIView, CGFloat)] = []
        if editing == nil {
            let save = smallButton("Save draft", height: 46) { [weak self] in self?.saveDraft(self?.nameField?.text ?? "") }
            save.titleLabel?.font = NativeUi.buttonFont(13); extra = [(save, 96)]
        }
        let footerWrap = UIView(); footerWrap.pin(footer(line, download, extra), top: 2, leading: 0, bottom: 0, trailing: 0); controls.addArrangedSubview(footerWrap)
        pane.addArrangedSubview(controls); pane.addArrangedSubview(routesTab)
        showBrush(); updatePaintInfo(); refreshPaintMaps()
        return pane
    }
    private func showBrush() {
        if lineCells.isEmpty { lineMode = false }
        for (i, v) in swatches.enumerated() { styleCard(v, lineMode ? i == lineDetail : !erasing && i == brush, brush: !lineMode) }
        lineToggle?.isHidden = lineCells.isEmpty; lineToggle?.restyle()
        eraseChip?.backgroundColor = erasing ? NativeUi.ink : NativeUi.surface
        eraseChip?.setTitleColor(erasing ? NativeUi.onInk : NativeUi.ink, for: .normal)
        eraseChip?.accessibilityTraits = erasing ? [.button, .selected] : .button
        cursor?.color = erasing ? .white : OfflineUi.color(PaintedArea.COLORS[brush])
    }
    static func color(_ argb: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat(argb >> 16 & 255) / 255, green: CGFloat(argb >> 8 & 255) / 255, blue: CGFloat(argb & 255) / 255, alpha: alpha)
    }
    private func startPainting() {
        // The map shows one of those being saved (the Region tab may have changed it).
        if editing != nil || paintChoice != nil { let maps = paintMaps(); showPaintMap(PaintMaps.show(loader.settings.base, maps, maps)) }
        // "Hold, then drag to paint" only for a fresh painting, never over a download.
        if area.isEmpty() && !downloading { paintHint() }
        if cursor == nil { let c = BrushCursor(); cursor = c; addOverMap(c); showBrush() }
        paintTabOn = true
        terrain.paintTouch = { [weak self] phase, x, y in self?.paintTouch(phase, x, y) }
        refreshOverlay(true)
    }
    private func stopPainting() {
        paintTabOn = false; terrain.paintTouch = nil
        paintHintHide?.cancel(); paintHintView?.removeFromSuperview(); paintHintView = nil
        if strokeActive { area.end(); strokeActive = false; areaChanged(true) }
        cursor?.removeFromSuperview(); cursor = nil
        terrain.coverage(nil, nil); overlayArea = nil
    }
    // Strokes: each ground point is picked from the drawn map as the finger moves.
    private var strokeActive = false
    private var lastPick = (0.0, 0.0)
    private var lastGround: (Double, Double)?
    private func paintTouch(_ phase: Int, _ x: Double, _ y: Double) {
        let scale = terrain.pixelScaleValue
        let point = CGPoint(x: x / scale, y: y / scale)
        switch phase {
        case TerrainView.PAINT_START:
            if paintHintView != nil { paintHintHide?.perform() }
            if lineMode { lineMode = false; showBrush(); toast((erasing ? "Erasing" : "Painting \(PaintedArea.NAMES[brush])") + " over the line", long: false) }
            if strokeActive { area.end() }
            area.begin(); strokeActive = true; lastGround = nil
            cursor?.show(point, CGFloat(brushPt)); pick(x, y)
        case TerrainView.PAINT_MOVE:
            cursor?.show(point, CGFloat(brushPt))
            if hypot(x - lastPick.0, y - lastPick.1) >= 6 * scale { pick(x, y) }
        case TerrainView.PAINT_END:
            cursor?.hide(); pick(x, y); closeStroke()
        default:
            cursor?.hide(); closeStroke()
        }
    }
    private func pick(_ x: Double, _ y: Double) {
        lastPick = (x, y)
        guard strokeActive, let hit = terrain.pick(x, y) else { return }
        // Fixed on screen: the brush covers more ground when zoomed out.
        let radius = brushPt / (512.0 * pow(2.0, terrain.pose.zoom))
        let mx = (hit.0 + 180) / 360, my = CameraMath.mercatorY(hit.1), detail = erasing ? -1 : brush
        if let last = lastGround { area.line(last.0, last.1, mx, my, radius, detail) } else { area.dab(mx, my, radius, detail) }
        lastGround = (mx, my); areaChanged(false)
    }
    private func closeStroke() {
        if !strokeActive { return }
        if !lineCells.isEmpty { lineCells.subtract(area.openKeys()) }
        area.end(); strokeActive = false; lastGround = nil; areaChanged(true)
    }
    /// [settled]: a stroke ended; save the draft and re-estimate.
    private func areaChanged(_ settled: Bool) {
        refreshOverlay(true); undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
        if settled { scheduleEstimate(); saveDraft() }
    }
    private var draftWork: DispatchWorkItem?
    /// The painting is not kept between visits (see init).
    private func saveDraft() {}
    // Live estimate, off the main thread.
    private let estimator = DispatchQueue(label: "RazorbackPaintEstimate", qos: .userInitiated)
    private var estimate: TileLoader.RegionEstimate?
    private var estimateTiles = 0
    private var estimateRevision: Int64 = -1
    private func scheduleEstimate() {
        let loader = self.loader
        let revision = area.revision, cells = area.snapshot(), maps = paintMaps(), labels = paintLabels
        estimator.async { [weak self] in
            let tiles = PaintedArea.tilesOf(cells)
            let e = tiles.count <= TileLoader.MAX_PAINTED_TILES ? loader.estimate(tiles, maps, labels) : nil
            DispatchQueue.main.async {
                guard let self = self, self.area.revision == revision else { return }
                self.estimate = e; self.estimateTiles = tiles.count; self.estimateRevision = revision; self.updatePaintInfo()
            }
        }
    }
    private func updatePaintInfo() {
        guard let line = info else { return }
        line.textColor = NativeUi.ink
        if area.isEmpty() { line.textColor = NativeUi.muted; line.attributedText = withDot(NSMutableAttributedString(string: "Hold, then drag to paint", attributes: [.font: NativeUi.font(12.5), .foregroundColor: NativeUi.muted]), 12.5) }
        else if estimateRevision != area.revision && estimate == nil { plain(line, "Working out the size…") }
        else if estimateTiles > TileLoader.MAX_PAINTED_TILES { line.textColor = NativeUi.orange; plain(line, "Too large: paint a smaller area or a lower detail") }
        else if let e = estimate { twoLines(line, String(format: "About %.0f MB", e.mib), "\(TileLoader.grouped(e.files)) files") }
        else { plain(line, "") }
        undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
        // While a download runs the button is Stop, always usable.
        let ok = downloading || !area.isEmpty() && estimateTiles <= TileLoader.MAX_PAINTED_TILES
        paintDownload?.isEnabled = ok; paintDownload?.alpha = ok ? 1 : 0.45
    }
    private func downloadPainted(_ name: String) {
        root.endEditing(true)
        // Editing while another download runs: Save changes stops that one first (it is kept to resume).
        if downloading { if editing != nil && editing?.id != activeRegion() { saveAfterStop { [weak self] in self?.downloadPainted(name) } } else { stopDownload() }; return }
        if justFinished { return }
        let cells = area.snapshot()
        guard let bounds = PaintedArea.boundsOf(cells), let top = cells.values.max() else { toast("Paint the area you want first.", long: false); return }
        let edit = editing, maps = paintMaps(), base = paintBase(maps)
        if edit == nil { regionName = name }
        let f = DateFormatter(); f.dateFormat = "d MMM"
        let title = name.isBlank ? (edit?.name ?? "Painted area " + f.string(from: Date())) : name
        do {
            downloading = true; downloadTitle = title; progressText = "Preparing…"; currentReplaces = edit?.id; showProgress()
            try loader.downloadRegion(title, bounds, PaintedArea.DETAILS[top], base: base, includeTopo: maps.contains(.TOPO), painted: cells,
                                      replaces: edit?.id, labels: base == .TOPO ? nil : paintLabels, line: lineCells.filter { cells[$0] != nil },
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress() }) { [weak self] in self?.downloadDone() }
            if let edit = edit {
                // The edit is saving: back to the painting the user had before it.
                endEditing(); if bar != nil { startRegion() }
                toast("Saving changes to \(edit.name)", long: false)
            } else {
                // The painting is now a saved region: clear it (Undo brings it back), and the
                // draft it came from is done with.
                if let id = draftId { storeDrafts(drafts().filter { $0.id != id }); draftId = nil; refreshRegions() }
                area.clear(); forgetLines(); showBrush(); areaChanged(true)
            }
        } catch {
            downloading = false; currentReplaces = nil; showProgress()
            info?.textColor = NativeUi.orange; info?.text = "\(error)"
        }
    }
    /// The offline page's Paint tab, painted along a track at the line detail and named after it.
    func paintTrack(_ line: [Coordinate], _ title: String) {
        if line.count < 2 { return }
        // A track's download is its own: what was painted before (a draft left on the Paint
        // tab, or a saved region being edited) is not added to it.
        endEditing()
        topoTab = false; startRegion()
        if !area.isEmpty() { area.clear(); forgetLines() }
        addLine(line, false)
        nameField?.text = title; regionName = title
        terrain.focus(line, maximumZoom: 15, animate: true)
    }
    /// Paint along a route: the paint controls give way to a tab of the routes, each with
    /// its preview (as in the sidebar); choosing one paints (or erases) along it.
    private func paintRoute() {
        guard let controller = routes, let pane = routesPane else { return }
        let state = controller.state
        let open = state.points.count >= 2 ? state : nil
        let records = state.records
        if open == nil && records.isEmpty { toast("No routes yet. Draw or import a route first."); return }
        let back: () -> Void = { [weak self, weak pane] in pane?.isHidden = true; pane?.arrangedSubviews.forEach { $0.removeFromSuperview() }; self?.paintControls?.isHidden = false }
        let along: ([Coordinate], String) -> Void = { [weak self] points, label in
            guard let self = self else { return }
            back()
            self.addLine(points, self.erasing)
            self.toast((self.erasing ? "Erased along " : "Painted along ") + label, long: false)
            if !points.isEmpty { self.terrain.focus(points, maximumZoom: 15, animate: true, glide: true) }
        }
        pane.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let heading = NativeUi.row(spacing: 10)
        // The same back arrow as every bar's.
        let arrow = ActionButton(type: .custom); NativeUi.back(arrow, "", to: "Paint"); arrow.action = back
        arrow.contentEdgeInsets = UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 6)
        arrow.heightAnchor.constraint(equalToConstant: 40).isActive = true
        heading.addArrangedSubview(arrow)
        heading.addArrangedSubview(NativeUi.text(erasing ? "Erase along a route" : "Paint along a route", 16, bold: true))
        heading.addArrangedSubview(UIView())
        pane.addArrangedSubview(heading)
        pane.addArrangedSubview(label(erasing ? "Eraser" : "Line detail: \(PaintedArea.NAMES[lineDetail])"))
        let list = NativeUi.column()
        func km(_ m: Double) -> String { m >= 10_000 ? String(format: "%.0f km", m / 1000) : String(format: "%.1f km", m / 1000) }
        func row(_ name: String, _ detail: String, _ choose: @escaping () -> Void) -> (([Coordinate]) -> Void) {
            var points: [Coordinate] = []
            let thumb = DrawnView { c, b in OfflineUi.drawRoute(points, c, b) }
            thumb.backgroundColor = NativeUi.chip; thumb.layer.cornerRadius = 8; thumb.clipsToBounds = true; thumb.isUserInteractionEnabled = false
            thumb.widthAnchor.constraint(equalToConstant: 54).isActive = true; thumb.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let text = NativeUi.column()
            let n = NativeUi.text(name, 13.5, bold: true); n.numberOfLines = 2; text.addArrangedSubview(n)
            if !detail.isEmpty { text.addArrangedSubview(NativeUi.text(detail, 11.5, color: NativeUi.detail)) }
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let action = NativeUi.text(erasing ? "Erase" : "Paint", 13, color: NativeUi.link, bold: true)
            let stack = NativeUi.row(spacing: 12); stack.isUserInteractionEnabled = false
            stack.addArrangedSubview(thumb); stack.addArrangedSubview(text); stack.addArrangedSubview(action)
            let r = TapRow(choose); r.pin(stack, top: 6, leading: 0, bottom: 6, trailing: 4)
            r.isAccessibilityElement = true; r.accessibilityLabel = "\(erasing ? "Erase" : "Paint") along \(name)"
            list.addArrangedSubview(r)
            return { p in points = p; thumb.setNeedsDisplay() }
        }
        if let o = open { let show = row("Open route · \(o.name)", "") { along(o.points, o.name) }; show(o.points) }
        for r in records where r.id != open?.id {
            var loaded: [Coordinate]?
            let show = row(r.name, "\(km(r.lengthMeters)) · opened \(NativeUi.ago(r.updatedMillis))") { [weak self] in
                if let pts = loaded { along(pts, r.name) }
                else { controller.loadOther(r.id) { route in if let route = route { along(route.points, route.summary.name) } else { self?.toast("Could not open that route.", long: false) } } }
            }
            controller.loadOther(r.id) { route in if let route = route { loaded = route.points; show(route.points) } }
        }
        let scroll = UIScrollView(); scroll.pin(list, top: 0, leading: 0, bottom: 0, trailing: 0)
        list.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(280, 62 * CGFloat(list.arrangedSubviews.count) + 8)).isActive = true
        pane.addArrangedSubview(scroll)
        paintControls?.isHidden = true; pane.isHidden = false
    }
    /// A route's shape in a small preview (as the sidebar's).
    static func drawRoute(_ points: [Coordinate], _ c: CGContext, _ b: CGRect) {
        guard points.count >= 2 else { return }
        let r = Double.pi / 180
        let west = points.map { $0.longitude }.min()!, east = points.map { $0.longitude }.max()!
        let ys = points.map { asinh(tan($0.latitude * r)) }; let south = ys.min()!, north = ys.max()!
        let scale = min(Double(max(1, b.width - 12)) / max(1e-10, (east - west) * r), Double(max(1, b.height - 12)) / max(1e-10, north - south))
        let path = UIBezierPath()
        for (i, p) in points.enumerated() {
            let pt = CGPoint(x: Double(b.width) / 2 + (p.longitude - (west + east) / 2) * r * scale, y: Double(b.height) / 2 - (ys[i] - (north + south) / 2) * scale)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        c.setStrokeColor(NativeUi.orange.cgColor); c.setLineWidth(2); c.setLineJoin(.round); c.setLineCap(.round)
        c.addPath(path.cgPath); c.strokePath()
    }
    // Terrain tint: painted cells in their colour, stored areas faintly.
    private let overlayWorker = DispatchQueue(label: "RazorbackPaintOverlay", qos: .userInitiated)
    private var overlayArea: (Double, Double, Double)?
    private var overlayRevision: Int64 = -1
    private var overlayBusy = false, overlayAgain = false
    private func refreshOverlay(_ force: Bool) {
        if !paintTabOn { return }
        let pose = terrain.pose
        let cx = (pose.longitude + 180) / 360, cy = CameraMath.mercatorY(pose.latitude), half = 4.0 / pow(2.0, pose.zoom)
        let moved = overlayArea.map { a in abs(a.0 - cx) > a.2 / 4 || abs(a.1 - cy) > a.2 / 4 || abs(log2(a.2 / half)) >= 0.5 } ?? true
        if !force && !moved && overlayRevision == area.revision { return }
        if overlayBusy { overlayAgain = true; return }
        overlayBusy = true
        let revision = area.revision, cells = area.snapshot()
        overlayWorker.async { [weak self] in
            // Only the painting, crisp-edged (as a region's overview shades it): no soft wash of what is already saved under it.
            let (out, bounds) = PaintedArea.raster(cells, cx, cy, half, CacheCoverage.SIZE, 150)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.overlayBusy = false
                if self.paintTabOn {
                    self.terrain.coverage(out, bounds)
                    self.overlayArea = (cx, cy, half); self.overlayRevision = revision
                }
                if self.overlayAgain { self.overlayAgain = false; self.refreshOverlay(true) }
            }
        }
    }

    // ---- Region tab: a page-shaped (or custom) frame for regions and Save as PDF ----
    private var frame: RegionFrameView?
    private var pageSize = "A4"
    private var landscape = false
    private var refreshTopoInfo: () -> Void = {}
    private let zooms = [13, 14, 15, 16, 17]
    private let zoomNames = ["Overview", "Standard", "Detailed", "Very detailed", "Maximum"]
    // Esri's satellite map is no longer offered (Esri fills LINZ's gaps within LINZ aerial).
    private let regionBases: [MapSettings.Base] = [.LINZ, .TOPO]
    private var zoomChoice = 2, regionOverlays = true
    /// PDF quality High (the default): NZ Topo lossless at its tiles' own size; Standard: smaller JPEG files.
    private var pdfHigh: Bool { prefs.object(forKey: "pdfHigh") as? Bool ?? true }
    /// The maps a region download saves (in the order aerial, satellite, Topo); the map's own layer at first.
    private func regionMaps() -> [MapSettings.Base] {
        if let e = editing, e.rect != nil { return e.maps }
        let saved = (prefs.string(forKey: "regionMaps") ?? "").components(separatedBy: ",").compactMap { MapSettings.Base(rawValue: $0) }
        let maps = regionBases.filter { saved.contains($0) }
        return maps.isEmpty ? [loader.settings.base] : maps
    }
    private static let CUSTOM = "Custom"
    /// Half the width of a corridor painted along a route.
    static let ROUTE_HALF_WIDTH = 500.0
    private var pageNames: [String] { PageFrame.PAPER.map { $0.0 } + [OfflineUi.CUSTOM] }
    private func openTopo(_ pane: UIStackView) {
        pane.arrangedSubviews.forEach { $0.removeFromSuperview() }
        loader.mapSettings.flat(true)
        if !returning { terrain.northUp() }
        terrain.coverage(nil, nil)
        let overlay = RegionFrameView(); frame = overlay
        // Over the map's buttons too (as Android): a corner handle is never hidden under one.
        addOverMap(overlay); mapHost.bringSubviewToFront(overlay)
        // A settings list: one row per choice, its value on the right; a tap picks.
        let list = NativeUi.column()
        func rule() { let r = UIView(); r.backgroundColor = NativeUi.line; r.heightAnchor.constraint(equalToConstant: 1).isActive = true; list.addArrangedSubview(r) }
        func row(_ title: String, _ trailing: UIView, tap: (() -> Void)?) -> UIView {
            let titleLabel = NativeUi.text(title, 14.5); titleLabel.setContentHuggingPriority(.required, for: .horizontal); titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            let stack = NativeUi.row(spacing: 12)
            stack.addArrangedSubview(titleLabel); stack.addArrangedSubview(trailing)
            let r: UIView
            if let t = tap {
                let chevron = NativeUi.text("›", 20, color: NativeUi.hint); chevron.widthAnchor.constraint(equalToConstant: 18).isActive = true
                stack.setCustomSpacing(4, after: trailing); stack.addArrangedSubview(chevron); stack.isUserInteractionEnabled = false
                let tr = TapRow(t); tr.isAccessibilityElement = true; tr.accessibilityLabel = title; tr.accessibilityTraits = .button; r = tr
            } else { r = UIView() }
            r.pin(stack, leading: 0, trailing: 0); stack.centerYAnchor.constraint(equalTo: r.centerYAnchor).isActive = true
            r.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            stack.topAnchor.constraint(greaterThanOrEqualTo: r.topAnchor, constant: 6).isActive = true
            // 44 high unless its words need more (a note): never stretched by the list.
            let snug = r.heightAnchor.constraint(equalToConstant: 44); snug.priority = .defaultHigh; snug.isActive = true
            if !list.arrangedSubviews.isEmpty { rule() }
            list.addArrangedSubview(r)
            return r
        }
        func value() -> UILabel { let v = NativeUi.text("", 14, color: NativeUi.muted); v.textAlignment = .right; v.numberOfLines = 1; v.lineBreakMode = .byTruncatingTail; return v }
        func switchRow(_ title: String, _ on: Bool, note: String? = nil, _ changed: @escaping (Bool) -> Void) -> UIView {
            let sw = AndroidSwitch(); sw.isOn = on
            // The switch drawn in 32 (its track 14): at its own 44 the row grew to 56.
            sw.heightAnchor.constraint(equalToConstant: 32).isActive = true
            sw.addAction(UIAction { _ in changed(sw.isOn) }, for: .valueChanged)
            let spacer = UIView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let wrap = NativeUi.row(spacing: 0); wrap.addArrangedSubview(spacer); wrap.addArrangedSubview(sw)
            let r = row(title, wrap, tap: nil)
            if let n = note, let titleLabel = (r.subviews.first as? UIStackView)?.arrangedSubviews.first as? UILabel {
                let t = NSMutableAttributedString(string: title, attributes: [.font: NativeUi.font(14.5), .foregroundColor: NativeUi.ink])
                t.append(NSAttributedString(string: "\n" + n, attributes: [.font: NativeUi.font(11.5), .foregroundColor: NativeUi.detail]))
                titleLabel.attributedText = t; titleLabel.numberOfLines = 2
                titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal); titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            }
            return r
        }
        func pick(_ title: String, _ items: [String], _ selected: Int, _ chosen: @escaping (Int) -> Void) {
            choose(title, items, selected: selected, chosen)
        }
        let baseNames = ["LINZ aerial", "NZ Topo"]
        let baseNotes = ["Photos of the ground, sharpest in most places", "The Topo50 map at full detail"]
        // Maps: any of them, saved together in one region. The map shows one of those ticked.
        let mapValue = value(), pageValue = value(), detailValue = value()
        var detailRow: UIView!, includeRow: UIView!
        let pageText: () -> String = { [weak self] in
            guard let self = self else { return "" }
            return self.pageSize == OfflineUi.CUSTOM ? "Custom (drag the corners)" : "\(self.pageSize) · \(self.landscape ? "landscape" : "portrait")"
        }
        var pagePicked: () -> Void = {}
        let applyPage: () -> Void = { [weak self, weak overlay] in
            guard let self = self, let overlay = overlay else { return }
            if self.pageSize == OfflineUi.CUSTOM { overlay.custom() } else { overlay.page(self.pageSize, self.landscape) }
            pageValue.text = pageText(); pagePicked()
        }
        let topoOnly: () -> Void = { [weak self] in
            guard let self = self else { return }
            let maps = self.regionMaps(), topo = maps.allSatisfy { $0 == .TOPO }
            mapValue.text = maps.compactMap { m in self.regionBases.firstIndex(of: m).map { baseNames[$0] } }.joined(separator: ", ")
            detailValue.text = topo ? "Full detail (NZ Topo)" : self.zoomNames[self.zoomChoice]
            detailRow.isUserInteractionEnabled = !topo
            includeRow.isHidden = topo
            if let i = list.arrangedSubviews.firstIndex(of: includeRow), i > 0 { list.arrangedSubviews[i - 1].isHidden = topo }
        }
        _ = row("Maps", mapValue) { [weak self] in
            guard let self = self else { return }
            let now = self.regionMaps()
            self.checklist("Maps to download", baseNames, baseNotes, self.regionBases.map { now.contains($0) }) { [weak self] ticked in
                guard let self = self else { return }
                let chosen = self.regionBases.enumerated().filter { ticked[$0.offset] }.map { $0.element }
                if chosen.isEmpty { return }
                if self.editing?.rect != nil { self.editing?.maps = chosen } else { self.prefs.set(chosen.map { $0.rawValue }.joined(separator: ","), forKey: "regionMaps") }
                if !chosen.contains(self.loader.settings.base) { self.loader.mapSettings.change { var s = $0; s.base = chosen[0]; return s } }
                topoOnly(); self.refreshTopoInfo()
            }
        }
        let pageItems = pageNames.flatMap { n in n == OfflineUi.CUSTOM ? [n] : ["\(n) portrait", "\(n) landscape"] }
        _ = row("Page", pageValue) { [weak self] in
            guard let self = self else { return }
            let now = self.pageSize == OfflineUi.CUSTOM ? OfflineUi.CUSTOM : "\(self.pageSize) \(self.landscape ? "landscape" : "portrait")"
            pick("Page", pageItems, pageItems.firstIndex(of: now) ?? -1) { [weak self] i in
                guard let self = self else { return }
                let item = pageItems[i]
                if item == OfflineUi.CUSTOM { self.pageSize = OfflineUi.CUSTOM } else { self.pageSize = item.components(separatedBy: " ")[0]; self.landscape = item.hasSuffix("landscape") }
                applyPage()
            }
        }
        detailRow = row("Detail", detailValue) { [weak self] in
            guard let self = self, !self.regionMaps().allSatisfy({ $0 == .TOPO }) else { return }
            pick("Detail", self.zoomNames, self.zoomChoice) { [weak self] i in self?.zoomChoice = i; if self?.editing?.rect == nil { self?.prefs.set(i, forKey: "regionZoom") }; topoOnly(); self?.refreshTopoInfo() }
        }
        includeRow = switchRow("Labels, tracks & huts", regionOverlays, note: "Names, tracks and huts over the aerial") { [weak self] c in self?.regionOverlays = c; if self?.editing?.rect == nil { self?.prefs.set(c, forKey: "regionOverlays") }; self?.refreshTopoInfo() }
        _ = switchRow("Magnetic grid on PDF", prefs.bool(forKey: "magneticGrid")) { [weak self] c in self?.prefs.set(c, forKey: "magneticGrid") }
        // PDF quality: High keeps every line exact (NZ Topo lossless, no resizing) in a larger file.
        let qualityValue = value(); qualityValue.text = pdfHigh ? "High" : "Standard"
        _ = row("PDF quality", qualityValue) { [weak self] in
            guard let self = self else { return }
            pick("PDF quality", ["Standard · smaller file", "High · sharpest, larger file"], self.pdfHigh ? 1 : 0) { [weak self] i in
                self?.prefs.set(i == 1, forKey: "pdfHigh"); qualityValue.text = i == 1 ? "High" : "Standard"
            }
        }
        let name = field("Region name", editing?.name ?? regionName)
        name.subviews.filter { $0.backgroundColor == NativeUi.line }.forEach { $0.isHidden = true }
        name.textAlignment = .left; name.font = NativeUi.font(14.5)
        name.constraints.filter { $0.firstAttribute == .height }.forEach { $0.constant = 30 }
        let nameRow = row("Name", name, tap: nil)
        if let s = nameRow.subviews.first as? UIStackView, let t = s.arrangedSubviews.first { s.setCustomSpacing(16, after: t) }
        // Exact coordinates, folded away.
        let coords = ["West", "South", "East", "North"].map { label -> UITextField in
            let f = field(label, ""); f.keyboardType = .numbersAndPunctuation; f.font = NativeUi.font(13); return f
        }
        var coordsEdited = false
        func showCoords(_ b: GeoBounds) { for (i, v) in [b.west, b.south, b.east, b.north].enumerated() { coords[i].text = String(format: "%.5f", v) }; coordsEdited = false }
        for f in coords { f.addAction(UIAction { [weak self] _ in coordsEdited = true; self?.refreshTopoInfo() }, for: .editingChanged) }
        let grid = NativeUi.column(spacing: 4)
        grid.addArrangedSubview(pair(coords[0], coords[1])); grid.addArrangedSubview(pair(coords[2], coords[3]))
        grid.isHidden = true
        let coordsValue = value(); coordsValue.text = "Optional"
        _ = row("Exact coordinates", coordsValue) { grid.isHidden.toggle() }
        list.addArrangedSubview(grid)
        pane.addArrangedSubview(list)
        // An edited rectangle keeps its exact bounds until the frame or the page is changed.
        let editRect = editing?.rect
        if let r = editRect {
            showCoords(r); coordsEdited = true; grid.isHidden = false; coordsValue.text = "This region's"
            if let first = regionMaps().first, !regionMaps().contains(loader.settings.base) { loader.mapSettings.change { var s = $0; s.base = first; return s } }
        }
        let useFrame: () -> Void = { [weak self] in
            if editRect != nil && coordsEdited { coordsEdited = false; grid.isHidden = true; coordsValue.text = "Optional" }
            self?.refreshTopoInfo()
        }
        overlay.onDrag = useFrame; pagePicked = useFrame
        topoOnly()
        let line = NativeUi.text("", 12.5); line.numberOfLines = 3
        onTap(line) { [weak self, weak line] in
            guard let self = self, let l = line else { return }
            let maps = self.regionMaps(), imagery = maps.contains { $0 != .TOPO }
            let names = maps.compactMap { m in self.regionBases.firstIndex(of: m).map { ["LINZ aerial", "NZ Topo"][$0] } }.joined(separator: ", ")
            self.infoCard(l, "Saved with this region", ["The maps ticked: " + names, "DOC tracks you can tap, with their profiles"]
                + (imagery && self.regionOverlays ? ["Labels, tracks and huts"] : []) + (imagery ? ["Elevation for 3D and profiles"] : []))
        }
        line.setContentHuggingPriority(.defaultLow, for: .horizontal); line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        func bounds() throws -> GeoBounds {
            if coordsEdited {
                let v = coords.compactMap { Double(($0.text ?? "").ktrim) }
                guard v.count == 4 else { throw TileLoader.DownloadError(description: "Enter valid coordinates.") }
                let b = GeoBounds(v[0], v[1], v[2], v[3])
                guard b.inNewZealand else { throw TileLoader.DownloadError(description: "Enter valid coordinates.") }
                return b
            }
            guard let b = frameBounds() else { throw TileLoader.DownloadError(description: "Move the frame over New Zealand.") }
            return b
        }
        let zoom: () -> Int = { [weak self] in guard let self = self else { return 15 }; return self.regionMaps().allSatisfy { $0 == .TOPO } ? TOPO_MAX_ZOOM : self.zooms[self.zoomChoice] }
        var lastBounds: GeoBounds?
        refreshTopoInfo = { [weak self] in
            guard let self = self else { return }
            line.textColor = NativeUi.ink
            do {
                let b = try bounds(); let (w, h) = self.extentKm(b)
                if !coordsEdited && b != lastBounds { showCoords(b) }
                lastBounds = b
                let maps = self.regionMaps()
                let e = try self.loader.regionEstimate(b, zoom(), maps, self.regionOverlays)
                let count = maps.count > 1 ? " · \(maps.count) maps" : ""
                self.twoLines(line, String(format: "About %.0f MB", e.mib), "\(self.km(w)) × \(self.km(h)) km\(count) · \(TileLoader.grouped(e.files)) files")
            } catch { line.textColor = NativeUi.orange; self.plain(line, "\(error)") }
        }
        overlay.onChange = { [weak self] in self?.refreshTopoInfo() }
        let pdf = smallButton("Export PDF", height: 46) { [weak self] in
            guard let self = self else { return }
            self.regionName = name.text ?? ""
            do { try self.savePdf(try bounds(), self.regionName.isBlank ? "Razorback map" : self.regionName) } catch { self.toast("\(error)") }
        }
        pdf.accessibilityLabel = "Export PDF"; pdf.titleLabel?.font = NativeUi.buttonFont(13)
        let download = smallButton(editing != nil ? "Save changes" : "Download", primary: true, height: 46) { [weak self] in
            guard let self = self else { return }
            self.root.endEditing(true)
            if self.downloading { if self.editing != nil && self.editing?.id != self.activeRegion() { self.saveAfterStop { [weak self] in self?.regionSave?() } } else { self.stopDownload() }; return }
            if self.justFinished { return }
            do {
                let b = try bounds()
                let edit = self.editing, typed = name.text ?? ""
                if edit == nil { self.regionName = typed }
                let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
                let title = !typed.isBlank ? typed : edit?.name ?? "Region " + f.string(from: Date())
                self.downloading = true; self.downloadTitle = title; self.progressText = "Preparing…"; self.currentReplaces = edit?.id; self.showProgress()
                let maps = self.regionMaps(), imagery = maps.filter { $0 != .TOPO }
                let progress: (String) -> Void = { [weak self] p in self?.progressText = p; self?.showProgress() }
                if imagery.isEmpty {
                    try self.loader.downloadRegion(title, b, zoom(), base: .TOPO, includeTopo: false, replaces: edit?.id, progress: progress) { [weak self] in self?.downloadDone() }
                } else {
                    try self.loader.downloadRegion(title, b, zoom(), base: imagery[0], includeTopo: maps.contains(.TOPO), replaces: edit?.id, also: Array(imagery.dropFirst()), labels: self.regionOverlays,
                                                   progress: progress) { [weak self] in self?.downloadDone() }
                }
                if let edit = edit {
                    self.endEditing(); if self.bar != nil { self.startRegion() }
                    self.toast("Saving changes to \(edit.name)", long: false)
                }
            } catch { self.downloading = false; self.currentReplaces = nil; self.showProgress(); line.textColor = NativeUi.orange; self.plain(line, "\(error)") }
        }
        download.titleLabel?.font = NativeUi.font(14, bold: true)
        regionSave = { [weak download] in download?.sendActions(for: .touchUpInside) }
        // Footer: the size on the left (the download bar in its place while downloading), PDF and Download on the right.
        footers.removeAll { $0.button.window == nil && $0.button !== paintDownload }
        let footerWrap = UIView(); footerWrap.pin(footer(line, download, [(pdf, 98)]), top: 6, leading: 0, bottom: 0, trailing: 0)
        pane.addArrangedSubview(footerWrap); showProgress()
        DispatchQueue.main.async { [weak self, weak overlay] in
            guard let self = self, let overlay = overlay else { return }
            overlay.layoutIfNeeded(); overlay.bottomInset = self.barInset; self.frameCover = self.barInset
            if self.pageSize == OfflineUi.CUSTOM { overlay.page("A4", self.landscape); overlay.custom() } else { overlay.page(self.pageSize, self.landscape) }
            pageValue.text = pageText()
            self.refreshTopoInfo()
        }
    }
    /// The frame's four corners on the map (Mercator), clockwise from the top left as
    /// on screen; they need not be north-up (the map may be turned).
    private func frameCorners() -> [(Double, Double)]? {
        guard let view = frame else { return nil }
        let c = view.corners(), scale = terrain.pixelScaleValue, pose = terrain.pose
        let (w, h) = terrain.pixelDimensions
        func at(_ x: CGFloat, _ y: CGFloat) -> (Double, Double)? {
            CameraMath.anchor(pose, w, h, scale, Double(x) * scale, Double(y) * scale, 0).map { ($0.mx, $0.my) }
        }
        guard let a = at(c[0], c[1]), let b = at(c[2], c[1]), let d = at(c[2], c[3]), let e = at(c[0], c[3]) else { return nil }
        return [a, b, d, e]
    }
    /// The north-up box around the frame, clamped to New Zealand.
    private func frameBounds() -> GeoBounds? {
        guard let corners = frameCorners() else { return nil }
        let west = max(165.0, corners.map { $0.0 }.min()! * 360 - 180), east = min(180.0, corners.map { $0.0 }.max()! * 360 - 180)
        let south = max(-49.0, CameraMath.latitude(corners.map { $0.1 }.max()!)), north = min(-33.0, CameraMath.latitude(corners.map { $0.1 }.min()!))
        return west < east && south < north ? GeoBounds(west, south, east, north) : nil
    }

    // ---- Save as PDF: the framed area on the chosen page, from map tiles at print resolution ----
    private lazy var magnetic: MagneticModel? = terrain.loader.assets.text("wmm/WMM2025.COF").map { MagneticModel($0) }
    private var pdfFile: URL?
    private func savePdf(_ bounds: GeoBounds, _ title: String) throws {
        let loader = self.loader
        guard let corners = frameCorners(), let view = frame else { throw TileLoader.DownloadError(description: "Move the frame over New Zealand.") }
        let paper = pageSize == OfflineUi.CUSTOM ? "A4" : pageSize
        let px = view.corners()
        let wide = pageSize == OfflineUi.CUSTOM ? px[2] - px[0] > px[3] - px[1] : landscape
        let base = loader.settings.base
        // The frame as on screen: centre, width along its top edge, and the map's turn.
        let cx = corners.map { $0.0 }.reduce(0, +) / 4, cy = corners.map { $0.1 }.reduce(0, +) / 4
        let width = hypot(corners[1].0 - corners[0].0, corners[1].1 - corners[0].1), height = hypot(corners[3].0 - corners[0].0, corners[3].1 - corners[0].1)
        let latitude = CameraMath.latitude(cy), widthMeters = width * 40_075_016.686 * cos(latitude * .pi / 180)
        let bearing = Double(terrain.pose.bearing)
        let (pw, _) = PrintPlan.pageSize(paper, wide)
        // Tiles for the north-up box around the (possibly turned) frame, at print resolution.
        let boxWidth = (bounds.east - bounds.west) / 360
        let plan = try PrintPlan.plan(bounds, boxWidth / width * Double(pw), loader.printMaxZoom(base), dpi: PrintPlan.PDF_DPI, maxTiles: pdfHigh ? 2500 : 1600, maxPixels: pdfHigh ? 100_000_000 : 64_000_000, native: pdfHigh)
        let lossless = pdfHigh && base == .TOPO, quality: CGFloat = pdfHigh ? 0.95 : 0.9
        let declination = prefs.bool(forKey: "magneticGrid") ? magnetic?.declination(latitude, cx * 360 - 180, MagneticModel.year(Int64(Date().timeIntervalSince1970 * 1000))) : nil
        let route = routes?.state.points ?? []
        let cancelled = Cancelled()
        let status = Popups.dialog("Export PDF", message: "Preparing the map…", buttons: [Popups.Button("Cancel") { cancelled.set() }], cancelable: false)
        let frameInfo = PrintPlan.Frame(cx: cx, cy: cy, width: width, height: height, bearing: bearing, widthMeters: widthMeters)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-export", isDirectory: true)
            let piecesDir = folder.appendingPathComponent("pieces", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let pieces = PrintRender.renderPieces(plan, { z, x, y in cancelled.value ? nil : loader.printTile(base, z, x, y, lossless: lossless) }, route, CGFloat(Double(plan.width) / (boxWidth / width * Double(pw)) * 2.2), piecesDir, lossless: lossless, quality: quality) { i, n in
                if i % 4 == 0 { DispatchQueue.main.async { status?.message.text = String(format: "Preparing the map · %d%%", i * 100 / max(1, n)) } }
                return !cancelled.value
            }
            var file: URL?
            if let pieces = pieces {
                let safe = title.replacingOccurrences(of: "[\\\\/:*?\"<>|]", with: "_", options: .regularExpression)
                let url = folder.appendingPathComponent(safe + ".pdf")
                if (try? PrintRender.pdf(to: url, pieces, plan, frameInfo, paper, wide, PrintPlan.attribution(base), declination)) != nil { file = url }
            }
            try? FileManager.default.removeItem(at: piecesDir)
            DispatchQueue.main.async {
                status?.dismiss()
                guard let self = self else { return }
                guard let url = file else { if !cancelled.value { self.toast("Could not prepare the map.") }; return }
                self.pdfFile = url
                let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                picker.delegate = self
                self.presenter?.present(picker, animated: true)
            }
        }
    }
    private final class Cancelled {
        private let lock = NSLock(); private var flag = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func set() { lock.lock(); flag = true; lock.unlock() }
    }
}

extension OfflineUi: UITextFieldDelegate, UIDocumentPickerDelegate {
    func textFieldShouldReturn(_ f: UITextField) -> Bool { f.resignFirstResponder(); return true }
    /// Names keep to 60 characters (Android's LengthFilter).
    func textField(_ f: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        if f.keyboardType == .numbersAndPunctuation { return true }
        let current = (f.text ?? "") as NSString
        return current.replacingCharacters(in: range, with: string).count <= 60
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let f = pdfFile { try? FileManager.default.removeItem(at: f); pdfFile = nil }
        toast("PDF saved", long: false)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if let f = pdfFile { try? FileManager.default.removeItem(at: f); pdfFile = nil }
    }
}

extension CheckBox {
    /// A tap on the checkbox's label.
    @objc func tapLabel() { toggle() }
}

/// The brush outline under the finger while painting (draws only; touches pass through).
final class BrushCursor: UIView {
    var color: UIColor = .white { didSet { setNeedsDisplay() } }
    private var at = CGPoint.zero, radius: CGFloat = 0, on = false
    init() { super.init(frame: .zero); isUserInteractionEnabled = false; backgroundColor = .clear; isOpaque = false; isAccessibilityElement = false }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ point: CGPoint, _ r: CGFloat) { at = point; radius = r; on = true; setNeedsDisplay() }
    func hide() { on = false; setNeedsDisplay() }
    override func draw(_ rect: CGRect) {
        guard on, let c = UIGraphicsGetCurrentContext() else { return }
        let circle = CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2)
        c.setStrokeColor(UIColor(white: 0, alpha: 0.6).cgColor); c.setLineWidth(4.5); c.strokeEllipse(in: circle)
        c.setStrokeColor(color.cgColor); c.setLineWidth(2.5); c.strokeEllipse(in: circle)
    }
}

/// The offline region frame (RegionFrame.kt): a page-shaped box (paper aspect) over a
/// 2D north-up map, dimmed outside, with four corner handles that resize it at a fixed
/// aspect, or freely for a custom size. Touches away from the handles go to the map.
final class RegionFrameView: UIView {
    /// Fractions of the view: left, top, right, bottom.
    private(set) var box: [Double] = [0.15, 0.16, 0.85, 0.82]
    private var aspect = 0.0
    var onChange: () -> Void = {}
    /// A corner was taken hold of (the frame is being reshaped by hand).
    var onDrag: () -> Void = {}
    /// Height at the bottom covered by the panel (the frame stays above it).
    var bottomInset: CGFloat = 0 { didSet { setNeedsDisplay() } }
    private var dragging = -1
    private var lastSize = CGSize.zero
    init() { super.init(frame: .zero); backgroundColor = .clear; isOpaque = false; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError() }
    private var usable: Double { max(60, Double(bounds.height - bottomInset)) }
    /// Clear at the top: the status bar the map runs behind, and the buttons' row.
    private var clear: Double { min(Double(safeAreaInsets.top) + 52, usable * 0.2) }
    func page(_ size: String, _ landscape: Bool) {
        let h = Double(bounds.height)
        guard h > 0 else { return }
        let t = clear, u = usable - t, b = PageFrame.pageFrame(size, landscape, Double(bounds.width), u)
        box = [b[0], (t + b[1] * u) / h, b[2], (t + b[3] * u) / h]
        let p = PageFrame.paper(size)
        aspect = landscape ? p.1 / p.0 : p.0 / p.1
        setNeedsDisplay(); onChange()
    }
    func isCustom() -> Bool { aspect <= 0 }
    var isDragging: Bool { dragging >= 0 }
    /// The frame, its shape kept, as large as a page frame above the bar (centred there).
    func refit() {
        let w = Double(bounds.width), h = Double(bounds.height), t = clear, u = usable - t
        let bw = (box[2] - box[0]) * w, bh = (box[3] - box[1]) * h
        guard w > 0, h > 0, bw > 0, bh > 0 else { return }
        let ratio = bw / bh, fw = min(w * 0.84, u * 0.84 * ratio), fh = fw / ratio
        box = [0.5 - fw / w / 2, (t + u / 2 - fh / 2) / h, 0.5 + fw / w / 2, (t + u / 2 + fh / 2) / h]
        setNeedsDisplay(); onChange()
    }
    /// The frame scaled about its centre by [factor].
    func scale(_ factor: CGFloat) {
        if abs(factor - 1) < 1e-6 { return }
        let f = Double(factor), cx = (box[0] + box[2]) / 2, cy = (box[1] + box[3]) / 2
        box = [cx + (box[0] - cx) * f, cy + (box[1] - cy) * f, cx + (box[2] - cx) * f, cy + (box[3] - cy) * f]
        setNeedsDisplay(); onChange()
    }
    /// Custom size: keep the current frame; corners now resize it freely.
    func custom() { aspect = 0; clampToUsable(); setNeedsDisplay(); onChange() }
    private func clampToUsable() {
        let h = Double(bounds.height)
        if h <= 0 { return }
        let limit = min(0.94, usable / h)
        if box[3] > limit { let shift = box[3] - limit; box[3] = limit; box[1] = max(clear / h, box[1] - shift) }
    }
    /// Corners in points: left, top, right, bottom.
    func corners() -> [CGFloat] {
        [CGFloat(box[0]) * bounds.width, CGFloat(box[1]) * bounds.height, CGFloat(box[2]) * bounds.width, CGFloat(box[3]) * bounds.height]
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let old = lastSize, new = bounds.size
        lastSize = new
        if old.width > 0 && old.height > 0 && old != new && new.width > 0 && new.height > 0 {
            let cx = (box[0] + box[2]) / 2, cy = (box[1] + box[3]) / 2
            let fw = (box[2] - box[0]) * Double(old.width), fh = (box[3] - box[1]) * Double(old.height)
            box = [cx - fw / Double(new.width) / 2, cy - fh / Double(new.height) / 2, cx + fw / Double(new.width) / 2, cy + fh / Double(new.height) / 2]
            onChange()
        }
        setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let c = corners(), w = bounds.width, h = bounds.height
        g.setFillColor(NativeUi.rgb(16, 40, 35, 70).cgColor)
        g.fill(CGRect(x: 0, y: 0, width: w, height: c[1])); g.fill(CGRect(x: 0, y: c[3], width: w, height: h - c[3]))
        g.fill(CGRect(x: 0, y: c[1], width: c[0], height: c[3] - c[1])); g.fill(CGRect(x: c[2], y: c[1], width: w - c[2], height: c[3] - c[1]))
        let frameRect = CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1])
        g.setStrokeColor(NativeUi.rgb(18, 32, 35, 150).cgColor); g.setLineWidth(5); g.stroke(frameRect)
        g.setStrokeColor(UIColor.white.cgColor); g.setLineWidth(2.5); g.stroke(frameRect)
        for (x, y) in handles() {
            let r = CGRect(x: x - 9, y: y - 9, width: 18, height: 18)
            g.setFillColor(UIColor.white.cgColor); g.fillEllipse(in: r)
            g.setStrokeColor(NativeUi.ink.cgColor); g.setLineWidth(2); g.strokeEllipse(in: r)
        }
    }
    /// SW, SE, NE, NW.
    private func handles() -> [(CGFloat, CGFloat)] { let c = corners(); return [(c[0], c[3]), (c[2], c[3]), (c[2], c[1]), (c[0], c[1])] }
    private func handleAt(_ p: CGPoint) -> Int { handles().firstIndex { hypot($0.0 - p.x, $0.1 - p.y) < 28 } ?? -1 }
    /// Only the handles take touches; the map moves under the rest.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { dragging >= 0 || handleAt(point) >= 0 }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { if let t = touches.first { dragging = handleAt(t.location(in: self)); if dragging >= 0 { onDrag() } } }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard dragging >= 0, let t = touches.first else { return }
        let p = t.location(in: self); resize(dragging, Double(p.x), Double(p.y))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { dragging = -1 }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { dragging = -1 }
    /// Corner [index] (0 SW, 1 SE, 2 NE, 3 NW) to (x, y), the opposite corner fixed, aspect kept.
    private func resize(_ index: Int, _ x: Double, _ y: Double) {
        let w = Double(bounds.width), h = Double(bounds.height), right = index == 1 || index == 2, lower = index < 2
        let ax = box[right ? 0 : 2] * w, ay = box[lower ? 1 : 3] * h
        var fw = max(64, abs(x - ax))
        if aspect > 0 { fw = max(fw, abs(y - ay) * aspect) }
        let maxW = right ? w * 0.96 - ax : ax - w * 0.04
        let maxH = lower ? min(h * 0.94, usable) - ay : ay - h * 0.06
        fw = min(fw, maxW)
        var fh = aspect > 0 ? fw / aspect : max(64, abs(y - ay))
        if fh > maxH { fh = maxH; if aspect > 0 { fw = fh * aspect } }
        if right { box[2] = (ax + fw) / w } else { box[0] = (ax - fw) / w }
        if lower { box[3] = (ay + fh) / h } else { box[1] = (ay - fh) / h }
        setNeedsDisplay(); onChange()
    }
}

/// A print-resolution map and its PDF page (PrintMap.render and PdfLayout.render).
enum PrintRender {
    /// Draws [plan]'s tiles (fetched four at a time) and [route]; nil if cancelled. A
    /// missing tile falls back to its parent.
    static func render(_ plan: PrintPlan.Plan, _ fetch: @escaping (Int, Int, Int) -> Data?, _ route: [Coordinate], _ routeWidthPx: CGFloat, _ progress: (Int, Int) -> Bool) -> CGImage? {
        let whole = PrintPlan.Chunk(left: 0, top: 0, right: plan.width, bottom: plan.height, tiles: plan.tiles)
        return draw(plan, whole, fetch, route, routeWidthPx, workers: 4) { progress($0, plan.tiles.count) }?.cgImage
    }
    /// One stored piece of a PDF map: [chunk]'s pixels as a JPEG file.
    struct Piece { let chunk: PrintPlan.Chunk; let file: URL; var lossless = false }
    /// Draws [plan]'s map a piece at a time into JPEG files in [dir]; nil if cancelled or a
    /// piece could not be stored. [progress] counts tiles.
    static func renderPieces(_ plan: PrintPlan.Plan, _ fetch: @escaping (Int, Int, Int) -> Data?, _ route: [Coordinate], _ routeWidthPx: CGFloat, _ dir: URL, lossless: Bool = false, quality: CGFloat = 0.95, _ progress: (Int, Int) -> Bool) -> [Piece]? {
        let chunks = PrintPlan.chunks(plan), total = chunks.reduce(0) { $0 + $1.tiles.count }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var done = 0, out: [Piece] = []
        for (i, chunk) in chunks.enumerated() {
            let ok: Bool = autoreleasepool {
                // NZ Topo lossless (PNG: its lines and small print stay exact); photos as JPEG.
                guard let image = draw(plan, chunk, fetch, route, routeWidthPx, workers: 6, { progress(done + $0, total) }),
                      let bytes = lossless ? image.pngData() : image.jpegData(compressionQuality: quality) else { return false }
                let file = dir.appendingPathComponent("piece-\(i)." + (lossless ? "png" : "jpg"))
                guard (try? bytes.write(to: file)) != nil else { return false }
                out.append(Piece(chunk: chunk, file: file, lossless: lossless)); return true
            }
            if !ok { return nil }
            done += chunk.tiles.count
        }
        return out
    }
    /// [chunk] of [plan]'s map (its top left at the chunk's); nil if cancelled.
    private static func draw(_ plan: PrintPlan.Plan, _ chunk: PrintPlan.Chunk, _ fetch: @escaping (Int, Int, Int) -> Data?, _ route: [Coordinate], _ routeWidthPx: CGFloat, workers: Int, _ progress: (Int) -> Bool) -> UIImage? {
        let n = Double(1 << plan.zoom)
        func px(_ mx: Double) -> CGFloat { CGFloat((mx - plan.x0) / (plan.x1 - plan.x0) * Double(plan.width)) }
        func py(_ my: Double) -> CGFloat { CGFloat((my - plan.y0) / (plan.y1 - plan.y0) * Double(plan.height)) }
        func decode(_ d: Data?) -> CGImage? {
            guard let d = d, let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(s, 0, nil)
        }
        let tiles = chunk.tiles
        var results = [(CGImage?, CGRect?)?](repeating: nil, count: tiles.count)
        let lock = NSLock(), ready = (0..<tiles.count).map { _ in DispatchSemaphore(value: 0) }
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = workers; queue.qualityOfService = .userInitiated
        for (i, t) in tiles.enumerated() {
            queue.addOperation {
                var r: (CGImage?, CGRect?) = (nil, nil)
                if let image = decode(fetch(t.z, t.x, t.y)) { r = (image, nil) }
                else if t.z > 0, let parent = decode(fetch(t.z - 1, t.x / 2, t.y / 2)) {
                    let hw = parent.width / 2, hh = parent.height / 2
                    r = (parent, CGRect(x: (t.x % 2) * hw, y: (t.y % 2) * hh, width: hw, height: hh))
                }
                lock.lock(); results[i] = r; lock.unlock()
                ready[i].signal()
            }
        }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        var cancelled = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: chunk.width, height: chunk.height), format: format).image { ctx in
            NativeUi.rgb(242, 240, 232).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: chunk.width, height: chunk.height))
            ctx.cgContext.translateBy(x: CGFloat(-chunk.left), y: CGFloat(-chunk.top))
            ctx.cgContext.interpolationQuality = .high
            for (i, t) in tiles.enumerated() {
                if !progress(i) { cancelled = true; queue.cancelAllOperations(); return }
                ready[i].wait()
                lock.lock(); let r = results[i]; results[i] = nil; lock.unlock()
                guard let (tileImage, src) = r, var source = tileImage else { continue }
                if let s = src, let cropped = source.cropping(to: s) { source = cropped }
                // Whole-pixel edges shared with the neighbours: no seams, and at the tiles' own size
                // each is copied exactly, not resampled.
                let left = px(Double(t.x) / n).rounded(), top = py(Double(t.y) / n).rounded()
                let dst = CGRect(x: left, y: top, width: px(Double(t.x + 1) / n).rounded() - left, height: py(Double(t.y + 1) / n).rounded() - top)
                UIImage(cgImage: source).draw(in: dst)
            }
            if route.count >= 2 {
                let path = UIBezierPath()
                for (i, p) in route.enumerated() {
                    let pt = CGPoint(x: px((p.longitude + 180) / 360), y: py(CameraMath.mercatorY(p.latitude)))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.lineJoinStyle = .round; path.lineCapStyle = .round
                UIColor.white.setStroke(); path.lineWidth = routeWidthPx * 1.8; path.stroke()
                NativeUi.rgb(214, 88, 37).setStroke(); path.lineWidth = routeWidthPx; path.stroke()
            }
        }
        if cancelled { queue.waitUntilAllOperationsAreFinished(); return nil }
        return image
    }
    /// One printable page: the framed map fills the page, oriented as it was on screen.
    /// On the map: a north arrow, a scale bar, an optional magnetic grid and the source
    /// credit. No other text.
    /// The map comes from [pieces] (JPEG files, embedded in the PDF as they are).
    static func pdf(to url: URL, _ pieces: [Piece], _ plan: PrintPlan.Plan, _ frame: PrintPlan.Frame, _ paper: String, _ landscape: Bool, _ credit: String, _ declination: Double?) throws {
        let (pw, ph) = PrintPlan.pageSize(paper, landscape)
        let w = CGFloat(pw), h = CGFloat(ph)
        let ink = UIColor(red: 35 / 255, green: 61 / 255, blue: 52 / 255, alpha: 1)
        let blue = UIColor(red: 24 / 255, green: 92 / 255, blue: 196 / 255, alpha: 1)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: w, height: h))
        try renderer.writePDF(to: url) { ctx in
            ctx.beginPage()
            let c = ctx.cgContext
            // Map: Mercator to page about the frame centre, turned like the screen. A paper
            // frame has the page's shape; a custom one is fitted whole.
            let s = min(Double(w) / frame.width, Double(h) / frame.height)
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 0, width: w, height: h))
            UIColor(red: 242 / 255, green: 240 / 255, blue: 232 / 255, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.saveGState()
            c.translateBy(x: w / 2, y: h / 2)
            c.rotate(by: CGFloat(-frame.bearing * .pi / 180))
            c.translateBy(x: CGFloat((plan.x0 - frame.cx) * s), y: CGFloat((plan.y0 - frame.cy) * s))
            c.scaleBy(x: CGFloat((plan.x1 - plan.x0) / Double(plan.width) * s), y: CGFloat((plan.y1 - plan.y0) / Double(plan.height) * s))
            c.interpolationQuality = .high
            for piece in pieces {
                // An image read from its JPEG file is written into the PDF as that JPEG; a PNG losslessly.
                guard let provider = CGDataProvider(url: piece.file as CFURL),
                      let image = piece.lossless ? CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                                                 : CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { continue }
                let k = piece.chunk
                UIImage(cgImage: image).draw(in: CGRect(x: k.left, y: k.top, width: k.width, height: k.height))
            }
            c.restoreGState()
            let metersPerPt = frame.widthMeters / (frame.width * s)
            let km = PrintPlan.scaleKm(frame.widthMeters / 1000 / 4)
            // Magnetic grid: lines to magnetic north and across, one scale bar apart.
            if let dec = declination, km > 0 {
                let step = CGFloat(km * 1000 / metersPerPt), reach = hypot(w, h)
                c.saveGState()
                c.translateBy(x: w / 2, y: h / 2); c.rotate(by: CGFloat((dec - frame.bearing) * .pi / 180)); c.translateBy(x: -w / 2, y: -h / 2)
                c.setStrokeColor(blue.withAlphaComponent(170 / 255).cgColor); c.setLineWidth(0.6)
                var o: CGFloat = 0
                while o <= reach {
                    for x in [w / 2 + o, w / 2 - o] { c.move(to: CGPoint(x: x, y: h / 2 - reach)); c.addLine(to: CGPoint(x: x, y: h / 2 + reach)) }
                    for y in [h / 2 + o, h / 2 - o] { c.move(to: CGPoint(x: w / 2 - reach, y: y)); c.addLine(to: CGPoint(x: w / 2 + reach, y: y)) }
                    o += step
                }
                c.strokePath()
                c.restoreGState()
            }
            c.restoreGState()
            let backing = UIColor(white: 1, alpha: 225 / 255)
            func text(_ s: String, _ size: CGFloat, _ color: UIColor, bold: Bool, _ x: CGFloat, _ baseline: CGFloat, align: NSTextAlignment) {
                let font = NativeUi.font(size, bold: bold)
                let str = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
                let width = str.size().width
                let left = align == .center ? x - width / 2 : align == .right ? x - width : x
                str.draw(at: CGPoint(x: left, y: baseline - font.ascender))
            }
            // North arrow, top right: true north, and magnetic north with the grid.
            let nx = w - 34, ny: CGFloat = 40
            backing.setFill(); c.fillEllipse(in: CGRect(x: nx - 24, y: ny - 24, width: 48, height: 48))
            func arrow(_ angle: Double, _ length: CGFloat, _ color: UIColor, _ solid: Bool) {
                c.saveGState()
                c.translateBy(x: nx, y: ny); c.rotate(by: CGFloat(angle * .pi / 180)); c.translateBy(x: -nx, y: -ny)
                let p = UIBezierPath()
                p.move(to: CGPoint(x: nx, y: ny - length)); p.addLine(to: CGPoint(x: nx + length * 0.32, y: ny + length * 0.55))
                p.addLine(to: CGPoint(x: nx, y: ny + length * 0.28)); p.addLine(to: CGPoint(x: nx - length * 0.32, y: ny + length * 0.55)); p.close()
                if solid { color.setFill(); p.fill() } else { color.setStroke(); p.lineWidth = 1.2; p.stroke() }
                c.restoreGState()
            }
            if let dec = declination { arrow(dec - frame.bearing, 15, blue, false) }
            arrow(-frame.bearing, 18, ink, true)
            c.saveGState()
            c.translateBy(x: nx, y: ny); c.rotate(by: CGFloat(-frame.bearing * .pi / 180)); c.translateBy(x: -nx, y: -ny)
            text("N", 10, ink, bold: true, nx, ny - 19.5, align: .center)
            c.restoreGState()
            if let dec = declination { text(String(format: "MN %.0f°", abs(dec)) + (dec >= 0 ? " E" : " W"), 7, blue, bold: true, nx, ny + 33, align: .center) }
            // Scale bar, bottom left, on the map.
            if km > 0 {
                let len = CGFloat(km * 1000 / metersPerPt), x: CGFloat = 18, y = h - 22
                backing.setFill(); UIBezierPath(roundedRect: CGRect(x: x - 7, y: y - 17, width: len + 53, height: 25), cornerRadius: 5).fill()
                c.setStrokeColor(ink.cgColor); c.setLineWidth(1.6)
                c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + len, y: y))
                c.move(to: CGPoint(x: x, y: y - 5)); c.addLine(to: CGPoint(x: x, y: y))
                c.move(to: CGPoint(x: x + len, y: y - 5)); c.addLine(to: CGPoint(x: x + len, y: y))
                c.move(to: CGPoint(x: x + len / 2, y: y - 3)); c.addLine(to: CGPoint(x: x + len / 2, y: y))
                c.strokePath()
                text(km >= 1 ? "\(jroundInt(km)) km" : "\(jroundInt(km * 1000)) m", 9, ink, bold: true, x + len + 6, y + 1, align: .left)
            }
            // Source credit (required by the data licence), small, bottom right.
            let font = NativeUi.font(6.5)
            let cw = NSAttributedString(string: credit, attributes: [.font: font]).size().width
            backing.setFill(); UIBezierPath(roundedRect: CGRect(x: w - 14 - cw, y: h - 17, width: cw + 8, height: 11), cornerRadius: 3).fill()
            text(credit, 6.5, UIColor(red: 70 / 255, green: 80 / 255, blue: 74 / 255, alpha: 1), bold: false, w - 10, h - 9, align: .right)
        }
    }
}

/// Android's Switch, as the Region page draws it: a thin rounded track (orange when on, grey
/// when off) and a round thumb at its end (orange on; white with a shadow off).
final class AndroidSwitch: UIControl {
    var isOn = false { didSet { if oldValue != isOn { layout(animated: window != nil) } } }
    private let track = UIView(), thumb = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        track.layer.cornerRadius = 7; track.isUserInteractionEnabled = false
        thumb.layer.cornerRadius = 10; thumb.isUserInteractionEnabled = false
        thumb.layer.shadowColor = UIColor.black.cgColor; thumb.layer.shadowOpacity = 0.3; thumb.layer.shadowRadius = 1.5; thumb.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(track); addSubview(thumb)
        isAccessibilityElement = true; accessibilityTraits = .button
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        layout(animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize { CGSize(width: 52, height: 44) }
    /// Drawn smaller than 44 in a row: still a 44-point target.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 44) / 2)).contains(point) }
    @objc private func tapped() { isOn.toggle(); sendActions(for: .valueChanged) }
    override func layoutSubviews() { super.layoutSubviews(); layout(animated: false) }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); layout(animated: false) }
    private func layout(animated: Bool) {
        let w = bounds.width > 0 ? bounds.width : 52, h = bounds.height > 0 ? bounds.height : 44
        track.frame = CGRect(x: w - 34 - 6, y: (h - 14) / 2, width: 34, height: 14)
        let x = isOn ? track.frame.maxX - 20 + 3 : track.frame.minX - 3
        let apply = {
            self.thumb.frame = CGRect(x: x, y: (h - 20) / 2, width: 20, height: 20)
            self.thumb.backgroundColor = self.isOn ? NativeUi.orange : NativeUi.surface
            self.track.backgroundColor = (self.isOn ? NativeUi.orange : NativeUi.grip).withAlphaComponent(0.3)
        }
        if animated { UIView.animate(withDuration: 0.15, animations: apply) } else { apply() }
        accessibilityValue = isOn ? "On" : "Off"
    }
}

private extension UIView {
    /// The first responder among this view's subviews (a field being typed in), if any.
    func firstResponderView() -> UIView? {
        if isFirstResponder { return self }
        for v in subviews { if let r = v.firstResponderView() { return r } }
        return nil
    }
}

/// A detail card's mark: its colour as a dot, or as the brush loaded with it. The brush is
/// larger than the view and drawn over its edges, so cards keep their size.
private final class DetailMark: UIView {
    private let dot = CAShapeLayer(), art = CALayer(), handle = CAShapeLayer()
    var brush = false { didSet { update() } }
    init(_ colour: UIColor) {
        super.init(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        isUserInteractionEnabled = false
        dot.path = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 16, height: 16)).cgPath; dot.fillColor = colour.cgColor
        // Along x: the bristles' tip at -15, the handle's end at 13.
        let stick = UIBezierPath()
        stick.move(to: CGPoint(x: 1.3, y: -2.3)); stick.addLine(to: CGPoint(x: 12.7, y: -1.7))
        stick.addArc(withCenter: CGPoint(x: 12.7, y: 0), radius: 1.7, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
        stick.addLine(to: CGPoint(x: 1.3, y: 2.3)); stick.close()
        handle.path = stick.cgPath
        let band = CAShapeLayer(), ferrule = UIBezierPath()
        ferrule.move(to: CGPoint(x: -2.7, y: -3.7)); ferrule.addLine(to: CGPoint(x: 2, y: -2.7)); ferrule.addLine(to: CGPoint(x: 2, y: 2.7)); ferrule.addLine(to: CGPoint(x: -2.7, y: 3.7)); ferrule.close()
        band.path = ferrule.cgPath; band.fillColor = UIColor(red: 140 / 255, green: 145 / 255, blue: 152 / 255, alpha: 1).cgColor
        let bristles = CAShapeLayer(), tip = UIBezierPath()
        tip.move(to: CGPoint(x: -2.7, y: -4))
        tip.addCurve(to: CGPoint(x: -12, y: -2.4), controlPoint1: CGPoint(x: -6, y: -6.4), controlPoint2: CGPoint(x: -9.5, y: -5))
        tip.addQuadCurve(to: CGPoint(x: -15.3, y: -0.6), controlPoint: CGPoint(x: -13.2, y: -1))
        tip.addQuadCurve(to: CGPoint(x: -9, y: 4.6), controlPoint: CGPoint(x: -12.6, y: 3.6))
        tip.addQuadCurve(to: CGPoint(x: -2.7, y: 4), controlPoint: CGPoint(x: -5.4, y: 5.6)); tip.close()
        bristles.path = tip.cgPath; bristles.fillColor = colour.cgColor
        art.position = CGPoint(x: 8, y: 8); art.transform = CATransform3DMakeRotation(-.pi / 4, 0, 0, 1)
        for l in [handle, band, bristles] { art.addSublayer(l) }
        layer.addSublayer(dot); layer.addSublayer(art)
        for l in [dot, handle, band, bristles] { l.contentsScale = UIScreen.main.scale }
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func update() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.isHidden = brush; art.isHidden = !brush; handle.fillColor = NativeUi.ink.cgColor
        CATransaction.commit()
    }
}
