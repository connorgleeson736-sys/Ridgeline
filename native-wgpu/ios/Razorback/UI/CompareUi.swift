import UIKit

/// Compare (Compare.kt, as the website's compare.js): the elevation profiles of walks, tracks,
/// Te Araroa sections and routes, or sections of them, on one distance and height scale, with
/// their figures side by side. What is compared is kept on the phone.
enum CompareStore {
    struct Item: Equatable {
        let id: String, name: String, kind: String, points: [Coordinate], a: Double?, b: Double?
        var section: (Double, Double)? { if let a = a, let b = b { return (a, b) }; return nil }
    }
    static let MAX = 6
    static let MIN_SECTION = 60.0
    static let COLOURS: [UIColor] = [NativeUi.rgb(192, 97, 47), NativeUi.rgb(47, 111, 209), NativeUi.rgb(46, 154, 91),
                                     NativeUi.rgb(138, 79, 200), NativeUi.rgb(196, 62, 120), NativeUi.rgb(40, 150, 160)]
    static func colour(_ i: Int) -> UIColor { COLOURS[i % COLOURS.count] }
    private static var listeners: [(Int, () -> Void)] = []
    private static var nextListener = 0
    /// Called on every change; returns a token for [unlisten].
    @discardableResult static func listen(_ l: @escaping () -> Void) -> Int { nextListener += 1; listeners.append((nextListener, l)); return nextListener }
    static func unlisten(_ token: Int) { listeners.removeAll { $0.0 == token } }
    private static func changed() { for (_, l) in listeners { l() } }
    private static let key = "compareItems"
    static func items() -> [Item] {
        guard let text = UserDefaults.standard.string(forKey: key), let data = text.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list.compactMap { o in
            guard let id = o["id"] as? String, let raw = o["points"] as? [[Double]] else { return nil }
            let points = raw.compactMap { $0.count >= 2 ? Coordinate($0[0], $0[1]) : nil }
            if points.count < 2 { return nil }
            return Item(id: id, name: o["name"] as? String ?? "Track", kind: o["kind"] as? String ?? "Track", points: points, a: o["a"] as? Double, b: o["b"] as? Double)
        }
    }
    static var count: Int { items().count }
    static func save(_ list: [Item]) {
        let out: [[String: Any]] = list.prefix(MAX).map { it in
            var o: [String: Any] = ["id": it.id, "name": it.name, "kind": it.kind, "points": it.points.map { [$0.longitude, $0.latitude] }]
            if let a = it.a, let b = it.b { o["a"] = a; o["b"] = b }
            return o
        }
        if let data = try? JSONSerialization.data(withJSONObject: out), let text = String(data: data, encoding: .utf8) { UserDefaults.standard.set(text, forKey: key) }
        changed()
    }
    /// At most ~1500 points kept (a long Te Araroa section has many more).
    static func thin(_ line: [Coordinate]) -> [Coordinate] {
        let step = max(1, Int(ceil(Double(line.count) / 1500)))
        var out = line.enumerated().filter { $0.offset % step == 0 }.map { $0.element }
        if let last = line.last, out.last != last { out.append(last) }
        return out
    }
    enum Added { case added, already, full }
    static func add(_ name: String, _ kind: String, _ line: [Coordinate], _ range: (Double, Double)?) -> Added {
        var list = items()
        // A and B as dragged: B before A runs the section in reverse.
        let r = range.flatMap { abs($0.1 - $0.0) >= MIN_SECTION ? ($0.0, $0.1) : nil }
        let points = thin(line)
        if list.contains(where: { $0.name == name && $0.points.count == points.count && $0.points.first == points.first && $0.a == r?.0 && $0.b == r?.1 }) { return .already }
        if list.count >= MAX { return .full }
        list.append(Item(id: String(UUID().uuidString.prefix(8)).lowercased(), name: name, kind: kind, points: points, a: r?.0, b: r?.1))
        save(list); return .added
    }
    static func remove(_ id: String) { save(items().filter { $0.id != id }) }
    static func setSection(_ id: String, _ a: Double?, _ b: Double?) {
        save(items().map { it in
            guard it.id == id else { return it }
            let r: (Double, Double)? = { if let a = a, let b = b { return (a.rounded(), b.rounded()) }; return nil }()
            return Item(id: it.id, name: it.name, kind: it.kind, points: it.points, a: r?.0, b: r?.1)
        })
    }
    static func clear() { save([]) }
    /// The samples of [range] of a line's profile, measured from A: with B before A, run in reverse.
    static func part(_ samples: [NativeGeo.ProfilePoint], _ range: (Double, Double)?) -> [NativeGeo.ProfilePoint] {
        guard let (from, to) = range else { return samples }
        let a = min(from, to), b = max(from, to)
        guard samples.count >= 2, let first = NativeGeo.profileAt(samples, a), let last = NativeGeo.profileAt(samples, b) else { return samples }
        let forward = [first] + samples.filter { $0.distance > a && $0.distance < b } + [last]
        return (from > to ? Array(forward.reversed()) : forward)
            .map { NativeGeo.ProfilePoint(point: $0.point, distance: abs($0.distance - from), height: $0.height) }
    }
    /// A sheet's Compare button text: "Compare" or "Compare section", with how many are compared.
    static func label(section: Bool) -> String {
        let n = count, label = section ? "Compare section" : "Compare"
        return n > 0 ? "\(label)  ·  \(n)" : label
    }
    private static let grouping: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_NZ"); f.maximumFractionDigits = 0; return f
    }()
    /// Whole metres with thousands commas ("1,204"; never "-0").
    static func comma(_ v: Double) -> String { let r = v.rounded(); return grouping.string(from: NSNumber(value: r == 0 ? 0 : r)) ?? "\(Int(r))" }
}

