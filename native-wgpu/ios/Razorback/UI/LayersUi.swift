import UIKit

/// The map layers panel (LayersUi.kt): base map cards, map detail, the topographic
/// overlays with their keys, and an Advanced tab. It opens in front of everything
/// (bottom bars and sheets included); a touch outside closes it and still reaches
/// what was touched.
final class LayersUi {
    private unowned let root: UIView
    private unowned let terrain: TerrainView
    private var loader: TileLoader { terrain.loader }
    private var settings: MapSettings { loader.mapSettings }
    private var overlay: UIView?
    private var panel: UIView?
    private var advanced = false
    private weak var scrollView: UIScrollView?
    private var dismissedAt = 0.0
    init(_ root: UIView, _ terrain: TerrainView) { self.root = root; self.terrain = terrain }

    @discardableResult func dismiss() -> Bool {
        guard let view = overlay else { return false }
        view.removeFromSuperview(); overlay = nil; panel = nil; dismissedAt = CACurrentMediaTime()
        return true
    }
    var isShown: Bool { overlay != nil }
    /// Toggles. A tap outside closes the panel; when that was the Layers button, it must not reopen it.
    func show() {
        if overlay != nil { dismiss(); return }
        if CACurrentMediaTime() - dismissedAt < 0.4 { return }
        render()
    }
    /// Every touch-down (before normal dispatch): outside the panel, it closes.
    func touchDown(_ point: CGPoint) {
        guard let p = panel else { return }
        if !p.bounds.contains(p.convert(point, from: root)) { dismiss() }
    }

