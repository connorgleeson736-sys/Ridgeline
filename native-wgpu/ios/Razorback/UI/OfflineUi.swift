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
    /// Opens the Te Araroa download chooser (TrackSheet); false while the trail loads.
    var teAraroaDownload: () -> Bool = { false }
    private var downloading = false
    private var progressText = ""
    private let prefs = UserDefaults(suiteName: "offline-paint") ?? .standard
    private var regionName = ""
    /// A saved region open for editing on the Paint tab: Save changes downloads the new area as
    /// that region (what is already on the phone is reused) and then replaces it.
    private struct Editing { let id: String; let name: String; let base: MapSettings.Base; let overlays: Bool; let draft: [Int: Int] }
    private var editing: Editing?
    private var topoTab = false
    /// The map's 2D/3D before the Region tab turned it 2D; restored after.
    private var threeDBefore: Bool?

    init(_ root: UIView, _ mapHost: UIView, _ terrain: TerrainView) {
        self.root = root; self.mapHost = mapHost; self.terrain = terrain
        super.init()
        if let text = prefs.string(forKey: "cells"), let cells = PaintedArea.decode(text) { area.replace(cells) }
        brush = (prefs.object(forKey: "brush") as? Int ?? 2).coerceIn(0, 3)
        zoomChoice = (prefs.object(forKey: "regionZoom") as? Int ?? 2).coerceIn(0, 4)
        regionOverlays = prefs.object(forKey: "regionOverlays") as? Bool ?? true
    }

    // ---- Small controls, as Android's ----
    private func smallButton(_ title: String, primary: Bool = false, height: CGFloat = 36, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .system)
        b.setTitle(title, for: .normal); b.titleLabel?.font = NativeUi.font(12); b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.8
        b.setTitleColor(primary ? NativeUi.onInk : NativeUi.ink, for: .normal); b.setTitleColor(NativeUi.muted, for: .disabled)
        b.backgroundColor = primary ? NativeUi.ink : NativeUi.surface
        b.layer.cornerRadius = 7; b.layer.borderWidth = 1; b.layer.borderColor = NativeUi.line.cgColor
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        b.action = action
        return b
    }
    private func field(_ placeholder: String, _ text: String) -> UITextField {
        let f = UITextField(); f.text = text; f.font = NativeUi.font(14); f.textColor = NativeUi.ink
        f.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: NativeUi.hint])
        f.borderStyle = .none; f.returnKeyType = .done; f.delegate = self; f.autocorrectionType = .no
        let underline = UIView(); underline.backgroundColor = NativeUi.line
        f.pin(underline, leading: 0, bottom: 2, trailing: 0, height: 1)
        f.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return f
    }
    /// Android's Spinner: the choice and ▾; tapping lists the choices.
    private func menu(_ items: [String], _ selected: Int, _ changed: @escaping (Int) -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.contentHorizontalAlignment = .leading; b.titleLabel?.font = NativeUi.font(14); b.setTitleColor(NativeUi.ink, for: .normal)
        b.titleLabel?.adjustsFontSizeToFitWidth = true; b.titleLabel?.minimumScaleFactor = 0.75
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        func set(_ i: Int) {
            b.setTitle(items[i] + "  ▾", for: .normal)
            b.menu = UIMenu(children: items.enumerated().map { k, title in
                UIAction(title: title, state: k == i ? .on : .off) { _ in set(k); changed(k) }
            })
        }
        set(selected.coerceIn(0, items.count - 1))
        b.showsMenuAsPrimaryAction = true
        return b
    }
    private func checkRow(_ label: String, _ value: Bool, _ change: @escaping (Bool) -> Void) -> UIView {
        let row = NativeUi.row(spacing: 0)
        let box = CheckBox(); box.isChecked = value; box.onChange = change; box.accessibilityLabel = label
        box.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let text = NativeUi.text(label, 13)
        row.addArrangedSubview(box); row.addArrangedSubview(text)
        text.isUserInteractionEnabled = true
        text.addGestureRecognizer(UITapGestureRecognizer(target: box, action: #selector(CheckBox.tapLabel)))
        return row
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
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in run() })
        presenter?.present(a, animated: true)
    }
    /// Android's list dialog (setItems).
    private func choose(_ title: String, _ items: [String], _ picked: @escaping (Int) -> Void) {
        let a = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (i, item) in items.enumerated() { a.addAction(UIAlertAction(title: item, style: .default) { _ in picked(i) }) }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let pop = a.popoverPresentationController { pop.sourceView = root; pop.sourceRect = CGRect(x: root.bounds.midX, y: root.bounds.midY, width: 1, height: 1); pop.permittedArrowDirections = [] }
        presenter?.present(a, animated: true)
    }
    private func km(_ v: Double) -> String { String(format: v < 10 ? "%.1f" : "%.0f", v) }
    /// Width and height of [b] in kilometres (at its middle latitude).
    private func extentKm(_ b: GeoBounds) -> (Double, Double) {
        let lat = (b.south + b.north) / 2 * .pi / 180
        return ((b.east - b.west) * 111.32 * cos(lat), (b.north - b.south) * 110.57)
    }

    // ---- The bar ----
    private var bar: UIView?
    private var progressLabel: UILabel?
    private var progressRow: UIView?
    private var tick: Timer?
    private var tabViews: [UIButton] = []
    private var paintPane: UIStackView?
    private var topoPane: UIStackView?
    /// Closes the offline bar (Android's back).
    func back() -> Bool { if bar == nil { return false }; closeBar(); return true }
    var isOpen: Bool { bar != nil }
    private func closeBar(endEdit: Bool = true) {
        if endEdit { endEditing() }
        stopPainting(); removeFrame(); hintView?.removeFromSuperview(); hintView = nil
        bar?.removeFromSuperview(); bar = nil; progressLabel = nil; progressRow = nil
        tick?.invalidate(); tick = nil
        restoreStyle(); loader.coverageOverride = false
        root.endEditing(true)
    }
    private func restoreStyle() {
        if let before = threeDBefore { threeDBefore = nil; loader.mapSettings.change { var s = $0; s.threeD = before; return s } }
    }
    private func removeFrame() { frame?.removeFromSuperview(); frame = nil }
    /// Opens the offline bar.
    func startRegion() {
        closeBar(endEdit: false)
        let content = NativeUi.column()
        let paint = makePaintPane(), topo = NativeUi.column()
        paintPane = paint; topoPane = topo
        content.addArrangedSubview(paint); content.addArrangedSubview(topo)
        // Progress, shared by both tabs.
        let progress = NativeUi.row(spacing: 8)
        let label = NativeUi.text("", 12.5); progressLabel = label
        let stop = smallButton("Stop", height: 40) { [weak self] in self?.loader.cancelDownload() }
        stop.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        progress.addArrangedSubview(label); progress.addArrangedSubview(stop)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let progressWrap = UIView(); progressWrap.pin(progress, top: 4, leading: 0, bottom: 0, trailing: 0)
        progressRow = progressWrap; content.addArrangedSubview(progressWrap); showProgress()
        // Tabs in the heading.
        let tabs = UIStackView(); tabs.axis = .horizontal; tabs.spacing = 0
        let tabBox = UIView(); tabBox.backgroundColor = NativeUi.chip; tabBox.layer.cornerRadius = 9
        tabBox.pin(tabs, top: 3, leading: 3, bottom: 3, trailing: 3)
        tabViews = ["Paint", "Region"].enumerated().map { (pair: (offset: Int, element: String)) -> UIButton in
            let i = pair.offset, title = pair.element
            let b = ActionButton(type: .custom); b.setTitle(title, for: .normal); b.titleLabel?.font = NativeUi.font(13)
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14); b.layer.cornerRadius = 7
            b.heightAnchor.constraint(equalToConstant: 32).isActive = true
            b.action = { [weak self] in guard let self = self, (i == 1) != self.topoTab else { return }; self.select(i == 1) }
            b.accessibilityTraits = .button
            tabs.addArrangedSubview(b)
            return b
        }
        if editing != nil {
            topoTab = false; tabViews[1].isHidden = true
        }
        let title = NativeUi.text(editing.map { "Editing \($0.name)" } ?? "Offline maps", 15.5, bold: true); title.numberOfLines = 1; title.lineBreakMode = .byTruncatingTail
        let panel = bottomPanel(title, "Close offline maps", 0.45, { [weak self] in self?.closeBar() }, content, under: tabBox)
        bar = panel
        loader.coverageOverride = true
        select(topoTab)
        tick = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self = self, self.bar === panel else { return }
            if self.topoTab { self.refreshTopoInfo() } else { self.refreshOverlay(false) }
        }
        loader.storedCoverage { [weak self] c in self?.stored = c; self?.refreshOverlay(true) }
    }
    private func select(_ topo: Bool) {
        topoTab = topo
        for (i, v) in tabViews.enumerated() {
            let on = (i == 1) == topo
            v.setTitleColor(on ? NativeUi.onInk : NativeUi.ink, for: .normal)
            v.titleLabel?.font = NativeUi.font(13, bold: on)
            v.backgroundColor = on ? NativeUi.ink : .clear
            v.accessibilityTraits = on ? [.button, .selected] : .button
        }
        paintPane?.isHidden = topo; topoPane?.isHidden = !topo
        if topo { stopPainting(); if let pane = topoPane { openTopo(pane) } }
        else { removeFrame(); restoreStyle(); topoPane?.arrangedSubviews.forEach { $0.removeFromSuperview() }; startPainting() }
    }
    /// Bottom bar in the route bar's style: paper, rounded top, a 28 pt grip row holding
    /// [heading] and ✕ (as the route and track bars), scrolling content up to [maxFraction]
    /// of the screen. Drags on the top of the bar tuck it down to its grip row and back.
    private func bottomPanel(_ heading: UIView, _ closeLabel: String, _ maxFraction: CGFloat, _ close: @escaping () -> Void, _ content: UIStackView, under: UIView? = nil) -> UIView {
        let panel = UIView(); panel.backgroundColor = NativeUi.paper
        panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]; panel.elevate(12)
        panel.tag = OfflineUi.BAR
        let grip = UIView()
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        grip.pin(bar, top: 6, width: 32, height: 4, centerX: true)
        let x = ActionButton(type: .system); x.setTitle("✕", for: .normal); x.titleLabel?.font = NativeUi.font(17); x.setTitleColor(NativeUi.muted, for: .normal)
        x.accessibilityLabel = closeLabel; x.action = close
        grip.pin(x, top: 0, bottom: 0, trailing: 0, width: 46)
        grip.pin(heading, leading: 16); heading.centerYAnchor.constraint(equalTo: grip.centerYAnchor, constant: 3).isActive = true
        heading.trailingAnchor.constraint(lessThanOrEqualTo: x.leadingAnchor, constant: -4).isActive = true
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: OfflineUi.GRIP + 8)
        let scroll = UIScrollView(); scroll.showsVerticalScrollIndicator = true; scroll.keyboardDismissMode = .interactive
        scroll.pin(content, top: 0, leading: 0, bottom: 0, trailing: 0)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        let fit = scroll.heightAnchor.constraint(equalTo: content.heightAnchor); fit.priority = .defaultHigh; fit.isActive = true
        panel.pin(scroll, leading: 16, trailing: 12)
        if let u = under {
            panel.pin(u, leading: 16); u.topAnchor.constraint(equalTo: grip.bottomAnchor, constant: 2).isActive = true
            u.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -12).isActive = true
            scroll.topAnchor.constraint(equalTo: u.bottomAnchor, constant: 8).isActive = true
        } else { scroll.topAnchor.constraint(equalTo: grip.bottomAnchor, constant: 2).isActive = true }
        scroll.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor, constant: -10).isActive = true
        root.pin(panel, leading: 0, bottom: 0, trailing: 0)
        scroll.heightAnchor.constraint(lessThanOrEqualTo: root.safeAreaLayoutGuide.heightAnchor, multiplier: maxFraction).isActive = true
        // Drags: on the grip row anywhere, and vertical drags in the bar's top [DRAG_ZONE] pt.
        let drag = PanelDrag(panel, grip: grip); panelDrag = drag
        let pan = UIPanGestureRecognizer(target: drag, action: #selector(PanelDrag.pan(_:))); pan.delegate = drag
        panel.addGestureRecognizer(pan)
        grip.addGestureRecognizer(UITapGestureRecognizer(target: drag, action: #selector(PanelDrag.tap)))
        // Under the menus (the layers panel and the routes drawer stay in front).
        root.bringSubviewToFront(panel)
        for v in root.subviews where v is PassThroughView || v.tag == NativeSheet.FRONT { root.bringSubviewToFront(v) }
        return panel
    }
    static let GRIP: CGFloat = 28
    static let DRAG_ZONE: CGFloat = 114
    private var panelDrag: PanelDrag?
    /// Moves an offline bar between open and tucked (only its grip row showing).
    private final class PanelDrag: NSObject, UIGestureRecognizerDelegate {
        weak var panel: UIView?; weak var grip: UIView?
        private var start: CGFloat = 0
        init(_ panel: UIView, grip: UIView) { self.panel = panel; self.grip = grip }
        private var tucked: CGFloat { guard let p = panel, let g = grip else { return 0 }; return max(0, p.bounds.height - g.frame.maxY - p.safeAreaInsets.bottom - 4) }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let p = panel else { return false }
            let at = pan.location(in: p), v = pan.velocity(in: p)
            if let gr = grip, at.y < gr.frame.maxY { return true }
            return at.y < OfflineUi.DRAG_ZONE && abs(v.y) > abs(v.x) * 1.2
        }
        private func settle(_ y: CGFloat) {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.panel?.transform = CGAffineTransform(translationX: 0, y: y) }
        }
        @objc func tap() { guard let p = panel else { return }; settle(p.transform.ty > 1 ? 0 : tucked) }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let p = panel else { return }
            switch g.state {
            case .began: p.layer.removeAllAnimations(); start = p.transform.ty
            case .changed: p.transform = CGAffineTransform(translationX: 0, y: min(max(0, start + g.translation(in: p.superview).y), tucked))
            case .ended, .cancelled, .failed:
                let v = g.velocity(in: p.superview).y, y = p.transform.ty
                settle(v > 300 ? tucked : v < -300 ? 0 : (y > tucked / 2 ? tucked : 0))
            default: break
            }
        }
    }
    /// The offline bar's tag (other bars keep the menus and this in front of them).
    static let BAR = 7302
    private func showProgress() {
        progressRow?.isHidden = !downloading
        progressLabel?.text = downloading ? "Downloading · \(progressText)" : ""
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
            mapHost.pin(l, top: 62, centerX: true)
            l.widthAnchor.constraint(lessThanOrEqualTo: mapHost.widthAnchor, constant: -32).isActive = true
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
    private let thumbs = DispatchQueue(label: "RazorbackRegionThumbs", qos: .utility)
    private var thumbCache: [String: UIImage] = [:], thumbOrder: [String] = []
    /// Fills [list] with saved-region cards: an overview image, name, status and size;
    /// View, Resume, Rename and Delete. [close] closes the drawer (before View).
    func fillSavedRegions(_ list: UIStackView, _ close: @escaping () -> Void) {
        refreshRegions = { [weak self, weak list] in if let l = list { self?.fillSavedRegions(l, close) } }
        loader.regions { [weak self, weak list] rows in
            guard let self = self, let list = list, list.window != nil || list.superview != nil else { return }
            list.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if rows.isEmpty { return }
            let heading = NativeUi.text("Saved regions", 17, bold: true)
            let wrap = UIView(); wrap.pin(heading, top: 14, leading: 0, bottom: 2, trailing: 0); list.addArrangedSubview(wrap)
            for region in rows { list.addArrangedSubview(self.regionCard(region, close)) }
        }
    }
    private func link(_ text: String, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .custom); b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.font(13); b.setTitleColor(NativeUi.link, for: .normal)
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 14); b.heightAnchor.constraint(equalToConstant: 36).isActive = true
        b.action = action
        return b
    }
    private func regionCard(_ region: OfflineStore.Region, _ close: @escaping () -> Void) -> UIView {
        let view = NativeUi.column()
        let heading = NativeUi.row(spacing: 8)
        let image = UIImageView(); image.contentMode = .scaleAspectFill; image.clipsToBounds = true; image.layer.cornerRadius = 8
        image.backgroundColor = NativeUi.chip; image.layer.borderWidth = 1; image.layer.borderColor = NativeUi.line.cgColor
        image.accessibilityLabel = "Overview of \(region.name)"; image.isAccessibilityElement = true
        image.widthAnchor.constraint(equalToConstant: 50).isActive = true; image.heightAnchor.constraint(equalToConstant: 42).isActive = true
        heading.addArrangedSubview(image)
        let details = NativeUi.column()
        let name = NativeUi.text(region.name, 13.5, bold: true); name.numberOfLines = 2
        details.addArrangedSubview(name)
        let meta = region.metadata
        let kind: String
        if let m = meta { kind = m.cells != nil ? "Painted" : (m.basemap == "TOPO" ? "NZ Topo" : m.basemap == "SATELLITE" ? "Satellite" : "Aerial") + " · z\(m.zoom)" } else { kind = "" }
        let status = region.status.components(separatedBy: " ·").first ?? region.status
        let line = [kind, status, String(format: "%.1f MB", Double(region.bytes) / 1048576)].filter { !$0.isBlank }.joined(separator: " · ")
        details.addArrangedSubview(NativeUi.text(line, 11.5, color: NativeUi.detail))
        heading.addArrangedSubview(details)
        let headWrap = UIView(); headWrap.pin(heading, top: 10, leading: 0, bottom: 0, trailing: 0); view.addArrangedSubview(headWrap)
        let actions = NativeUi.row(spacing: 0)
        if let m = meta {
            actions.addArrangedSubview(link("View") { [weak self] in close(); self?.viewRegion(region, m) })
            if !downloading && region.status.hasPrefix("Partial") { actions.addArrangedSubview(link("Resume") { [weak self] in self?.resume(region, m) }) }
        }
        actions.addArrangedSubview(link("Rename") { [weak self] in self?.renameRegion(region) })
        actions.addArrangedSubview(link("Delete") { [weak self] in
            self?.confirm("Delete \(region.name) from this device?", "Delete", destructive: true) {
                guard let self = self else { return }
                self.thumbCache[region.id] = nil
                self.loader.removeRegion(region.id) { [weak self] in
                    self?.refreshRegions()
                    self?.loader.storedCoverage { c in self?.stored = c; self?.refreshOverlay(true) }
                }
            }
        })
        actions.addArrangedSubview(UIView())
        let actionsWrap = UIView(); actionsWrap.pin(actions, top: 4, leading: 0, bottom: 0, trailing: 0); view.addArrangedSubview(actionsWrap)
        view.addArrangedSubview(NativeUi.divider())
        if let m = meta { thumbnail(region.id, m) { image.image = $0 } }
        return view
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
        let key = NativeUi.row(spacing: 5)
        for d in cells.map({ Array(Set($0.values)).sorted() }) ?? [whole] {
            let dot = UIView(); dot.backgroundColor = OfflineUi.color(PaintedArea.COLORS[d]); dot.layer.cornerRadius = 6
            dot.widthAnchor.constraint(equalToConstant: 12).isActive = true; dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
            key.addArrangedSubview(dot); key.addArrangedSubview(NativeUi.text("\(PaintedArea.NAMES[d]) · zoom \(PaintedArea.DETAILS[d])", 12.5))
            key.setCustomSpacing(14, after: key.arrangedSubviews.last!)
        }
        key.addArrangedSubview(UIView())
        content.addArrangedSubview(key)
        let status = region.status.components(separatedBy: " ·").first ?? region.status
        let line = [status, String(format: "%.1f MB", Double(region.bytes) / 1048576)].filter { !$0.isBlank }.joined(separator: " · ")
        let info = NativeUi.text(line, 12, color: NativeUi.muted)
        let infoWrap = UIView(); infoWrap.pin(info, top: 4, leading: 0, bottom: 0, trailing: 0); content.addArrangedSubview(infoWrap)
        let editButton = smallButton("Edit area", height: 40) { [weak self] in self?.editRegion(region, meta) }
        editButton.accessibilityLabel = "Edit \(region.name)"
        let editWrap = UIView(); editWrap.pin(editButton, top: 8, leading: 0, bottom: 0, trailing: 0); content.addArrangedSubview(editWrap)
        let heading = NativeUi.text(region.name, 16, bold: true); heading.numberOfLines = 1; heading.lineBreakMode = .byTruncatingTail
        let panel = bottomPanel(heading, "Close \(region.name)", 0.3, { [weak self] in self?.closeBar() }, content)
        bar = panel
        loader.coverageOverride = true
        terrain.coverage(nil, nil)
        terrain.focus([Coordinate(b.west, b.south), Coordinate(b.east, b.north)], maximumZoom: 17)
        overlayWorker.async { [weak self] in
            let n = CacheCoverage.SIZE, grid = PaintedArea.GRID
            var out = [UInt8](repeating: 0, count: n * n * 4)
            for row in 0..<n {
                let my = cy - half + (Double(row) + 0.5) / Double(n) * 2 * half
                for col in 0..<n {
                    let mx = cx - half + (Double(col) + 0.5) / Double(n) * 2 * half
                    let d: Int
                    if let cells = cells {
                        let x = Int(floor(mx * Double(grid))), y = Int(floor(my * Double(grid)))
                        d = x >= 0 && x < grid && y >= 0 && y < grid ? cells[PaintedArea.key(x, y)] ?? -1 : -1
                    } else { d = mx >= x0 && mx <= x1 && my >= y0 && my <= y1 ? whole : -1 }
                    if d < 0 { continue }
                    let color = PaintedArea.COLORS[d], i = (row * n + col) * 4
                    out[i] = UInt8(color >> 16 & 255); out[i + 1] = UInt8(color >> 8 & 255); out[i + 2] = UInt8(color & 255); out[i + 3] = 120
                }
            }
            DispatchQueue.main.async {
                guard let self = self, self.bar === panel else { return }
                self.terrain.coverage(out, [cx - half, cy - half, cx + half, cy + half])
            }
        }
    }
    /// Opens [region] on the Paint tab, its area painted at the detail it was saved at, to paint
    /// more, erase or change detail; Save changes replaces it. A rectangular region opens as its
    /// painted cells.
    private func editRegion(_ region: OfflineStore.Region, _ meta: OfflineStore.Metadata) {
        if downloading { toast("Wait for the current download to finish.", long: false); return }
        let cells = meta.cells.flatMap { PaintedArea.decode($0) } ?? rectangleCells(meta)
        if cells.isEmpty { toast("This region cannot be edited.", long: false); return }
        closeBar()
        editing = Editing(id: region.id, name: region.name, base: MapSettings.Base(rawValue: meta.basemap) ?? .LINZ, overlays: meta.overlays, draft: area.snapshot())
        area.replace(cells); topoTab = false
        startRegion(); scheduleEstimate()
        terrain.focus([Coordinate(meta.bounds.west, meta.bounds.south), Coordinate(meta.bounds.east, meta.bounds.north)], maximumZoom: 17)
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
        editing = nil
        area.replace(e.draft); undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
        scheduleEstimate(); refreshOverlay(true)
    }
    private func renameRegion(_ region: OfflineStore.Region) {
        let a = UIAlertController(title: "Rename region", message: nil, preferredStyle: .alert)
        a.addTextField { f in f.text = region.name; f.delegate = self; f.tag = OfflineUi.NAME_FIELD }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak a] _ in
            let name = (a?.textFields?.first?.text ?? "").ktrim
            if !name.isEmpty { self?.loader.renameRegion(region.id, String(name.prefix(60))) { self?.refreshRegions() } }
        })
        presenter?.present(a, animated: true)
    }
    private static let NAME_FIELD = 6001
    /// A small overview: the region's imagery (from its own saved tiles) with the
    /// painted cells or the region's outline on top.
    private func thumbnail(_ id: String, _ meta: OfflineStore.Metadata, _ show: @escaping (UIImage) -> Void) {
        if let cached = thumbCache[id] { show(cached); return }
        let loader = self.loader
        thumbs.async { [weak self] in
            let b = meta.bounds, padX = (b.east - b.west) * 0.08, padY = (b.north - b.south) * 0.08
            let area = GeoBounds(max(165, b.west - padX), max(-49, b.south - padY), min(180, b.east + padX), min(-33, b.north + padY))
            let base = MapSettings.Base(rawValue: meta.basemap) ?? .LINZ
            guard let plan = try? PrintPlan.plan(area, 160 / PrintPlan.DPI * 72, min(loader.printMaxZoom(base), meta.zoom), maxTiles: 6, maxPixels: 40_000),
                  let map = PrintRender.render(plan, { z, x, y in loader.printTile(base, z, x, y) }, [], 0, { _, _ in true }) else { return }
            func px(_ mx: Double) -> CGFloat { CGFloat((mx - plan.x0) / (plan.x1 - plan.x0) * Double(plan.width)) }
            func py(_ my: Double) -> CGFloat { CGFloat((my - plan.y0) / (plan.y1 - plan.y0) * Double(plan.height)) }
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            let image = UIGraphicsImageRenderer(size: CGSize(width: plan.width, height: plan.height), format: format).image { ctx in
                UIImage(cgImage: map).draw(in: CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
                let c = ctx.cgContext
                if let cells = meta.cells.flatMap({ PaintedArea.decode($0) }) {
                    let n = Double(PaintedArea.GRID)
                    for (k, d) in cells {
                        let x = Double(k & 0xffff) / n, y = Double(k >> 16) / n
                        let rgb = PaintedArea.COLORS[d]
                        c.setFillColor(UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: CGFloat(0x88) / 255).cgColor)
                        c.fill(CGRect(x: px(x), y: py(y), width: max(px(x + 1 / n) - px(x), 1), height: max(py(y + 1 / n) - py(y), 1)))
                    }
                } else {
                    c.setStrokeColor(NativeUi.rgb(214, 88, 37).cgColor); c.setLineWidth(2.5)
                    let x0 = px((b.west + 180) / 360), y0 = py(CameraMath.mercatorY(b.north)), x1 = px((b.east + 180) / 360), y1 = py(CameraMath.mercatorY(b.south))
                    c.stroke(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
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
        downloading = true; progressText = "Resuming…"; showProgress()
        // The region's own choices, not the panel's current ones.
        do {
            try loader.downloadRegion(region.name, meta.bounds, meta.zoom, base: base, includeTopo: meta.overlays, resume: region.id, painted: cells,
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress() }) { [weak self] in self?.downloadDone() }
        } catch { downloading = false; showProgress(); toast("\(error)"); return }
        refreshRegions()
        toast("Resuming \(region.name)", long: false)
    }
    /// A download started elsewhere (a Te Araroa section's): painted [cells] with
    /// [extra] walker data and [profiles]. False when one is already running.
    func startCorridor(_ title: String, _ cells: [Int: Int], _ base: MapSettings.Base, _ extra: @escaping ((String) -> Data?) -> Void, _ profiles: [[Coordinate]],
                       _ progress: @escaping (String) -> Void, _ done: @escaping () -> Void) throws -> Bool {
        if downloading { return false }
        guard let bounds = PaintedArea.boundsOf(cells), let top = cells.values.max() else { return false }
        downloading = true; progressText = "Preparing…"; showProgress(); progress(progressText)
        do {
            try loader.downloadRegion(title, bounds, PaintedArea.DETAILS[top], base: base, includeTopo: true, painted: cells, extra: extra, profiles: profiles,
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress(); progress(p) }) { [weak self] in self?.downloadDone(); done() }
        } catch { downloading = false; showProgress(); throw error }
        return true
    }
    private func downloadDone() {
        downloading = false; progressText = ""; showProgress(); refreshRegions()
        loader.storedCoverage { [weak self] c in self?.stored = c; self?.refreshOverlay(true) }
    }

    // ---- Paint tab ----
    private let area = PaintedArea()
    private var brush = 2
    private var erasing = false
    private var stored: CacheCoverage?
    private var info: UILabel?
    private var undoButton: UIButton?
    private var swatches: [UIControl] = []
    private var eraseChip: UIControl?
    private var cursor: BrushCursor?
    private let brushPt = 26.0
    private var paintTabOn = false
    private var nameField: UITextField?
    private func makePaintPane() -> UIStackView {
        let pane = NativeUi.column()
        // Brush colours (detail) and the eraser.
        let chips = NativeUi.row(spacing: 4); chips.alignment = .fill
        swatches = PaintedArea.NAMES.indices.map { i in
            let v = swatch(i)
            v.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush = i; self.erasing = false; self.prefs.set(i, forKey: "brush"); self.showBrush()
            }, for: .touchUpInside)
            return v
        }
        for v in swatches { chips.addArrangedSubview(v) }
        let eraser = chip("Erase")
        eraser.accessibilityLabel = "Eraser"
        eraser.addAction(UIAction { [weak self] _ in self?.erasing = true; self?.showBrush() }, for: .touchUpInside)
        eraseChip = eraser; chips.addArrangedSubview(eraser)
        for v in swatches + [eraser] { v.widthAnchor.constraint(equalTo: eraser.widthAnchor).isActive = true }
        chips.heightAnchor.constraint(equalToConstant: 52).isActive = true
        pane.addArrangedSubview(chips)
        // Tools.
        let undo = smallButton("Undo") { [weak self] in if self?.area.undo() == true { self?.areaChanged(true) } }
        undoButton = undo
        let clear = smallButton("Clear") { [weak self] in
            guard let self = self, !self.area.isEmpty() else { return }
            self.confirm("Clear the painted area?", "Clear") { self.area.clear(); self.areaChanged(true) }
        }
        let route = smallButton("Along route") { [weak self] in self?.paintRoute() }
        let tools = NativeUi.row(spacing: 8); tools.alignment = .fill
        tools.addArrangedSubview(undo); tools.addArrangedSubview(clear); tools.addArrangedSubview(route)
        clear.widthAnchor.constraint(equalTo: undo.widthAnchor).isActive = true
        route.widthAnchor.constraint(equalTo: undo.widthAnchor, multiplier: 1.4).isActive = true
        let toolsWrap = UIView(); toolsWrap.pin(tools, top: 6, leading: 0, bottom: 0, trailing: 0); pane.addArrangedSubview(toolsWrap)
        // Te Araroa: a corridor along the trail, chosen by section, island or the whole trail.
        let ta = smallButton("Te Araroa…") { [weak self] in
            if self?.teAraroaDownload() != true { self?.toast("Te Araroa is still loading. Try again in a moment.", long: false) }
        }
        ta.accessibilityLabel = "Download Te Araroa for offline"
        let taWrap = UIView(); taWrap.pin(ta, top: 6, leading: 0, bottom: 0, trailing: 0); pane.addArrangedSubview(taWrap)
        let line = NativeUi.text("", 12.5); info = line
        let lineWrap = UIView(); lineWrap.pin(line, top: 6, leading: 0, bottom: 6, trailing: 0); pane.addArrangedSubview(lineWrap)
        let name = field("Name (optional)", editing?.name ?? regionName); nameField = name
        let download = smallButton(editing != nil ? "Save changes" : "Download", primary: true, height: 44) { [weak self] in self?.downloadPainted(name.text ?? "") }
        download.widthAnchor.constraint(equalToConstant: 116).isActive = true
        let bottom = NativeUi.row(spacing: 8)
        bottom.addArrangedSubview(name); bottom.addArrangedSubview(download)
        pane.addArrangedSubview(bottom)
        showBrush(); updatePaintInfo()
        return pane
    }
    /// A chip: text in a rounded box (outlined when selected).
    private func chip(_ text: String, bold: Bool = false, size: CGFloat = 12) -> UIControl {
        let c = TapRow {}
        let l = NativeUi.text(text, size, bold: bold); l.textAlignment = .center
        c.pin(l, leading: 2, trailing: 2); l.centerYAnchor.constraint(equalTo: c.centerYAnchor).isActive = true
        c.layer.cornerRadius = 9; c.isAccessibilityElement = true; c.accessibilityTraits = .button
        return c
    }
    /// A detail colour: dot and name; outlined when it is the brush.
    private func swatch(_ i: Int) -> UIControl {
        let c = TapRow {}
        let rgb = PaintedArea.COLORS[i]
        let dot = UIView(); dot.backgroundColor = UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        dot.layer.cornerRadius = 9; dot.isUserInteractionEnabled = false
        let name = NativeUi.text(PaintedArea.NAMES[i], 11); name.textAlignment = .center; name.adjustsFontSizeToFitWidth = true; name.minimumScaleFactor = 0.7; name.numberOfLines = 1
        let stack = NativeUi.column(spacing: 3); stack.alignment = .center; stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(dot); stack.addArrangedSubview(name)
        dot.widthAnchor.constraint(equalToConstant: 18).isActive = true; dot.heightAnchor.constraint(equalToConstant: 18).isActive = true
        c.pin(stack, leading: 2, trailing: 2); stack.centerYAnchor.constraint(equalTo: c.centerYAnchor).isActive = true
        c.layer.cornerRadius = 9; c.isAccessibilityElement = true; c.accessibilityTraits = .button
        c.accessibilityLabel = "Paint \(PaintedArea.NAMES[i]) detail"
        return c
    }
    private func showBrush() {
        func style(_ v: UIControl?, _ selected: Bool) {
            v?.backgroundColor = selected ? NativeUi.surface : .clear
            v?.layer.borderWidth = selected ? 2 : 1; v?.layer.borderColor = (selected ? NativeUi.ink : NativeUi.line).cgColor
            v?.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        for (i, v) in swatches.enumerated() { style(v, !erasing && i == brush) }
        style(eraseChip, erasing)
        cursor?.color = erasing ? .white : OfflineUi.color(PaintedArea.COLORS[brush])
    }
    static func color(_ argb: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat(argb >> 16 & 255) / 255, green: CGFloat(argb >> 8 & 255) / 255, blue: CGFloat(argb & 255) / 255, alpha: alpha)
    }
    private func startPainting() {
        hint("Hold, then drag to paint · two fingers move the map")
        if cursor == nil { let c = BrushCursor(); cursor = c; addOverMap(c); showBrush() }
        paintTabOn = true
        terrain.paintTouch = { [weak self] phase, x, y in self?.paintTouch(phase, x, y) }
        refreshOverlay(true)
    }
    private func stopPainting() {
        paintTabOn = false; terrain.paintTouch = nil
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
        area.end(); strokeActive = false; lastGround = nil; areaChanged(true)
    }
    /// [settled]: a stroke ended; save the draft and re-estimate.
    private func areaChanged(_ settled: Bool) {
        refreshOverlay(true); undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
        if settled { scheduleEstimate(); saveDraft() }
    }
    private var draftWork: DispatchWorkItem?
    private func saveDraft() {
        draftWork?.cancel()
        if editing != nil { return } // a saved region being edited is not the draft
        let w = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let cells = self.area.snapshot()
            DispatchQueue.global(qos: .utility).async { [prefs = self.prefs] in
                if cells.isEmpty { prefs.removeObject(forKey: "cells") } else { prefs.set(PaintedArea.encode(cells), forKey: "cells") }
            }
        }
        draftWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    // Live estimate, off the main thread.
    private let estimator = DispatchQueue(label: "RazorbackPaintEstimate", qos: .userInitiated)
    private var estimate: TileLoader.RegionEstimate?
    private var estimateTiles = 0
    private var estimateRevision: Int64 = -1
    private func scheduleEstimate() {
        let loader = self.loader
        let revision = area.revision, cells = area.snapshot(), base = editing?.base ?? loader.settings.base, topo = editing?.overlays ?? true
        estimator.async { [weak self] in
            let tiles = PaintedArea.tilesOf(cells)
            let e = tiles.count <= TileLoader.MAX_PAINTED_TILES ? loader.estimate(tiles, base, topo) : nil
            DispatchQueue.main.async {
                guard let self = self, self.area.revision == revision else { return }
                self.estimate = e; self.estimateTiles = tiles.count; self.estimateRevision = revision; self.updatePaintInfo()
            }
        }
    }
    private func updatePaintInfo() {
        guard let line = info else { return }
        line.textColor = NativeUi.ink
        if area.isEmpty() { line.text = "" }
        else if estimateRevision != area.revision && estimate == nil { line.text = "Estimating…" }
        else if estimateTiles > TileLoader.MAX_PAINTED_TILES { line.textColor = NativeUi.orange; line.text = "Too large: paint a smaller area or a lower detail" }
        else if let e = estimate { line.text = String(format: "About %.0f MB · %@ files", e.mib, TileLoader.grouped(e.files)) }
        else { line.text = "" }
        line.superview?.isHidden = line.text?.isEmpty ?? true
        undoButton?.isEnabled = area.canUndo(); undoButton?.alpha = area.canUndo() ? 1 : 0.45
    }
    private func downloadPainted(_ name: String) {
        root.endEditing(true)
        if downloading { toast("A region is already downloading.", long: false); return }
        let cells = area.snapshot()
        guard let bounds = PaintedArea.boundsOf(cells), let top = cells.values.max() else { toast("Paint the area you want first.", long: false); return }
        let edit = editing
        if edit == nil { regionName = name }
        let f = DateFormatter(); f.dateFormat = "d MMM"
        let title = name.isBlank ? (edit?.name ?? "Painted area " + f.string(from: Date())) : name
        do {
            downloading = true; progressText = "Preparing…"; showProgress()
            try loader.downloadRegion(title, bounds, PaintedArea.DETAILS[top], base: edit?.base ?? loader.settings.base, includeTopo: edit?.overlays ?? true, painted: cells,
                                      replaces: edit?.id,
                                      progress: { [weak self] p in self?.progressText = p; self?.showProgress() }) { [weak self] in self?.downloadDone() }
            if let edit = edit {
                // The edit is saving: back to the painting the user had before it.
                endEditing(); if bar != nil { startRegion() }
                toast("Saving changes to \(edit.name)", long: false)
            } else {
                // The painting is now a saved region: clear it (Undo brings it back).
                area.clear(); areaChanged(true)
            }
        } catch {
            downloading = false; showProgress()
            info?.textColor = NativeUi.orange; info?.text = "\(error)"
        }
    }
    private func paintRoute() {
        guard let controller = routes else { return }
        let state = controller.state
        let open = state.points.count >= 2 ? state : nil
        let records = state.records
        if open == nil && records.isEmpty { toast("No routes yet. Draw or import a route first."); return }
        var labels: [String] = [], actions: [() -> Void] = []
        let detail = erasing ? -1 : brush, erase = erasing
        let along: ([Coordinate], String) -> Void = { [weak self] points, label in
            guard let self = self else { return }
            self.area.corridor(points, OfflineUi.ROUTE_HALF_WIDTH, detail); self.areaChanged(true)
            self.toast((erase ? "Erased along " : "Painted along ") + label, long: false)
            if !points.isEmpty { self.terrain.focus(points, maximumZoom: 15) }
        }
        if let o = open { labels.append("Open route · \(o.name)"); actions.append { along(o.points, o.name) } }
        for r in records where r.id != open?.id {
            labels.append(r.name)
            actions.append { [weak self] in controller.loadOther(r.id) { route in
                if let route = route { along(route.points, route.summary.name) } else { self?.toast("Could not open that route.", long: false) }
            } }
        }
        choose(erasing ? "Erase along a route" : "Paint along a route · \(PaintedArea.NAMES[brush])", labels) { actions[$0]() }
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
        let revision = area.revision, known = stored, cells = area.snapshot()
        overlayWorker.async { [weak self] in
            let n = CacheCoverage.SIZE, grid = PaintedArea.GRID
            var out = [UInt8](repeating: 0, count: n * n * 4)
            for row in 0..<n {
                let my = cy - half + (Double(row) + 0.5) / Double(n) * 2 * half
                for col in 0..<n {
                    let mx = cx - half + (Double(col) + 0.5) / Double(n) * 2 * half
                    let x = Int(floor(mx * Double(grid))), y = Int(floor(my * Double(grid)))
                    let painted = x >= 0 && x < grid && y >= 0 && y < grid ? cells[PaintedArea.key(x, y)] ?? -1 : -1
                    var color: UInt32 = 0, alpha: UInt8 = 0
                    if painted >= 0 { color = PaintedArea.COLORS[painted]; alpha = 150 }
                    else if let s = known.map({ PaintedArea.detailForZoom($0.level(mx, my)) }), s >= 0 { color = PaintedArea.COLORS[s]; alpha = 46 }
                    let i = (row * n + col) * 4
                    out[i] = UInt8(color >> 16 & 255); out[i + 1] = UInt8(color >> 8 & 255); out[i + 2] = UInt8(color & 255); out[i + 3] = alpha
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.overlayBusy = false
                if self.paintTabOn {
                    self.terrain.coverage(out, [cx - half, cy - half, cx + half, cy + half])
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
    private let zoomNames = ["Zoom 13 · overview", "Zoom 14 · standard", "Zoom 15 · detailed", "Zoom 16 · very detailed", "Zoom 17 · maximum"]
    private let regionBases: [MapSettings.Base] = [.LINZ, .SATELLITE, .TOPO]
    private var zoomChoice = 2, baseChoice = 0, regionOverlays = true
    private static let CUSTOM = "Custom"
    /// Half the width of a corridor painted along a route.
    static let ROUTE_HALF_WIDTH = 500.0
    private var pageNames: [String] { PageFrame.PAPER.map { $0.0 } + [OfflineUi.CUSTOM] }
    private func openTopo(_ pane: UIStackView) {
        pane.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let state = loader.settings
        if threeDBefore == nil && state.threeD { threeDBefore = true }
        if state.threeD { loader.mapSettings.change { var s = $0; s.threeD = false; return s } }
        terrain.northUp()
        terrain.coverage(nil, nil)
        let overlay = RegionFrameView(); frame = overlay
        addOverMap(overlay)
        var orientation: UIButton!
        let applyPage: () -> Void = { [weak self, weak overlay] in
            guard let self = self, let overlay = overlay else { return }
            if self.pageSize == OfflineUi.CUSTOM { overlay.custom() } else { overlay.page(self.pageSize, self.landscape) }
            orientation.isEnabled = self.pageSize != OfflineUi.CUSTOM; orientation.alpha = self.pageSize == OfflineUi.CUSTOM ? 0.4 : 1
        }
        orientation = menu(["Portrait", "Landscape"], landscape ? 1 : 0) { [weak self] i in
            guard let self = self else { return }
            self.landscape = i == 1; if self.pageSize != OfflineUi.CUSTOM { self.frame?.page(self.pageSize, self.landscape) }
        }
        let names = pageNames
        let paper = menu(names, max(0, names.firstIndex(of: pageSize) ?? 1)) { [weak self] i in self?.pageSize = names[i]; applyPage() }
        let name = field("Region name", regionName)
        pane.addArrangedSubview(name)
        let pageWrap = UIView(); pageWrap.pin(pair(paper, orientation), top: 6, leading: 0, bottom: 0, trailing: 0)
        pane.addArrangedSubview(pageWrap)
        let detail = menu(zoomNames, zoomChoice) { [weak self] i in self?.zoomChoice = i; self?.prefs.set(i, forKey: "regionZoom"); self?.refreshTopoInfo() }
        let include = checkRow("NZ Topo & overlays", regionOverlays) { [weak self] c in self?.regionOverlays = c; self?.prefs.set(c, forKey: "regionOverlays"); self?.refreshTopoInfo() }
        let topoOnly: () -> Void = { [weak self] in
            guard let self = self else { return }
            let topo = self.regionBases[self.baseChoice] == .TOPO
            detail.alpha = topo ? 0 : 1; detail.isEnabled = !topo; include.isHidden = topo
        }
        // The region's map content is the map's layer: choosing one shows it.
        baseChoice = max(0, regionBases.firstIndex(of: loader.settings.base) ?? 0)
        let baseMenu = menu(["LINZ aerial", "Satellite", "NZ Topo"], baseChoice) { [weak self] i in
            guard let self = self else { return }
            self.baseChoice = i; self.prefs.set(i, forKey: "regionBase")
            let chosen = self.regionBases[i]
            if self.loader.settings.base != chosen { self.loader.mapSettings.change { var s = $0; s.base = chosen; return s } }
            topoOnly(); self.refreshTopoInfo()
        }
        pane.addArrangedSubview(pair(baseMenu, detail))
        pane.addArrangedSubview(include); topoOnly()
        let line = NativeUi.text("", 12.5)
        let lineWrap = UIView(); lineWrap.pin(line, top: 6, leading: 0, bottom: 4, trailing: 0)
        // Exact coordinates, folded away.
        let coords = ["West", "South", "East", "North"].map { label -> UITextField in
            let f = field(label, ""); f.keyboardType = .numbersAndPunctuation; f.font = NativeUi.font(13); return f
        }
        var coordsEdited = false
        func showCoords(_ b: GeoBounds) { for (i, v) in [b.west, b.south, b.east, b.north].enumerated() { coords[i].text = String(format: "%.5f", v) }; coordsEdited = false }
        for f in coords { f.addAction(UIAction { [weak self] _ in coordsEdited = true; self?.refreshTopoInfo() }, for: .editingChanged) }
        let grid = NativeUi.column(spacing: 4)
        grid.addArrangedSubview(pair(coords[0], coords[1])); grid.addArrangedSubview(pair(coords[2], coords[3]))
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
        let zoom: () -> Int = { [weak self] in guard let self = self else { return 15 }; return self.regionBases[self.baseChoice] == .TOPO ? TOPO_MAX_ZOOM : self.zooms[self.zoomChoice] }
        var lastBounds: GeoBounds?
        refreshTopoInfo = { [weak self] in
            guard let self = self else { return }
            line.textColor = NativeUi.ink
            do {
                let b = try bounds(); let (w, h) = self.extentKm(b)
                if !coordsEdited && b != lastBounds { showCoords(b) }
                lastBounds = b
                let e = try self.loader.regionEstimate(b, zoom(), self.regionBases[self.baseChoice], self.regionOverlays)
                line.text = String(format: "%@ × %@ km · about %.0f MB · %@ files", self.km(w), self.km(h), e.mib, TileLoader.grouped(e.files))
            } catch { line.textColor = NativeUi.orange; line.text = "\(error)" }
        }
        overlay.onChange = { [weak self] in self?.refreshTopoInfo() }
        let pdf = smallButton("Save as PDF", height: 44) { [weak self] in
            guard let self = self else { return }
            self.regionName = name.text ?? ""
            do { try self.savePdf(try bounds(), self.regionName.isBlank ? "Razorback map" : self.regionName) } catch { self.toast("\(error)") }
        }
        let download = smallButton("Download", primary: true, height: 44) { [weak self] in
            guard let self = self else { return }
            self.root.endEditing(true)
            if self.downloading { self.toast("A region is already downloading.", long: false); return }
            do {
                let b = try bounds()
                self.regionName = name.text ?? ""
                let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
                let title = self.regionName.isBlank ? "Region " + f.string(from: Date()) : self.regionName
                self.downloading = true; self.progressText = "Preparing…"; self.showProgress()
                try self.loader.downloadRegion(title, b, zoom(), base: self.regionBases[self.baseChoice], includeTopo: self.regionOverlays,
                                               progress: { [weak self] p in self?.progressText = p; self?.showProgress() }) { [weak self] in self?.downloadDone() }
            } catch { self.downloading = false; self.showProgress(); line.textColor = NativeUi.orange; line.text = "\(error)" }
        }
        pane.addArrangedSubview(checkRow("Magnetic grid on PDF", prefs.bool(forKey: "magneticGrid")) { [weak self] c in self?.prefs.set(c, forKey: "magneticGrid") })
        let buttons = pair(pdf, download); let buttonsWrap = UIView(); buttonsWrap.pin(buttons, top: 2, leading: 0, bottom: 0, trailing: 0)
        pane.addArrangedSubview(buttonsWrap)
        // The size, under the buttons.
        pane.addArrangedSubview(lineWrap)
        let toggle = ActionButton(type: .custom); toggle.setTitle("Coordinates ▸", for: .normal); toggle.titleLabel?.font = NativeUi.font(13)
        toggle.setTitleColor(NativeUi.ink, for: .normal); toggle.contentHorizontalAlignment = .leading; toggle.heightAnchor.constraint(equalToConstant: 36).isActive = true
        grid.isHidden = true
        toggle.action = { grid.isHidden.toggle(); toggle.setTitle(grid.isHidden ? "Coordinates ▸" : "Coordinates ▾", for: .normal) }
        pane.addArrangedSubview(toggle); pane.addArrangedSubview(grid)
        DispatchQueue.main.async { [weak self, weak overlay] in
            guard let self = self, let overlay = overlay else { return }
            overlay.layoutIfNeeded(); overlay.bottomInset = self.barInset
            if self.pageSize == OfflineUi.CUSTOM { overlay.page("A4", self.landscape); overlay.custom() } else { overlay.page(self.pageSize, self.landscape) }
            orientation.isEnabled = self.pageSize != OfflineUi.CUSTOM; orientation.alpha = self.pageSize == OfflineUi.CUSTOM ? 0.4 : 1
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
        let plan = try PrintPlan.plan(bounds, boxWidth / width * Double(pw), loader.printMaxZoom(base), dpi: PrintPlan.PDF_DPI, maxTiles: 1600, maxPixels: 64_000_000)
        let declination = prefs.bool(forKey: "magneticGrid") ? magnetic?.declination(latitude, cx * 360 - 180, MagneticModel.year(Int64(Date().timeIntervalSince1970 * 1000))) : nil
        let route = routes?.state.points ?? []
        let cancelled = Cancelled()
        let status = UIAlertController(title: "Save as PDF", message: "Preparing the map…", preferredStyle: .alert)
        status.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in cancelled.set() })
        presenter?.present(status, animated: true)
        let frameInfo = PrintPlan.Frame(cx: cx, cy: cy, width: width, height: height, bearing: bearing, widthMeters: widthMeters)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-export", isDirectory: true)
            let piecesDir = folder.appendingPathComponent("pieces", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let pieces = PrintRender.renderPieces(plan, { z, x, y in cancelled.value ? nil : loader.printTile(base, z, x, y) }, route, CGFloat(Double(plan.width) / (boxWidth / width * Double(pw)) * 2.2), piecesDir) { i, n in
                if i % 4 == 0 { DispatchQueue.main.async { status.message = String(format: "Preparing the map · %d%%", i * 100 / max(1, n)) } }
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
                status.dismiss(animated: true) {
                    guard let self = self else { return }
                    guard let url = file else { if !cancelled.value { self.toast("Could not prepare the map.") }; return }
                    self.pdfFile = url
                    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
                    picker.delegate = self
                    self.presenter?.present(picker, animated: true)
                }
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
    /// Height at the bottom covered by the panel (the frame stays above it).
    var bottomInset: CGFloat = 0 { didSet { setNeedsDisplay() } }
    private var dragging = -1
    private var lastSize = CGSize.zero
    init() { super.init(frame: .zero); backgroundColor = .clear; isOpaque = false; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError() }
    private var usable: Double { max(60, Double(bounds.height - bottomInset)) }
    func page(_ size: String, _ landscape: Bool) {
        let h = Double(bounds.height)
        guard h > 0 else { return }
        let b = PageFrame.pageFrame(size, landscape, Double(bounds.width), usable)
        box = [b[0], b[1] * usable / h, b[2], b[3] * usable / h]
        let p = PageFrame.paper(size)
        aspect = landscape ? p.1 / p.0 : p.0 / p.1
        setNeedsDisplay(); onChange()
    }
    func isCustom() -> Bool { aspect <= 0 }
    /// Custom size: keep the current frame; corners now resize it freely.
    func custom() { aspect = 0; clampToUsable(); setNeedsDisplay(); onChange() }
    private func clampToUsable() {
        let h = Double(bounds.height)
        if h <= 0 { return }
        let limit = min(0.94, usable / h)
        if box[3] > limit { let shift = box[3] - limit; box[3] = limit; box[1] = max(0.06, box[1] - shift) }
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
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { if let t = touches.first { dragging = handleAt(t.location(in: self)) } }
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
    struct Piece { let chunk: PrintPlan.Chunk; let file: URL }
    /// Draws [plan]'s map a piece at a time into JPEG files in [dir]; nil if cancelled or a
    /// piece could not be stored. [progress] counts tiles.
    static func renderPieces(_ plan: PrintPlan.Plan, _ fetch: @escaping (Int, Int, Int) -> Data?, _ route: [Coordinate], _ routeWidthPx: CGFloat, _ dir: URL, _ progress: (Int, Int) -> Bool) -> [Piece]? {
        let chunks = PrintPlan.chunks(plan), total = chunks.reduce(0) { $0 + $1.tiles.count }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var done = 0, out: [Piece] = []
        for (i, chunk) in chunks.enumerated() {
            let ok: Bool = autoreleasepool {
                guard let image = draw(plan, chunk, fetch, route, routeWidthPx, workers: 6, { progress(done + $0, total) }),
                      let jpeg = image.jpegData(compressionQuality: 0.9) else { return false }
                let file = dir.appendingPathComponent("piece-\(i).jpg")
                guard (try? jpeg.write(to: file)) != nil else { return false }
                out.append(Piece(chunk: chunk, file: file)); return true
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
                // Half a pixel of overlap hides seams between neighbours.
                let dst = CGRect(x: px(Double(t.x) / n) - 0.5, y: py(Double(t.y) / n) - 0.5,
                                 width: px(Double(t.x + 1) / n) - px(Double(t.x) / n) + 1, height: py(Double(t.y + 1) / n) - py(Double(t.y) / n) + 1)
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
                // An image read from its JPEG file is written into the PDF as that JPEG.
                guard let provider = CGDataProvider(url: piece.file as CFURL),
                      let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { continue }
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
                let font = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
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
            let font = UIFont.systemFont(ofSize: 6.5)
            let cw = NSAttributedString(string: credit, attributes: [.font: font]).size().width
            backing.setFill(); UIBezierPath(roundedRect: CGRect(x: w - 14 - cw, y: h - 17, width: cw + 8, height: 11), cornerRadius: 3).fill()
            text(credit, 6.5, UIColor(red: 70 / 255, green: 80 / 255, blue: 74 / 255, alpha: 1), bold: false, w - 10, h - 9, align: .right)
        }
    }
}