/// Every compared profile on one scale: overlaid, with the same distance and height axes;
/// touch or drag to read each height (and grade) at the same distance; pinch to zoom,
/// double-tap to show all.
final class CompareChartView: UIView {
    struct Series { let name: String; let colour: UIColor; let samples: [NativeGeo.ProfilePoint] }
    private var series: [Series] = []
    var align = false { didSet { setNeedsDisplay() } }
    var onInspect: (Double?) -> Void = { _ in }
    private var cursor: Double?
    private var v0 = 0.0, v1 = 0.0
    private var touches: [UITouch] = []
    private var pinching = false, anchorA = 0.0, anchorB = 0.0, lastTapAt = 0.0, lastTapX: CGFloat = 0
    /// A drag is the graph's once it moves sideways; up or down it scrolls the bar (the scroll takes it).
    private var downAt: CGPoint = .zero, held = false
    private var left: CGFloat { 44 }
    private var right: CGFloat { max(left + 1, bounds.width - 12) }
    private var top: CGFloat { 22 }
    private var bottom: CGFloat { max(top + 1, bounds.height - 30) }
    var total: Double { max(1, series.map { $0.samples.last?.distance ?? 0 }.max() ?? 1) }
    private var zoomed: Bool { v1 > v0 }
    private var lo: Double { zoomed ? v0 : 0 }
    private var hi: Double { zoomed ? v1 : total }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = NativeUi.paper; isMultipleTouchEnabled = true; contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Elevation profiles on one scale. Touch to read each height at the same distance; pinch to zoom, double-tap to show all."
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ value: [Series]) { series = value; if zoomed && v1 > total { v0 = 0; v1 = 0 }; setNeedsDisplay() }
    private func distanceAt(_ px: CGFloat) -> Double { lo + Double(((px - left) / (right - left)).coerceIn(0, 1)) * (hi - lo) }
    private func base(_ s: Series) -> Double { align ? (s.samples.first { $0.height != nil }?.height ?? 0) : 0 }
    private func heightAt(_ s: [NativeGeo.ProfilePoint], _ d: Double) -> Double? {
        guard let first = s.first, let last = s.last, d >= first.distance, d <= last.distance else { return nil }
        return NativeGeo.profileAt(s, d)?.height
    }
    private func attributes(_ size: CGFloat, _ color: UIColor) -> [NSAttributedString.Key: Any] { [.font: NativeUi.font(size), .foregroundColor: color] }
    /// Draws [text] centred vertically on [y]; [align] places it from [x].
    private func put(_ text: String, _ size: CGFloat, _ color: UIColor, _ x: CGFloat, _ y: CGFloat, _ align: NSTextAlignment = .left) {
        let a = attributes(size, color), s = (text as NSString).size(withAttributes: a)
        let ox = align == .center ? x - s.width / 2 : align == .right ? x - s.width : x
        (text as NSString).draw(at: CGPoint(x: ox, y: y - s.height / 2), withAttributes: a)
    }
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        NativeUi.paper.setFill(); c.fill(bounds)
        let lo = self.lo, hi = self.hi, left = self.left, right = self.right, top = self.top, bottom = self.bottom
        put(align ? "Height gained (m)" : "Elevation (m)", 10, NativeUi.muted, left, 9)
        let km = total >= 1000
        put(km ? "Distance (km)" : "Distance (m)", 10, NativeUi.muted, (left + right) / 2, bounds.height - 8, .center)
        let shown = series.filter { $0.samples.contains { $0.height != nil } }
        if shown.isEmpty { put(series.isEmpty ? "Nothing to compare yet" : "Getting the heights…", 12, NativeUi.muted, bounds.midX, bounds.midY, .center); return }
        var low0 = Double.greatestFiniteMagnitude, high0 = -Double.greatestFiniteMagnitude
        for s in shown { let o = base(s); for p in s.samples { guard let h = p.height, p.distance >= lo, p.distance <= hi else { continue }; low0 = min(low0, h - o); high0 = max(high0, h - o) } }
        if low0 > high0 { low0 = 0; high0 = 1 }
        let pad = max(15, (high0 - low0) * 0.06), low = low0 - pad, high = high0 + pad, hStep = Axis.step(high - low, 4)
        func x(_ d: Double) -> CGFloat { left + CGFloat((d - lo) / max(1e-6, hi - lo)) * (right - left) }
        func y(_ h: Double) -> CGFloat { bottom - CGFloat((h - low) / (high - low)) * (bottom - top) }
        // Grid and axes.
        c.saveGState(); c.setLineWidth(0.7); c.setLineDash(phase: 0, lengths: [3, 4]); NativeUi.line.setStroke()
        var h = ceil(low / hStep) * hStep
        while h <= high + 1e-6 {
            let yy = y(h); c.move(to: CGPoint(x: left, y: yy)); c.addLine(to: CGPoint(x: right, y: yy)); c.strokePath()
            put((align && h > 0.5 ? "+" : "") + CompareStore.comma(h), 10, NativeUi.muted, left - 6, yy, .right); h += hStep
        }
        c.restoreGState()
        let dStep = Axis.step(hi - lo, max(2, min(5, Int((right - left) / 70))))
        var d = ceil(lo / dStep) * dStep
        while d <= hi + 1e-6 {
            let label = km ? Axis.kilometres(d, dStep) : "\(Int(d.rounded()))"
            put(label, 10, NativeUi.muted, x(d), bottom + 12, .center); d += dStep
        }
        NativeUi.rgb(167, 178, 168).setStroke(); c.setLineWidth(0.7)
        c.move(to: CGPoint(x: left, y: bottom)); c.addLine(to: CGPoint(x: right, y: bottom)); c.move(to: CGPoint(x: left, y: top)); c.addLine(to: CGPoint(x: left, y: bottom)); c.strokePath()
        c.saveGState(); c.clip(to: CGRect(x: left, y: top - 2, width: right + 2 - left, height: bottom - top + 2))
        for s in shown {
            let o = base(s), path = CGMutablePath(), fill = CGMutablePath()
            var pen = false, lastX: CGFloat = 0
            for p in RouteProfile.chartSamples(s.samples) {
                guard let ph = p.height else { if pen { fill.addLine(to: CGPoint(x: lastX, y: bottom)); fill.closeSubpath() }; pen = false; continue }
                let pt = CGPoint(x: x(p.distance), y: y(ph - o))
                if pen { path.addLine(to: pt); fill.addLine(to: pt) } else { path.move(to: pt); fill.move(to: CGPoint(x: pt.x, y: bottom)); fill.addLine(to: pt) }
                lastX = pt.x; pen = true
            }
            if pen { fill.addLine(to: CGPoint(x: lastX, y: bottom)); fill.closeSubpath() }
            if shown.count == 1 { s.colour.withAlphaComponent(0.15).setFill(); c.addPath(fill); c.fillPath() }
            s.colour.setStroke(); c.setLineWidth(2); c.setLineJoin(.round); c.addPath(path); c.strokePath()
        }
        c.restoreGState()
        // The readout: the line and a dot on each; the figures go to the strip under the graph.
        guard let at = cursor, at >= lo, at <= hi else { readout(nil, []); return }
        let px = x(at)
        NativeUi.ink.setStroke(); c.setLineWidth(1); c.move(to: CGPoint(x: px, y: top)); c.addLine(to: CGPoint(x: px, y: bottom)); c.strokePath()
        var rows: [Readout] = []
        for s in shown {
            let ph = heightAt(s.samples, at), o = base(s)
            if let ph = ph {
                let dot = CGRect(x: px - 4.5, y: y(ph - o) - 4.5, width: 9, height: 9)
                s.colour.setFill(); c.fillEllipse(in: dot); NativeUi.paper.setStroke(); c.setLineWidth(1.5); c.strokeEllipse(in: dot)
            }
            let g = ph == nil ? nil : NativeGeo.grade(s.samples, at)
            var height = "ended", grade = ""
            if let ph = ph { height = (align ? (ph - o >= 0 ? "+" : "") + CompareStore.comma(ph - o) : CompareStore.comma(ph)) + " m" }
            if let g = g { let n = Int(g.rounded()); grade = (n > 0 ? "+" : n < 0 ? "−" : "") + "\(abs(n))%" }
            rows.append(Readout(colour: s.colour, name: s.name, height: height, grade: grade))
        }
        readout(km ? String(format: "%.1f km", at / 1000) : "\(Int(at.rounded())) m", rows)
    }
    /// One line's figures at the cursor, for the strip under the graph.
    struct Readout: Equatable { let colour: UIColor; let name: String; let height: String; let grade: String }
    /// The figures at the cursor (nil: none), to the strip under the graph (after the draw, not inside it).
    var onReadout: (String?, [Readout]) -> Void = { _, _ in }
    private var lastAt: String?, lastRows: [Readout] = [], readOnce = false
    private func readout(_ at: String?, _ rows: [Readout]) {
        if readOnce && at == lastAt && rows == lastRows { return }
        readOnce = true; lastAt = at; lastRows = rows
        DispatchQueue.main.async { [weak self] in self?.onReadout(at, rows) }
    }
    private func inspect(_ d: Double?) { cursor = d; onInspect(d); setNeedsDisplay() }
    // ---- Touch: a sideways drag reads the chart (the page holds still); up or down scrolls the page ----
    private var scrollHost: UIScrollView? { var v = superview; while let s = v { if let sv = s as? UIScrollView { return sv }; v = s.superview }; return nil }
    private func hold(_ on: Bool) { scrollHost?.isScrollEnabled = !on }
    override func touchesBegan(_ set: Set<UITouch>, with event: UIEvent?) {
        if series.isEmpty || bounds.width == 0 { return }
        for t in set where !touches.contains(where: { $0 === t }) { touches.append(t) }
        if touches.count == 1 { pinching = false; held = false; downAt = touches[0].location(in: self) }
        else if touches.count == 2 {
            held = true; hold(true); pinching = true; if !zoomed { v0 = 0; v1 = total }
            anchorA = distanceAt(touches[0].location(in: self).x); anchorB = distanceAt(touches[1].location(in: self).x); inspect(nil)
        }
    }
    override func touchesMoved(_ set: Set<UITouch>, with event: UIEvent?) {
        guard let first = touches.first else { return }
        if pinching {
            if touches.count < 2 { return }
            let xa = touches[0].location(in: self).x, xb = touches[1].location(in: self).x
            if abs(xb - xa) < 8 || anchorA == anchorB { return }
            let width = (anchorB - anchorA) * Double(right - left) / Double(xb - xa)
            if width <= 0 { return }
            let span = width.coerceIn(min(total, ElevationProfileView.MIN_SPAN), total)
            if span >= total * 0.999 { v0 = 0; v1 = 0 } else { v0 = (anchorA - Double((xa - left) / (right - left)) * span).coerceIn(0, total - span); v1 = v0 + span }
            setNeedsDisplay(); return
        }
        let p = first.location(in: self)
        if !held {
            let dx = abs(p.x - downAt.x), dy = abs(p.y - downAt.y)
            // Sideways first: the graph holds the drag. Up or down: left to the scroll.
            if dx > 4 && dx > dy * 1.2 { held = true; hold(true) } else { return }
        }
        inspect(distanceAt(p.x))
    }
    override func touchesEnded(_ set: Set<UITouch>, with event: UIEvent?) {
        let e = touches.first?.location(in: self) ?? .zero
        touches.removeAll { set.contains($0) }
        if !touches.isEmpty { return }
        hold(false)
        if pinching { pinching = false; held = false; return }
        // A tap (no drag) reads the graph where it was tapped.
        if !held { inspect(distanceAt(e.x)) }
        held = false
        let now = CACurrentMediaTime()
        if zoomed && now - lastTapAt < 0.3 && abs(e.x - lastTapX) < 30 { lastTapAt = 0; v0 = 0; v1 = 0; inspect(nil); return }
        lastTapAt = now; lastTapX = e.x
    }
    override func touchesCancelled(_ set: Set<UITouch>, with event: UIEvent?) {
        touches.removeAll { set.contains($0) }
        if touches.isEmpty { hold(false); pinching = false; held = false }
    }
}