    private func render() {
        let keepScroll = scrollView?.contentOffset
        if let old = overlay { old.removeFromSuperview() }
        let cover = PassThroughView()
        let panel = UIView()
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 12; panel.layer.borderWidth = 1; panel.layer.borderColor = NativeUi.line.cgColor
        panel.elevate(10)
        let column = NativeUi.column()
        panel.pin(column, top: 8, leading: 16, bottom: 12, trailing: 16)
        let heading = NativeUi.row()
        heading.addArrangedSubview(NativeUi.text("Map layers", 16, bold: true))
        let close = ActionButton(type: .system); close.setTitle("✕", for: .normal); close.titleLabel?.font = NativeUi.font(18); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close layers"; close.action = { [weak self] in self?.dismiss() }
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true; close.heightAnchor.constraint(equalToConstant: 44).isActive = true
        heading.addArrangedSubview(close)
        column.addArrangedSubview(heading)
        let tabs = UIStackView(); tabs.axis = .horizontal; tabs.distribution = .fillEqually
        for (label, flag) in [("Layers", false), ("Advanced", true)] {
            let tab = ActionButton(type: .custom)
            tab.setTitle(label, for: .normal); tab.titleLabel?.font = NativeUi.font(14)
            let on = advanced == flag
            tab.setTitleColor(on ? NativeUi.onInk : NativeUi.ink, for: .normal)
            tab.backgroundColor = on ? NativeUi.ink : .clear
            tab.layer.cornerRadius = 8; tab.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            tab.accessibilityTraits = on ? [.button, .selected] : .button
            tab.action = { [weak self] in guard let self = self, self.advanced != flag else { return }; self.advanced = flag; self.render() }
            tab.heightAnchor.constraint(equalToConstant: 36).isActive = true
            tabs.addArrangedSubview(tab)
        }
        column.addArrangedSubview(tabs)
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        column.addArrangedSubview(rule)
        let scroll = UIScrollView(); scroll.alwaysBounceVertical = true
        let content = NativeUi.column()
        scroll.pin(content, top: 0, leading: 0, bottom: 0, trailing: 0)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        column.addArrangedSubview(scroll)
        if advanced { advancedTab(content) } else { basic(content) }
        let width = min(296, root.bounds.width - 82)
        // As tall as its content, scrolling only when that is taller than the screen allows.
        cover.pin(panel, top: 52, trailing: 10, width: width, guide: cover.safeAreaLayoutGuide)
        panel.bottomAnchor.constraint(lessThanOrEqualTo: cover.safeAreaLayoutGuide.bottomAnchor, constant: -16).isActive = true
        let fit = scroll.heightAnchor.constraint(equalTo: content.heightAnchor); fit.priority = UILayoutPriority(749); fit.isActive = true  // below text compression (750): scroll, never squash
        cover.panel = panel
        root.pin(cover, top: 0, leading: 0, bottom: 0, trailing: 0)
        root.bringSubviewToFront(cover)
        if let offset = keepScroll { root.layoutIfNeeded(); scroll.contentOffset = offset }
        overlay = cover; self.panel = panel; scrollView = scroll
    }
    private func legend(_ parent: UIStackView, _ label: String) {
        let row = NativeUi.row(spacing: 8)
        row.addArrangedSubview(NativeUi.text(label, 14, bold: true))
        let line = UIView(); line.backgroundColor = NativeUi.line; line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        row.addArrangedSubview(line)
        let wrap = UIView(); wrap.pin(row, top: 14, leading: 0, bottom: 6, trailing: 0)
        parent.addArrangedSubview(wrap)
    }
    private func note(_ parent: UIStackView, _ text: String, _ size: CGFloat = 13, top: CGFloat = 0, bottom: CGFloat = 0) {
        let wrap = UIView(); wrap.pin(NativeUi.text(text, size, color: NativeUi.muted), top: top, leading: 0, bottom: bottom, trailing: 0)
        parent.addArrangedSubview(wrap)
    }
    /// Capacitor's ".setting" row: label on the left, checkbox on the right.
    private func check(_ parent: UIStackView, _ label: String, _ value: Bool, key: ((CGContext, CGRect) -> Void)? = nil, _ change: @escaping (Bool) -> Void) {
        let box = CheckBox(); box.isChecked = value; box.accessibilityLabel = label; box.onChange = change
        let row = TapRow { box.toggle() }
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        let line = NativeUi.row(spacing: 6)
        if let k = key { let v = DrawnView(k); v.widthAnchor.constraint(equalToConstant: 22).isActive = true; v.heightAnchor.constraint(equalToConstant: 14).isActive = true; line.addArrangedSubview(v) }
        let text = NativeUi.text(label, 14); text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // The boxes line up at the right edge (a fixed width; long labels wrap).
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        box.widthAnchor.constraint(equalToConstant: 48).isActive = true
        line.addArrangedSubview(text); line.addArrangedSubview(box)
        row.pin(line, top: 0, leading: 0, bottom: 0, trailing: 0)
        parent.addArrangedSubview(row)
    }
    private func slider(_ parent: UIStackView, _ label: String, _ max: Int, _ value: Int, release: Bool = false, _ format: @escaping (Int) -> String = { String($0) }, _ change: @escaping (Int) -> Void) {
        let row = NativeUi.row()
        let name = NativeUi.text(label, 14); name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let shown = NativeUi.text(format(value), 14)
        shown.setContentHuggingPriority(.required, for: .horizontal); shown.textAlignment = .right
        row.addArrangedSubview(name); row.addArrangedSubview(shown)
        let wrap = UIView(); wrap.pin(row, top: 10, leading: 0, bottom: 0, trailing: 0)
        parent.addArrangedSubview(wrap)
        let bar = StepSlider(max, value) { v, done in shown.text = format(v); if !release || done { change(v) } }
        bar.accessibilityLabel = label
        bar.heightAnchor.constraint(equalToConstant: 40).isActive = true
        parent.addArrangedSubview(bar)
    }
    private func link(_ parent: UIStackView, _ text: String, _ action: @escaping () -> Void) {
        let b = ActionButton(type: .custom)
        b.setAttributedTitle(NSAttributedString(string: text, attributes: [.font: NativeUi.font(14), .foregroundColor: NativeUi.greenLink, .underlineStyle: NSUnderlineStyle.single.rawValue]), for: .normal)
        b.contentHorizontalAlignment = .leading; b.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        b.action = action
        parent.addArrangedSubview(b)
    }
    /// The base map cards' swatches: aerial greens, or NZ Topo's contours on paper.
    private static func swatch(_ topo: Bool) -> UIView {
        if !topo {
            let v = GradientView([NativeUi.rgb(122, 134, 96), NativeUi.rgb(83, 104, 74), NativeUi.rgb(35, 61, 52)])
            v.layer.cornerRadius = 4; v.clipsToBounds = true
            return v
        }
        return DrawnView { c, b in
            c.addPath(UIBezierPath(roundedRect: b, cornerRadius: 4).cgPath); c.setFillColor(NativeUi.rgb(236, 234, 214).cgColor); c.fillPath()
            c.setStrokeColor(NativeUi.rgb(196, 190, 160).cgColor); c.setLineWidth(1)
            for i in 1...5 { let w = b.width * 0.13 * CGFloat(i), h = b.height * 0.13 * CGFloat(i)
                c.strokeEllipse(in: CGRect(x: b.midX - w, y: b.midY - h * 0.6, width: 2 * w, height: 1.2 * h)) }
        }
    }
    private func basic(_ parent: UIStackView) {
        let state = settings.state
        let bases = UIStackView(); bases.axis = .horizontal; bases.spacing = 6; bases.distribution = .fillEqually; bases.alignment = .top
        for (label, mode) in [("LINZ aerial", MapSettings.Base.LINZ), ("Satellite", .SATELLITE), ("NZ Topo · 2D", .TOPO)] {
            let selected = state.base == mode
            let card = TapRow { [weak self] in self?.settings.change { var s = $0; s.base = mode; return s }; self?.render() }
            card.backgroundColor = NativeUi.surface; card.layer.cornerRadius = 8
            card.layer.borderWidth = selected ? 2 : 1; card.layer.borderColor = (selected ? NativeUi.ink : NativeUi.line).cgColor
            card.accessibilityLabel = label; card.isAccessibilityElement = true; card.accessibilityTraits = selected ? [.button, .selected] : .button
            let inner = NativeUi.column()
            let sw = LayersUi.swatch(mode == .TOPO); sw.heightAnchor.constraint(equalToConstant: 32).isActive = true
            inner.addArrangedSubview(sw)
            let name = NativeUi.text(label, 13); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
            let nameWrap = UIView(); nameWrap.pin(name, top: 6, leading: 0, bottom: 0, trailing: 0)
            inner.addArrangedSubview(nameWrap)
            card.pin(inner, top: 6, leading: 6, bottom: 6, trailing: 6)
            bases.addArrangedSubview(card)
        }
        let basesWrap = UIView(); basesWrap.pin(bases, top: 12, leading: 0, bottom: 0, trailing: 0)
        parent.addArrangedSubview(basesWrap)
        // The map and its overlays only; detail, relief and the Topo50 zoom are under Advanced.
        legend(parent, "Overlays")
        func set(_ f: @escaping (inout MapSettings.State, Bool) -> Void) -> (Bool) -> Void { { [weak self] v in self?.settings.change { var s = $0; f(&s, v); return s } } }
        check(parent, "Roads & road names", state.roads, set { $0.roads = $1 })
        check(parent, "Place, peak & water names", state.names, set { $0.names = $1; $0.peaks = $1 })
        check(parent, "Mapped walking tracks", state.tracks, key: LayersUi.trackKey, set { $0.tracks = $1 })
        check(parent, "Huts & bivouacs", state.huts, key: LayersUi.hutKey, set { $0.huts = $1 })
        check(parent, "Contour lines & heights", state.contours, set { $0.contours = $1 })
        check(parent, "Hunting permit areas", state.hunting, key: LayersUi.huntingKey, set { $0.hunting = $1 })
        check(parent, "Te Araroa", state.teAraroa, key: LayersUi.teAraroaKey, set { $0.teAraroa = $1 })
        check(parent, "My waypoints", state.waypoints, key: LayersUi.waypointKey, set { $0.waypoints = $1 })
        legend(parent, "Snow & avalanche")
        check(parent, "Slope angle (avalanche terrain)", state.slope, key: LayersUi.stripes(LayersUi.SLOPE_COLOURS), set { $0.slope = $1 })
        check(parent, "Avalanche advisory (today's danger)", state.avalanche, key: LayersUi.stripes(Array(Avalanche.COLOURS[1...5])), set { $0.avalanche = $1 })
        note(parent, "Slopes of 30–45° are where most avalanches start. The advisory is the NZ Avalanche Advisory's (avalanche.net.nz), in season. Neither replaces training and your own judgement.", 12, top: 4, bottom: 4)
    }
    /// terrain.wgsl's slope bands: 27–29°, 30–31°, 32–34°, 35–45°, 46–50°, 51°+.
    static let SLOPE_COLOURS: [Int32] = [Int32(bitPattern: 0xffe8e86a), Int32(bitPattern: 0xfff5c842), Int32(bitPattern: 0xfff39a2b), Int32(bitPattern: 0xffe0412b), Int32(bitPattern: 0xff8e3fa8), Int32(bitPattern: 0xff2d3a8c)]
    /// A key strip of colours (slope bands, danger ratings).
    static func stripes(_ colours: [Int32]) -> (CGContext, CGRect) -> Void {
        { c, b in
            let h: CGFloat = 10, top = b.midY - h / 2, w = b.width / CGFloat(colours.count)
            for (i, v) in colours.enumerated() { c.setFillColor(NativeUi.argb(v).cgColor); c.fill(CGRect(x: b.minX + CGFloat(i) * w, y: top, width: w, height: h)) }
        }
    }
    /// A small orange teardrop, as the waypoint pins.
    static let waypointKey: (CGContext, CGRect) -> Void = { c, b in
        let r: CGFloat = 5, cx = b.minX + r + 2, cy = b.midY - r * 0.4
        c.setFillColor(NativeUi.argb(Waypoint.COLOURS[4]).cgColor)
        c.move(to: CGPoint(x: cx, y: cy + r * 2.1)); c.addLine(to: CGPoint(x: cx - r * 0.7, y: cy + r * 0.6)); c.addLine(to: CGPoint(x: cx + r * 0.7, y: cy + r * 0.6)); c.closePath(); c.fillPath()
        c.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        c.setFillColor(UIColor.white.cgColor); c.fillEllipse(in: CGRect(x: cx - r * 0.4, y: cy - r * 0.4, width: r * 0.8, height: r * 0.8))
    }
    /// The slope bands, on the map above the scale bar while slope shading is on.
    private var slopeKeyView: UIView?
    func slopeKey(_ on: Bool) {
        slopeKeyView?.removeFromSuperview(); slopeKeyView = nil
        guard on else { return }
        let row = NativeUi.row(spacing: 2)
        for (i, label) in ["27°", "30°", "32°", "35°", "46°", "51°"].enumerated() {
            if i > 0 { row.setCustomSpacing(5, after: row.arrangedSubviews.last!) }
            let sw = UIView(); sw.backgroundColor = NativeUi.argb(LayersUi.SLOPE_COLOURS[i])
            sw.widthAnchor.constraint(equalToConstant: 9).isActive = true; sw.heightAnchor.constraint(equalToConstant: 9).isActive = true
            row.addArrangedSubview(sw); row.addArrangedSubview(NativeUi.text(label, 10.5))
        }
        let key = UIView(); key.backgroundColor = NativeUi.glass; key.layer.cornerRadius = 12; key.isUserInteractionEnabled = false
        key.pin(row, top: 4, leading: 8, bottom: 4, trailing: 8)
        key.isAccessibilityElement = true; key.accessibilityLabel = "Slope angle: yellow 27 to 29 degrees, through orange and red, to purple and blue 46 degrees and steeper"
        root.insertSubview(key, at: min(1, root.subviews.count))
        key.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([key.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                                     key.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -40)])
        slopeKeyView = key
    }
    /// Where NZ Topo changes from Topo250 to the detailed Topo50: a map zoom, in half steps; applied on release.
    private func topoSwitch(_ parent: UIStackView, _ state: MapSettings.State) {
        let auto = TopoLayers.defaultSwitch(Double(UIScreen.main.scale))
        func shown(_ v: Float, _ isAuto: Bool) -> String { String(format: "%.1f", v) + (isAuto ? " (LINZ)" : "") }
        let current = state.topoSwitch.isFinite ? state.topoSwitch : auto
        let steps = Int((TopoLayers.MAX_SWITCH - TopoLayers.MIN_SWITCH) * 2)
        func at(_ p: Int) -> Float { TopoLayers.MIN_SWITCH + Float(p) / 2 }
        let row = NativeUi.row()
        let name = NativeUi.text("Topo50 from zoom", 14); name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let value = NativeUi.text(shown(current, !state.topoSwitch.isFinite), 14)
        value.setContentHuggingPriority(.required, for: .horizontal); value.textAlignment = .right
        row.addArrangedSubview(name); row.addArrangedSubview(value)
        let wrap = UIView(); wrap.pin(row, top: 12, leading: 0, bottom: 0, trailing: 0); parent.addArrangedSubview(wrap)
        let start = Int(((current.coerceIn(TopoLayers.MIN_SWITCH, TopoLayers.MAX_SWITCH) - TopoLayers.MIN_SWITCH) * 2).rounded())
        let bar = StepSlider(steps, start) { [weak self] v, done in
            value.text = shown(at(v), false)
            if done { self?.settings.change { var s = $0; s.topoSwitch = at(v); return s }; self?.render() }
        }
        bar.accessibilityLabel = "Zoom where Topo50 replaces Topo250"; bar.heightAnchor.constraint(equalToConstant: 40).isActive = true
        parent.addArrangedSubview(bar)
        note(parent, String(format: "Lower shows the detailed 1:50,000 map further out; higher keeps the 1:250,000 overview longer. The map is at zoom %.1f.", terrain.pose.zoom))
        if state.topoSwitch.isFinite { link(parent, "Reset to LINZ's") { [weak self] in self?.settings.change { var s = $0; s.topoSwitch = .nan; return s }; self?.render() } }
    }
    /// Capacitor legend keys: dashed orange track, ochre hut dot, blaze-orange outline, the trail's red line.
    static let trackKey: (CGContext, CGRect) -> Void = { c, b in
        let y = b.midY, w = b.width / 5
        c.setStrokeColor(NativeUi.rgb(201, 122, 46).cgColor); c.setLineWidth(2)
        c.move(to: CGPoint(x: b.minX, y: y)); c.addLine(to: CGPoint(x: b.minX + w * 2, y: y)); c.move(to: CGPoint(x: b.minX + w * 3, y: y)); c.addLine(to: CGPoint(x: b.minX + w * 5, y: y)); c.strokePath()
    }
    static let huntingKey: (CGContext, CGRect) -> Void = { c, b in
        c.setStrokeColor(NativeUi.argb(MapLayerRules.HUNTING_LINE).cgColor); c.setLineWidth(2); c.setLineDash(phase: 0, lengths: [4, 2])
        c.addPath(UIBezierPath(roundedRect: b.insetBy(dx: 2, dy: 2), cornerRadius: 2).cgPath); c.strokePath()
    }
    static let teAraroaKey: (CGContext, CGRect) -> Void = { c, b in
        let y = b.midY, a = b.minX + 2, e = b.maxX - 2
        c.setLineCap(.round)
        c.setStrokeColor(NativeUi.argb(MapLayerRules.TA_HALO).cgColor); c.setLineWidth(4); c.move(to: CGPoint(x: a, y: y)); c.addLine(to: CGPoint(x: e, y: y)); c.strokePath()
        c.setStrokeColor(NativeUi.argb(MapLayerRules.TA_LINE).cgColor); c.setLineWidth(2); c.move(to: CGPoint(x: a, y: y)); c.addLine(to: CGPoint(x: e, y: y)); c.strokePath()
    }
    static let hutKey: (CGContext, CGRect) -> Void = { c, b in
        let r: CGFloat = 5, cx = b.minX + r + 1, cy = b.midY, dot = CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)
        c.setFillColor(NativeUi.rgb(196, 160, 58).cgColor); c.fillEllipse(in: dot)
        c.setStrokeColor(NativeUi.rgb(60, 60, 40).cgColor); c.setLineWidth(1); c.strokeEllipse(in: dot)
    }
    /// Only what is worth changing: everything else keeps its tested default.
    /// The stored-detail colours (Little to Detailed), on the map above the scale bar while
    /// Show stored map detail is on.
    private var coverageKeyView: UIView?
    func coverageKey(_ on: Bool) {
        coverageKeyView?.removeFromSuperview(); coverageKeyView = nil
        guard on else { return }
        let row = NativeUi.row(spacing: 6)
        row.addArrangedSubview(NativeUi.text("Little", 11))
        let bar = GradientView(([-1] + Array(10...17)).map { OfflineUi.color(CacheCoverage.color($0)) })
        (bar.layer as? CAGradientLayer)?.startPoint = CGPoint(x: 0, y: 0.5); (bar.layer as? CAGradientLayer)?.endPoint = CGPoint(x: 1, y: 0.5)
        bar.layer.cornerRadius = 3; bar.clipsToBounds = true
        bar.widthAnchor.constraint(equalToConstant: 96).isActive = true; bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        row.addArrangedSubview(bar)
        row.addArrangedSubview(NativeUi.text("Detailed", 11))
        let key = UIView(); key.backgroundColor = NativeUi.glass; key.layer.cornerRadius = 12; key.isUserInteractionEnabled = false
        key.pin(row, top: 4, leading: 8, bottom: 4, trailing: 8)
        key.isAccessibilityElement = true; key.accessibilityLabel = "Stored map detail: red little, through yellow, to green detailed"
        // Just above the map: bars and menus stay in front of it.
        root.insertSubview(key, at: min(1, root.subviews.count))
        key.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([key.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                                     key.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -40)])
        coverageKeyView = key
    }
    private func advancedTab(_ parent: UIStackView) {
        let state = settings.state
        let loader = terrain.loader
        parent.addArrangedSubview(NativeUi.space(6))
        func set(_ f: @escaping (inout MapSettings.State, Bool) -> Void) -> (Bool) -> Void { { [weak self] v in self?.settings.change { var s = $0; f(&s, v); return s } } }
        // Theme: automatic follows the phone; the map's sky follows the theme.
        legend(parent, "Theme")
        let themes = NativeUi.row(spacing: 6); themes.distribution = .fillEqually
        for (i, label) in ["Automatic", "Light", "Dark"].enumerated() {
            let b = NativeUi.button(label, primary: i == Theme.choice) { [weak self] in Theme.choice = i; Theme.apply(self?.root.window); self?.render() }
            b.accessibilityLabel = "Theme: \(label)"; b.heightAnchor.constraint(equalToConstant: 40).isActive = true
            themes.addArrangedSubview(b)
        }
        parent.addArrangedSubview(themes)
        legend(parent, "Map detail")
        let times: (Int) -> String = { String(format: "%.1f×", DetailPolicy.multiplier($0)) }
        slider(parent, "Imagery detail", DetailPolicy.MAX, loader.imageryDetail, times) { [weak self] in self?.loader.detail(false, $0) }
        slider(parent, "Terrain detail", DetailPolicy.MAX, loader.terrainDetail, times) { [weak self] in self?.loader.detail(true, $0) }
        slider(parent, "Terrain relief", 10, Int((state.relief - 1) * 10), { String(format: "%.1f×", 1 + Float($0) / 10) }) { [weak self] v in
            self?.settings.change { var s = $0; s.relief = 1 + Float(v) / 10; return s } }
        topoSwitch(parent, state)
        parent.addArrangedSubview(NativeUi.divider())
        check(parent, "Imagery source borders", state.borders, set { $0.borders = $1 })
        check(parent, "Show stored map detail", loader.cacheCoverage) { [weak self] in loader.cacheCoverage($0); self?.coverageKey($0) }
        check(parent, "Downloaded maps only", loader.offlineOnly) { loader.offlineOnly($0) }
        check(parent, "Power saving", terrain.powerSaving) { [weak self] in self?.terrain.powerSaving = $0 }
        slider(parent, "Automatic disk cache", 1000, loader.automaticCacheMiB, release: true, { "\($0) MiB" }) { loader.automaticCacheMiB($0) }
        parent.addArrangedSubview(NativeUi.divider())
        parent.addArrangedSubview(NativeUi.button("About & licences") { [weak self] in self?.about() })
        parent.addArrangedSubview(NativeUi.text("LINZ topographic data · CC BY 4.0. Mapped tracks and huts are not a condition or availability report.", 11))
    }
    /// Opens the offline maps bar (OfflineUi.startRegion).
    var onOffline: () -> Void = {}
    private func about() {
        let notice = MapViewController.assets.text("licenses/maplibre-gl-js.txt") ?? ""
        let box = NativeUi.column()
        box.addArrangedSubview(NativeUi.text("Razorback Maps\n3D topo maps and route planner for New Zealand · razorbackmaps.co.nz\n\nLINZ imagery, elevation and topographic data · CC BY 4.0. Esri World Imagery and contributors. Hunting permit areas, track summaries and huts: Department of Conservation · CC BY 4.0, shown live from DOC; a guide only.\n\nMapLibre adaptation notice:\n" + notice, 12))
        Popups.dialog("About Razorback Maps", view: box, scroll: true)
    }
}