/// A view that runs [onTap] when tapped (a compare row's head; its ✕ keeps its own taps).
private final class TapArea: UIView {
    var onTap: () -> Void = {}
    override init(frame: CGRect) { super.init(frame: frame); addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped))) }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tapped() { onTap() }
}

/// The compare bar: a bottom bar as the route's (NativeSheet: it slides between its stops, a
/// fling carries it on, the map stays live above it). Its compact stop shows the
/// chart; raised it shows each line's figures too. Back (top left) returns to the page Compare
/// was opened from; × closes it.
final class ComparePanel: NSObject, UITextFieldDelegate, UIGestureRecognizerDelegate {
    /// The graph's height, a little more at the full-height stop.
    static let CHART: CGFloat = 220, CHART_TALL: CGFloat = 280
    /// Saved routes for "+ Add" (name, then its points, loaded on demand).
    var savedRoutes: () -> [RouteSummary] = { [] }
    var loadRoute: (String, @escaping (SavedRoute?) -> Void) -> Void = { _, cb in cb(nil) }
    /// The map's controls ride the bar's top edge; framing uses the map above it.
    var onMapCover: (CGFloat) -> Void = { _ in }
    var onMapInset: (CGFloat) -> Void = { _ in }
    /// The compared lines to highlight on the map (empty when the bar closes).
    var onLines: ([[Coordinate]]) -> Void = { _ in }
    /// Closed by its × (not by Back, nor by another bar opening).
    var onClosed: () -> Void = {}
    private let root: UIView, loader: TileLoader, terrain: TerrainView
    let sheet: NativeSheet
    private(set) var showing = false
    private var editing: String?
    private var back: (() -> Void)?
    private var align = UserDefaults.standard.bool(forKey: "compareAlign")
    private var profiles: [String: [NativeGeo.ProfilePoint]] = [:]
    private var pending = Set<String>()
    private var token: Int?
    private let chart = CompareChartView()
    private let top = NativeUi.row(spacing: 8)
    private let rows = NativeUi.column(spacing: 6)
    private let empty = NativeUi.text("Open a walk, track, Te Araroa section or route and tap Compare to add it here. To compare part of one, drag across its elevation graph first: the button becomes Compare section.", 12.5, color: NativeUi.muted)
    private let actions = NativeUi.row(spacing: 8)
    private var clearButton: UIButton!
    private var series: [CompareChartView.Series] = []
    private var lastAny: Bool?
    /// Saves the open row's section (set as it is chosen).
    private var commit: (() -> Void)?
    private static let LABELS = ["Distance", "Ascent", "Descent", "Highest"]
    /// A search result: [line] reads its line (nil: its page opens instead, with [open]).
    struct Hit { let name: String, detail: String, kind: String; let line: (@escaping ([Coordinate]?) -> Void) -> Void; let open: () -> Void }
    /// Walks, Te Araroa sections and saved routes matching a query (run off the main thread).
    var search: (String, Coordinate, [RouteSummary]) -> [Hit] = { _, _, _ in [] }
    private let searchQueue = DispatchQueue(label: "RazorbackCompareSearch", qos: .userInitiated)
    private let field = UITextField()
    private let results = NativeUi.column()
    private var query = "", hits: [Hit] = [], adding = Set<String>(), searchWork: DispatchWorkItem?

    init(_ root: UIView, _ loader: TileLoader, _ terrain: TerrainView) {
        self.root = root; self.loader = loader; self.terrain = terrain
        sheet = NativeSheet(root, what: "compare")
        super.init()
        sheet.attach(); sheet.setTitle("Compare"); sheet.tallStop = true
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        sheet.onClose = { [weak self] in self?.hide(byUser: true) }
        sheet.onCover = { [weak self] in self?.onMapCover($0) }
        sheet.onInset = { [weak self] in self?.onMapInset($0) }
        // The compact stop: the chart (or the hint, with nothing compared).
        sheet.compactContent = { [weak self] in
            guard let self = self else { return 0 }
            // Graph and readout strip; with nothing compared, the hint, search and buttons.
            return self.chart.isHidden ? self.empty.bounds.height + 48 + self.actions.bounds.height + 16 : 8 + ComparePanel.CHART + 4 + max(self.strip.bounds.height, 30) + 12
        }
        let content = sheet.content
        // Search at the top of the bar: walks, Te Araroa sections and saved routes to add.
        let prompt = "Search walks, tracks and routes"
        field.font = NativeUi.font(14); field.textColor = NativeUi.ink
        field.attributedPlaceholder = NSAttributedString(string: prompt, attributes: [.foregroundColor: NativeUi.hint])
        field.backgroundColor = NativeUi.chip; field.layer.cornerRadius = 10; field.layer.borderWidth = 1; field.layer.borderColor = NativeUi.line.cgColor
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1)); field.leftViewMode = .always
        field.clearButtonMode = .whileEditing; field.returnKeyType = .search; field.autocorrectionType = .no; field.delegate = self
        field.accessibilityLabel = "Search walks, tracks and routes to compare"
        field.addTarget(self, action: #selector(queryChanged), for: .editingChanged)
        // Watches touches in the bar (never takes them): one outside the results puts them away.
        let watch = UITapGestureRecognizer(target: nil, action: nil); watch.cancelsTouchesInView = false; watch.delegate = self; content.addGestureRecognizer(watch)
        field.heightAnchor.constraint(equalToConstant: 40).isActive = true
        // In the stack before the results are tied under it (placed above the cards below).
        content.addArrangedSubview(field)
        // The results float over the bar's content (the graph stays put), under the box.
        results.isHidden = true; results.backgroundColor = NativeUi.paper; results.layer.cornerRadius = 12; results.layer.borderWidth = 1
        results.layer.shadowColor = UIColor.black.cgColor; results.layer.shadowOpacity = 0.2; results.layer.shadowRadius = 10; results.layer.shadowOffset = CGSize(width: 0, height: 4)
        results.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(results)
        NSLayoutConstraint.activate([results.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6),
                                     results.leadingAnchor.constraint(equalTo: content.leadingAnchor), results.trailingAnchor.constraint(equalTo: content.trailingAnchor)])
        // "Line up starts" in the name row, the × above it by the handle (as on the track bar).
        let alignLabel = NativeUi.text("Line up starts", 13); alignLabel.numberOfLines = 1; alignLabel.setContentHuggingPriority(.required, for: .horizontal)
        alignLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let toggle = UISwitch(); toggle.isOn = align; toggle.onTintColor = NativeUi.rgb(72, 115, 88); toggle.accessibilityLabel = "Line up starts"
        toggle.addTarget(self, action: #selector(alignChanged(_:)), for: .valueChanged); toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        for v in [alignLabel, toggle] as [UIView] { top.addArrangedSubview(v) }
        sheet.aside(top)
        chart.align = align
        chart.onInspect = { [weak self] d in self?.showDots(d) }
        terrain.onDots = { [weak self] _, positions in self?.placeDots(positions) }
        let chartHeight = chart.heightAnchor.constraint(equalToConstant: ComparePanel.CHART); chartHeight.isActive = true
        // A little more graph at the top stop.
        sheet.onLevel = { [weak self] l in let h = l >= 3 ? ComparePanel.CHART_TALL : ComparePanel.CHART; if chartHeight.constant != h { chartHeight.constant = h; self?.sheet.content.layoutIfNeeded() } }
        chart.onReadout = { [weak self] at, rows in self?.showReadout(at, rows) }
        content.addArrangedSubview(chart); content.setCustomSpacing(4, after: chart)
        // Under the graph: the distance, then each line's height and grade there.
        strip.font = NativeUi.font(12.5); strip.textColor = NativeUi.muted; strip.numberOfLines = 2; showReadout(nil, [])
        content.addArrangedSubview(strip); content.setCustomSpacing(10, after: strip)
        content.addArrangedSubview(empty); content.setCustomSpacing(8, after: empty)
        // Search above the cards; while in use it moves to the top (placeField).
        content.insertArrangedSubview(field, at: content.arrangedSubviews.count); content.setCustomSpacing(8, after: field)
        content.addArrangedSubview(rows); content.setCustomSpacing(10, after: rows)
        let add = NativeUi.button("+ Add") {}
        (add as? ActionButton)?.action = { [weak self, weak add] in if let add = add { self?.addMenu(add) } }
        let clear = NativeUi.button("Clear") { CompareStore.clear() }; clearButton = clear
        let spacer = UIView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for b in [add, clear] { b.setContentHuggingPriority(.required, for: .horizontal); actions.addArrangedSubview(b) }
        actions.addArrangedSubview(spacer)
        content.addArrangedSubview(actions)
        let fill = UIView(); fill.setContentHuggingPriority(UILayoutPriority(1), for: .vertical); content.addArrangedSubview(fill)
    }
    /// Opens the bar (or brings it up to date); [back]: the page it was opened from.
    func show(_ back: (() -> Void)?) {
        self.back = back
        if back != nil { sheet.backTo("the page before") { [weak self] in guard let self = self else { return }; let b = self.back; self.back = nil; self.hide(byUser: false); b?() } }
        if !showing { showing = true; token = CompareStore.listen { [weak self] in if self?.showing == true { self?.render() } }; sheet.show(true) }
        render()
        let lines = CompareStore.items().flatMap { $0.points }
        if lines.count >= 2 { DispatchQueue.main.async { [weak self] in self?.terrain.focus(lines, animate: true) } }
    }
    /// Closes the bar; [byUser]: its × (onClosed runs), not another bar taking its place.
    func hide(byUser: Bool) {
        guard showing else { return }
        showing = false; commit = nil; editing = nil; back = nil
        field.resignFirstResponder(); field.text = ""; query = ""; hits = []; showHits()
        if let t = token { CompareStore.unlisten(t) }; token = nil
        sheet.show(false); terrain.inspect(nil); showDots(nil); terrain.rangeMarkers([]); onLines([])
        if byUser { onClosed() }
    }
    // ---- Search ----
    /// Typing: the bar rises to full height, the box at its top and the results above the keyboard.
    func textFieldDidBeginEditing(_ textField: UITextField) { away = false; showHits(); if !sheet.tall() { sheet.settle(3) } }
    /// The keyboard's top in the root (nil while it is down).
    private var keyboardTop: CGFloat?
    @objc private func keyboardChanged(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, root.window != nil else { return }
        let top = root.convert(end, from: nil).minY
        keyboardTop = top < root.bounds.maxY - 1 ? top : nil
        if showing { showHits() }
    }
    /// Under the graph: the distance, then each line's height and grade (the graph stays clear).
    private let strip = UILabel()
    private func showReadout(_ at: String?, _ rows: [CompareChartView.Readout]) {
        guard let at = at else { strip.text = "Touch the graph to read each height"; strip.accessibilityLabel = nil; return }
        let t = NSMutableAttributedString(string: at, attributes: [.foregroundColor: NativeUi.ink, .font: NativeUi.font(12.5)])
        for r in rows {
            t.append(NSAttributedString(string: "   ● ", attributes: [.foregroundColor: r.colour, .font: NativeUi.font(12.5)]))
            t.append(NSAttributedString(string: r.height, attributes: [.foregroundColor: NativeUi.ink, .font: UIFont.systemFont(ofSize: 12.5, weight: .semibold)]))
            if !r.grade.isEmpty { t.append(NSAttributedString(string: " " + r.grade, attributes: [.foregroundColor: NativeUi.muted, .font: NativeUi.font(12.5)])) }
        }
        strip.attributedText = t
        strip.accessibilityLabel = "\(at) from start. " + rows.map { "\($0.name): \($0.height)" + ($0.grade.isEmpty ? "" : ", \($0.grade)") }.joined(separator: ". ")
    }
    /// The box above the cards; while in use (typing, or its results up) at the top of the bar,
    /// the graph under it (moved within the stack: the box keeps the keyboard).
    private func placeField() {
        let up = field.isFirstResponder || !results.isHidden
        guard let content = field.superview as? UIStackView else { return }
        let at = content.arrangedSubviews.firstIndex(of: field) ?? 0
        if up == (at == 0) { return }
        if up { content.insertArrangedSubview(field, at: 0); content.setCustomSpacing(8, after: field); sheet.scrollToTop() }
        else {
            // Back above the cards: the cards' place counted without the box (it was first),
            // else it lands one past them, under the cards.
            content.removeArrangedSubview(field)
            content.insertArrangedSubview(field, at: content.arrangedSubviews.firstIndex(of: rows) ?? content.arrangedSubviews.count)
            content.setCustomSpacing(8, after: field)
        }
        content.bringSubviewToFront(results)
    }
    /// Results that fit between the box and the keyboard (or the bar's foot): 8 at most, 2 at least.
    private func fits() -> Int {
        let foot = min(keyboardTop ?? .greatestFiniteMagnitude, root.safeAreaLayoutGuide.layoutFrame.maxY)
        // The box sits just under the grip at the top of the bar, where the bar comes to rest.
        let boxFoot = root.safeAreaLayoutGuide.layoutFrame.maxY - sheet.restHeight() + NativeSheet.GRIP_DP + 48
        return Int(((foot - boxFoot - 12) / 54).rounded(.down)).coerceIn(2, 8)
    }
    func textFieldDidEndEditing(_ textField: UITextField) { showHits() }
    /// Closing the keyboard keeps the text and the results (to scroll and pick from); a touch
    /// elsewhere in the bar puts them away, the text kept (back on a tap in the box).
    private var away = false
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if !results.isHidden, !results.bounds.contains(touch.location(in: results)), !field.bounds.contains(touch.location(in: field)) {
            away = true; field.resignFirstResponder(); showHits()
        }
        return false
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }
    @objc private func queryChanged() {
        query = field.text ?? ""; away = false; searchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runSearch() }; searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    private var searching = false
    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { hits = []; searching = false; showHits(); return }
        // Until it answers: only when it takes a moment, so a quick search does not flicker.
        searching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in guard let self = self, self.showing, self.searching, self.query.trimmingCharacters(in: .whitespaces) == q else { return }; self.hits = []; self.showHits() }
        let pose = terrain.pose, near = Coordinate(pose.longitude, pose.latitude), routes = savedRoutes(), search = self.search
        searchQueue.async { [weak self] in
            let found = search(q, near, routes)
            DispatchQueue.main.async { guard let self = self, self.showing, self.query.trimmingCharacters(in: .whitespaces) == q else { return }; self.searching = false; self.hits = found; self.showHits() }
        }
    }
    /// The results under the box: each with + Add (Adding… while its line is read, ✓ Added once in).
    private func showHits() {
        results.arrangedSubviews.forEach { $0.removeFromSuperview() }
        // Shown while the box is in use, or while one is being added.
        if query.trimmingCharacters(in: .whitespaces).isEmpty || (away && adding.isEmpty) { results.isHidden = true; placeField(); return }
        results.isHidden = false; placeField(); results.superview?.bringSubviewToFront(results)
        results.layer.borderColor = NativeUi.line.resolvedColor(with: root.traitCollection).cgColor
        if hits.isEmpty {
            let none = NativeUi.text(searching ? "Searching…" : "No walks, Te Araroa sections or saved routes match", 12.5, color: NativeUi.muted)
            let wrap = UIView(); wrap.pin(none, top: 10, leading: 12, bottom: 10, trailing: 12); results.addArrangedSubview(wrap); return
        }
        let list = CompareStore.items()
        let stack = results
        for (k, h) in hits.prefix(fits()).enumerated() {
            if k > 0 { let l = UIView(); l.backgroundColor = NativeUi.line; l.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true; stack.addArrangedSubview(l) }
            let text = NativeUi.column(spacing: 1)
            let name = NativeUi.text(h.name, 14); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
            text.addArrangedSubview(name)
            if !h.detail.isEmpty { let d = NativeUi.text(h.detail, 11.5, color: NativeUi.detail); d.numberOfLines = 1; text.addArrangedSubview(d) }
            text.setContentHuggingPriority(.defaultLow, for: .horizontal); text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let inList = list.contains { $0.name == h.name }, busy = adding.contains(h.name)
            let b = NativeUi.button(inList ? "✓ Added" : busy ? "Adding…" : "+ Add", primary: inList) { [weak self] in self?.add(h) }
            b.isEnabled = !inList && !busy; b.accessibilityLabel = inList ? "\(h.name) added" : "Add \(h.name)"
            for c in b.constraints where c.firstAttribute == .height { c.isActive = false }
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            b.setContentHuggingPriority(.required, for: .horizontal); b.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = NativeUi.row(spacing: 8); row.addArrangedSubview(text); row.addArrangedSubview(b)
            let wrap = UIView(); wrap.pin(row, top: 7, leading: 12, bottom: 7, trailing: 8)
            stack.addArrangedSubview(wrap)
        }
    }
    private func add(_ h: Hit) {
        adding.insert(h.name); field.resignFirstResponder(); showHits()
        h.line { [weak self] points in
            guard let self = self else { return }
            self.adding.remove(h.name)
            guard let points = points, points.count >= 2 else { self.showHits(); Popups.toast("Opening \(h.name): tap Compare once its line shows."); h.open(); return }
            // In: the box clears and the results close, the new line on the graph.
            self.hits = []; self.field.text = ""; self.query = ""
            self.added(CompareStore.add(h.name, h.kind, points, nil)); if self.showing { self.showHits() }
        }
    }
    @objc private func alignChanged(_ s: UISwitch) { align = s.isOn; UserDefaults.standard.set(align, forKey: "compareAlign"); chart.align = align }
    /// The graph's cursor on the map: a dot on every line that reaches that distance, in its colour.
    private var dotColours: [UIColor] = []
    private var dotViews: [UIView] = []
    private func showDots(_ d: Double?) {
        let hits: [(Coordinate, UIColor)] = d.map { d in series.compactMap { s in
            guard s.samples.count >= 2, d <= s.samples.last!.distance, let p = NativeGeo.profileAt(s.samples, d)?.point else { return nil }
            return (p, s.colour) } } ?? []
        dotColours = hits.map { $0.1 }; terrain.dots(hits.map { $0.0 })
    }
    private func placeDots(_ positions: [Float]) {
        guard let host = terrain.superview else { return }
        while dotViews.count < dotColours.count {
            let v = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 14)); v.layer.cornerRadius = 7; v.layer.borderWidth = 2; v.layer.borderColor = UIColor.white.cgColor
            v.isUserInteractionEnabled = false; v.isHidden = true; host.insertSubview(v, aboveSubview: terrain); dotViews.append(v)
        }
        let scale = CGFloat(terrain.pixelScaleValue), origin = terrain.frame.origin
        for (i, v) in dotViews.enumerated() {
            let shown = i < dotColours.count && i * 3 + 2 < positions.count && positions[i * 3 + 2] > 0
            v.isHidden = !shown
            if shown { v.backgroundColor = dotColours[i]; v.center = CGPoint(x: origin.x + CGFloat(positions[i * 3]) / scale, y: origin.y + CGFloat(positions[i * 3 + 1]) / scale) }
        }
    }
    private func profile(_ it: CompareStore.Item) {
        if profiles[it.id] != nil || pending.contains(it.id) { return }
        pending.insert(it.id)
        loader.compareProfile(it.points) { [weak self] values in
            guard let self = self else { return }
            self.pending.remove(it.id); if !values.isEmpty { self.profiles[it.id] = values }
            if self.showing { self.render() }
        }
    }
    private func render() {
        let list = CompareStore.items(), any = !list.isEmpty
        onLines(list.map { $0.points })
        empty.isHidden = any; chart.isHidden = !any; strip.isHidden = !any; top.isHidden = !any; clearButton.isHidden = !any
        if let e = editing, !list.contains(where: { $0.id == e }) { editing = nil; commit = nil }
        series = list.enumerated().map { i, it in CompareChartView.Series(name: it.name, colour: CompareStore.colour(i), samples: profiles[it.id].map { CompareStore.part($0, it.section) } ?? []) }
        chart.set(series)
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, it) in list.enumerated() { rows.addArrangedSubview(row(it, i)); if profiles[it.id] == nil { profile(it) } }
        showHits()
        // The compact stop holds the chart, or the hint: placed again when that changes.
        if lastAny != any { lastAny = any; DispatchQueue.main.async { [weak self] in if self?.showing == true { self?.root.layoutIfNeeded(); self?.sheet.refresh() } } }
    }
    private func metres(_ v: Double) -> String { CompareStore.comma(v) + " m" }
    private func distance(_ m: Double) -> String { m >= 1000 ? String(format: m >= 10_000 ? "%.1f km" : "%.2f km", m / 1000) : "\(Int(m.rounded())) m" }
    private func stats(_ samples: [NativeGeo.ProfilePoint]) -> [String] {
        guard samples.count >= 2, let last = samples.last else { return ["…", "…", "…", "…"] }
        let t = NativeGeo.totals(samples.map { $0.height }), measured = samples.filter { $0.height != nil }.count >= 2
        return [distance(last.distance), measured && t.complete ? metres(t.ascent) : "–", measured && t.complete ? metres(t.descent) : "–", t.high.map(metres) ?? "–"]
    }
    private func cellText(_ label: String, _ value: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: label + "\n", attributes: [.font: NativeUi.font(10.5), .foregroundColor: NativeUi.muted])
        s.append(NSAttributedString(string: value, attributes: [.font: NativeUi.font(14.5), .foregroundColor: NativeUi.ink]))
        return s
    }
    /// A compared line: colour, name, figures; tapped, it opens to choose its section. Drawn on
    /// the bar's own colour, as its graphs are.
    private func row(_ it: CompareStore.Item, _ i: Int) -> UIView {
        let open = editing == it.id
        let card = UIView(); card.backgroundColor = NativeUi.paper; card.layer.cornerRadius = 10; card.layer.borderWidth = 1
        card.layer.borderColor = (open ? NativeUi.muted : NativeUi.line).resolvedColor(with: root.traitCollection).cgColor
        let stack = NativeUi.column(); card.pin(stack, top: 0, leading: 0, bottom: 0, trailing: 0)
        let head = TapArea(); head.onTap = { [weak self] in self?.toggle(it.id) }
        let line = NativeUi.row(spacing: 0)
        let dot = UIView(); dot.backgroundColor = CompareStore.colour(i); dot.layer.cornerRadius = 6
        dot.widthAnchor.constraint(equalToConstant: 12).isActive = true; dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
        let name = NativeUi.text(it.name, 14, bold: true); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
        name.setContentHuggingPriority(.defaultLow, for: .horizontal); name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.accessibilityTraits = .button; name.accessibilityLabel = "\(it.name): " + (open ? "close section choice" : "choose the section to compare")
        let chevron = DrawnView { c, b in
            NativeUi.muted.setStroke(); c.setLineWidth(2); c.setLineCap(.round); c.setLineJoin(.round)
            c.move(to: CGPoint(x: b.midX - 6, y: b.midY - 3.5)); c.addLine(to: CGPoint(x: b.midX, y: b.midY + 3.5)); c.addLine(to: CGPoint(x: b.midX + 6, y: b.midY - 3.5)); c.strokePath()
        }
        chevron.isUserInteractionEnabled = false; if open { chevron.transform = CGAffineTransform(rotationAngle: .pi) }
        chevron.widthAnchor.constraint(equalToConstant: 32).isActive = true; chevron.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let remove = ActionButton(type: .system); remove.setTitle("✕", for: .normal); remove.titleLabel?.font = NativeUi.font(15); remove.setTitleColor(NativeUi.muted, for: .normal)
        remove.accessibilityLabel = "Remove \(it.name)"
        remove.action = { [weak self] in if self?.editing == it.id { self?.editing = nil; self?.commit = nil }; CompareStore.remove(it.id) }
        remove.widthAnchor.constraint(equalToConstant: 36).isActive = true; remove.heightAnchor.constraint(equalToConstant: 36).isActive = true
        for v in [dot, name, chevron, remove] as [UIView] { line.addArrangedSubview(v) }
        line.setCustomSpacing(8, after: dot)
        let samples = profiles[it.id].map { CompareStore.part($0, it.section) } ?? []
        let values = stats(samples)
        let figures = UIStackView(); figures.axis = .horizontal; figures.distribution = .fillEqually; figures.spacing = 6
        let cells: [UILabel] = (0..<4).map { k in
            let l = UILabel(); l.numberOfLines = 2; l.textAlignment = .center; l.adjustsFontSizeToFitWidth = true; l.minimumScaleFactor = 0.8
            l.attributedText = cellText(ComparePanel.LABELS[k], values[k]); return l
        }
        cells.forEach { figures.addArrangedSubview($0) }
        let headStack = NativeUi.column(spacing: 2); headStack.addArrangedSubview(line); headStack.addArrangedSubview(figures)
        head.pin(headStack, top: 4, leading: 10, bottom: 8, trailing: 4)
        stack.addArrangedSubview(head)
        if open { stack.addArrangedSubview(editor(it, i, cells)) }
        return card
    }
    private func toggle(_ id: String) {
        let save = commit; commit = nil
        editing = editing == id ? nil : id
        save?()
        render()
    }
    private func editor(_ it: CompareStore.Item, _ i: Int, _ cells: [UILabel]) -> UIView {
        let box = NativeUi.column()
        let rule = UIView(); rule.backgroundColor = NativeUi.line; rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        box.addArrangedSubview(rule); box.setCustomSpacing(4, after: rule)
        var a = it.a, b = it.b
        let profile = ElevationProfileView()
        let preview = { [weak self, weak profile] in
            guard let self = self, let full = self.profiles[it.id] else { return }
            let range: (Double, Double)? = { if let a = a, let b = b { return (a, b) }; return nil }()
            let part = CompareStore.part(full, range)
            if i < self.series.count { self.series[i] = CompareChartView.Series(name: self.series[i].name, colour: self.series[i].colour, samples: part); self.chart.set(self.series) }
            let v = self.stats(part); for k in 0..<4 { cells[k].attributedText = self.cellText(ComparePanel.LABELS[k], v[k]) }
            if let ends = profile?.rangeEnds() { self.terrain.rangeMarkers([ends.0, ends.1]) } else { self.terrain.rangeMarkers([]) }
        }
        profile.onInspect = { [weak self, weak profile] p, _ in if profile?.rangeEnds() == nil { self?.terrain.inspect(p.point) } }
        // A section shows A and B on the map: drop the cursor dot that sat on A.
        profile.onRange = { [weak self, weak profile] s in if s != nil, let r = profile?.ends() { a = r.0; b = r.1; self?.terrain.inspect(nil) } else { a = nil; b = nil }; preview() }
        profile.onLeave = { [weak self] in self?.terrain.inspect(nil) }
        if let p = profiles[it.id] { profile.data(p); if let x = a, let y = b { profile.choose(x, y) } }
        profile.heightAnchor.constraint(equalToConstant: 180).isActive = true
        let wrap = UIView(); wrap.pin(profile, top: 0, leading: 10, bottom: 0, trailing: 10)
        box.addArrangedSubview(wrap)
        let buttons = NativeUi.row(spacing: 8)
        let spacer = UIView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let whole = NativeUi.button("Whole track") { [weak profile] in a = nil; b = nil; profile?.clearInspection(); preview() }
        let done = NativeUi.button("Done", primary: true) { [weak self] in
            guard let self = self else { return }
            let save = self.commit; self.commit = nil; self.editing = nil; save?(); self.render()
        }
        for v in [spacer, whole, done] as [UIView] { v.setContentHuggingPriority(v === spacer ? .defaultLow : .required, for: .horizontal); buttons.addArrangedSubview(v) }
        let buttonWrap = UIView(); buttonWrap.pin(buttons, top: 6, leading: 10, bottom: 10, trailing: 10)
        box.addArrangedSubview(buttonWrap)
        let id = it.id
        commit = { [weak self] in self?.terrain.rangeMarkers([]); self?.terrain.inspect(nil); CompareStore.setSection(id, a, b) }
        let points = it.points
        DispatchQueue.main.async { [weak self] in self?.terrain.focus(points, animate: true) }
        return box
    }
    private func addMenu(_ anchor: UIView) {
        let routes = savedRoutes().sorted { $0.updatedMillis > $1.updatedMillis }.prefix(8)
        var items = routes.map { r -> Popups.Item in
            let name = r.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled route" : r.name
            return Popups.Item(name) { [weak self] in
                self?.loadRoute(r.id) { route in
                    guard let route = route, route.points.count >= 2 else { return }
                    self?.added(CompareStore.add(name, "Route", route.points, nil))
                }
            }
        }
        var hint = Popups.Item("A walk or track: open it, then tap Compare") { [weak self] in self?.hide(byUser: true) }
        hint.divider = !items.isEmpty
        items.append(hint)
        Popups.menu(anchor, items, alignStart: true)
    }
    func added(_ result: CompareStore.Added) {
        if result == .full { Popups.toast("Compare holds \(CompareStore.MAX) at a time. Remove one to add another.") }
    }
}