/// A view that lets touches through except on its [panel] (the layers' holder).
final class PassThroughView: UIView {
    weak var panel: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
/// A tappable row (Android's clickable LinearLayout with a ripple).
final class TapRow: UIControl {
    private let tap: () -> Void
    init(_ tap: @escaping () -> Void) { self.tap = tap; super.init(frame: .zero); addTarget(self, action: #selector(run), for: .touchUpInside) }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { tap() }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
    /// Touches on the row's plain content (labels, stacks, images) are the row's: a
    /// stack view on top would otherwise take them and the row would never be tapped.
    /// Controls and views with their own gestures inside keep theirs.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        var v: UIView? = hit
        while let x = v, x !== self {
            if x is UIControl || x is UIScrollView || !(x.gestureRecognizers ?? []).isEmpty { return hit }
            v = x.superview
        }
        return self
    }
}
/// A slider in whole steps (Android's SeekBar): [change] on every step, [done] on release.
final class StepSlider: UISlider {
    private let change: (Int, Bool) -> Void
    private var last: Int
    init(_ max: Int, _ value: Int, _ change: @escaping (Int, Bool) -> Void) {
        self.change = change; last = value
        super.init(frame: .zero)
        minimumValue = 0; maximumValue = Float(max); self.value = Float(value)
        // Android's SeekBar: a thin track and a round ink thumb (not iOS's large glass thumb).
        restyle()
        addTarget(self, action: #selector(moved), for: .valueChanged)
        addTarget(self, action: #selector(released), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Images drawn in the current theme's colours (redrawn when light/dark changes).
    private func restyle() {
        traitCollection.performAsCurrent {
            let ink = NativeUi.ink.resolvedColor(with: traitCollection), line = NativeUi.line.resolvedColor(with: traitCollection)
            let thumb = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { _ in
                ink.setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 12, height: 12)).fill()
            }
            func track(_ color: UIColor) -> UIImage {
                UIGraphicsImageRenderer(size: CGSize(width: 3, height: 2)).image { _ in
                    color.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 3, height: 2))
                }.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 1, bottom: 0, right: 1))
            }
            setThumbImage(thumb, for: .normal); setThumbImage(thumb, for: .highlighted)
            setMinimumTrackImage(track(ink), for: .normal); setMaximumTrackImage(track(line), for: .normal)
        }
    }
    /// Android's SeekBar keeps 16 dp at each end, so the thumb is never cut off.
    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let r = super.trackRect(forBounds: bounds); return CGRect(x: bounds.minX + 16, y: r.minY, width: bounds.width - 32, height: r.height)
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { restyle() }
    }
    @objc private func moved() { let v = Int(value.rounded()); if v != last { last = v; change(v, false) } }
    @objc private func released() { let v = Int(value.rounded()); value = Float(v); last = v; change(v, true) }
}
/// A diagonal gradient (top left to bottom right).
final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    init(_ colors: [UIColor]) {
        super.init(frame: .zero)
        let g = layer as! CAGradientLayer
        g.colors = colors.map { $0.cgColor }; g.startPoint = CGPoint(x: 0, y: 0); g.endPoint = CGPoint(x: 1, y: 1)
    }
    required init?(coder: NSCoder) { fatalError() }
}