/// The map's Compare button, under Layers: shown while anything is compared, with how many.
final class CompareMapButton: UIView {
    static let OVERHANG: CGFloat = 8
    private let badge = PaddedLabel()
    private var token: Int?
    /// A small elevation-graph mark.
    static let icon: (CGContext, CGRect) -> Void = { c, b in
        let u = b.width / 24
        func line(_ p: [CGFloat]) { c.move(to: CGPoint(x: b.minX + p[0] * u, y: b.minY + p[1] * u)); var i = 2; while i < p.count { c.addLine(to: CGPoint(x: b.minX + p[i] * u, y: b.minY + p[i + 1] * u)); i += 2 }; c.strokePath() }
        c.setLineWidth(1.8 * u); c.setLineCap(.round); c.setLineJoin(.round)
        NativeUi.ink.setStroke(); line([3, 19, 9, 9, 13, 14, 16, 10, 21, 19])
        NativeUi.ink.withAlphaComponent(0.45).setStroke(); line([3, 14, 8, 8, 13, 11, 21, 4])
    }
    init(_ action: @escaping () -> Void) {
        super.init(frame: .zero)
        clipsToBounds = false
        // The button at the bottom left of a box OVERHANG pt larger; the count at its top right.
        let b = MapControls.iconButton("Compare elevation", size: 20, CompareMapButton.icon, action)
        pin(b, leading: 0, bottom: 0, width: 34, height: 34)
        badge.insets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        badge.font = NativeUi.font(10.5, bold: true); badge.textColor = .white; badge.textAlignment = .center
        badge.backgroundColor = NativeUi.rgb(192, 97, 47); badge.layer.cornerRadius = 8.5; badge.clipsToBounds = true; badge.layer.borderWidth = 1
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false; addSubview(badge)
        NSLayoutConstraint.activate([badge.topAnchor.constraint(equalTo: topAnchor), badge.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     badge.heightAnchor.constraint(equalToConstant: 17), badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 17)])
        token = CompareStore.listen { [weak self] in self?.sync() }
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let t = token { CompareStore.unlisten(t) } }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); sync() }
    func sync() {
        let n = CompareStore.count
        isHidden = n == 0; badge.text = "\(n)"
        badge.layer.borderColor = NativeUi.surface.resolvedColor(with: traitCollection).cgColor
        accessibilityLabel = "Compare elevation: \(n) \(n == 1 ? "track" : "tracks")"
        subviews.first?.accessibilityLabel = accessibilityLabel
    }
}
