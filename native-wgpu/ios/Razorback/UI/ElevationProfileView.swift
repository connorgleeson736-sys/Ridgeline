import UIKit

/// What the graph shows. Speed needs a recording's times.
enum ProfileMetric: Int, CaseIterable {
    case elevation, speed, slope
    var label: String { ["Elevation", "Speed", "Gradient"][rawValue] }
    var axis: String { ["Elevation (m)", "Speed (km/h)", "Gradient (%)"][rawValue] }
}

/// The elevation chart (ElevationProfileView.kt): inspect a point, drag a section
/// (A to B, its ends draggable), pinch to zoom the distance axis, double-tap for the
/// whole line, hut marks above the profile; missing elevation stays a gap. The static
/// chart is drawn once into an image, so a drag only redraws the cursor and tooltip.
final class ElevationProfileView: UIView {
    static let START = NativeUi.rgb(72, 115, 88), END = NativeUi.rgb(186, 99, 53)
    /// Narrowest zoomed window, in metres.
    static let MIN_SPAN = 60.0
    private var samples: [NativeGeo.ProfilePoint] = []
    private var index = ProfileIndex([])
    private var measured = false
    /// What is drawn: [samples] with the shown figure (elevation, speed, steepness) as the height.
    private var plotted: [NativeGeo.ProfilePoint] = []
    var metric = ProfileMetric.elevation { didSet { if metric != oldValue { plot() } } }
    /// The line's colour (a recorded route's is red, as on the map).
    var tint = ElevationProfileView.END { didSet { if tint != oldValue { dirty = true; setNeedsDisplay() } } }
    /// The line in the colours of its gradient (Track gradient in Map layers); of the elevation only.
    var gradient = false { didSet { if gradient != oldValue { dirty = true; setNeedsDisplay() } } }
    private var gradesOf: [[Steepness.At]]?
    /// The line again in its gradient's colours, the ground under it tinted (as the website's).
    private func drawGradient(_ c: CGContext, _ visible: [NativeGeo.ProfilePoint], _ line: UIBezierPath, _ fill: UIBezierPath) {
        guard let from = visible.first?.distance, let to = visible.last?.distance else { return }
        let grades = gradesOf ?? Steepness.grades(samples); gradesOf = grades
        let at = grades.flatMap { $0 }.filter { $0.d >= from && $0.d <= to }
        guard at.count > 1, let a = at.first?.d, let b = at.last?.d, b > a else { return }
        let colours = at.map { NativeUi.argb(Int32(bitPattern: Steepness.colour($0.g))).cgColor } as CFArray
        guard let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours, locations: at.map { CGFloat(($0.d - a) / (b - a)) }) else { return }
        func paint(_ path: CGPath, _ alpha: CGFloat) {
            c.saveGState(); c.addPath(path); c.clip(); c.setAlpha(alpha)
            c.drawLinearGradient(shade, start: CGPoint(x: x(a), y: 0), end: CGPoint(x: x(b), y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            c.restoreGState()
        }
        if !fill.isEmpty { paint(fill.cgPath, 0.3) }
        if !line.isEmpty { paint(line.cgPath.copy(strokingWithWidth: 3, lineCap: .butt, lineJoin: .round, miterLimit: 10), 1) }
    }
    /// A walk along this line under way: how far along it is, the part walked in red ([back]: from
    /// the line's end), and a blue dot where it is now ([on]: not while off to the line's side).
    private var walkAt: Double?, walkBack = false, walkOn = false
    func walk(_ at: Double?, back: Bool = false, on: Bool = true) {
        if walkAt == at && walkBack == back && walkOn == on { return }
        walkAt = at; walkBack = back; walkOn = on; setNeedsDisplay()
    }
    private func drawWalked(_ c: CGContext) {
        guard let at = walkAt else { return }
        let from = walkBack ? max(left, x(at)) : left, to = walkBack ? right : min(right, x(at))
        if to <= from { return }
        let red = NativeUi.argb(FieldUi.RECORD_LINE)
        c.saveGState(); c.clip(to: CGRect(x: from, y: 0, width: to - from, height: bottom))
        red.withAlphaComponent(0.19).setFill(); fillPath.fill()
        red.setStroke(); linePath.lineWidth = 2.4; linePath.stroke()
        c.restoreGState()
    }
    private func drawHere(_ c: CGContext) {
        guard walkOn, let at = walkAt, at >= lo, at <= hi, let h = NativeGeo.profileAt(plotted, at)?.height else { return }
        let p = CGPoint(x: x(at), y: y(h))
        UIColor.white.setFill(); c.fillEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        LocationView.BLUE.setFill(); c.fillEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
    }
    /// Speed is drawn over the hills: the elevation in grey behind it, its scale on the right.
    private var hills = false
    /// Steepness is taken over this far either way: closer, it is mostly the GPS heights wandering.
    private static let SLOPE_REACH = 40.0
    private func plot() {
        hills = metric == .speed && samples.filter { $0.height != nil }.count >= 2
        switch metric {
        case .elevation: plotted = samples
        case .speed: plotted = samples.map { var p = $0; p.height = p.speed.map { $0 * 3.6 }; return p }
        case .slope: plotted = samples.map { var p = $0; p.height = index.grade(p.distance, ElevationProfileView.SLOPE_REACH); return p }
        }
        measured = plotted.filter { $0.height != nil }.count >= 2; dirty = true; setNeedsDisplay()
    }
    private var low = 0.0, high = 1.0
    private var cursor: NativeGeo.ProfilePoint?
    private var start: Double?, range: (Double, Double)?, downX: CGFloat = 0, moved = false
    /// The section before the touch, which a pinch or a double tap keeps.
    private var kept: (Double, Double)?, tapKept: (Double, Double)?
    private var grabEnd = -1, grabOther = 0.0
    /// The end being dragged (0 A, 1 B): the tooltip keeps clear of its bar.
    private var moving = 1
    private var section: NativeGeo.Section?
    private var base: UIImage?, highlight: UIImage?, dirty = true
    private var fillPath = UIBezierPath(), linePath = UIBezierPath()
    private var left: CGFloat { 38 }
    private var right: CGFloat { max(left + 1, bounds.width - (hills ? 38 : 12)) }
    private var top: CGFloat { 22 }
    private var bottom: CGFloat { max(top + 1, bounds.height - 30) }
    /// Shown in place of the chart while there is no elevation to draw.
    var message = "Elevation will appear here" { didSet { if message != oldValue { dirty = true; setNeedsDisplay() } } }
    /// Huts along the line (distance, name), drawn as small hut marks; tap one for its name.
    var markers: [(Double, String)] = [] { didSet { marks = markers.map { ($0.0, $0.1, -1) } + pins; picked = -1; dirty = true; setNeedsDisplay() } }
    /// Saved waypoints near the line (distance, name, kind), drawn as their badges beside the huts.
    var pins: [(Double, String, Int)] = [] { didSet { marks = markers.map { ($0.0, $0.1, -1) } + pins; picked = -1; dirty = true; setNeedsDisplay() } }
    /// Huts (kind -1) then waypoints.
    private var marks: [(Double, String, Int)] = []
    private var picked = -1
    private var v0 = 0.0, v1 = 0.0
    private var pinching = false, anchorA = 0.0, anchorB = 0.0
    private var lastTapAt = 0.0, lastTapX: CGFloat = 0
    private var touches: [UITouch] = []
    private var total: Double { samples.last?.distance ?? 0 }
    private var zoomed: Bool { v1 > v0 }
    private var lo: Double { zoomed ? v0 : 0 }
    private var hi: Double { zoomed ? v1 : max(1, total) }
    private var bands: [(Double, Double)] = []
    var onInspect: (NativeGeo.ProfilePoint, Bool) -> Void = { _, _ in }
    var onRange: (NativeGeo.Section?) -> Void = { _ in }
    var onLeave: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = NativeUi.paper; isMultipleTouchEnabled = true; contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Route elevation profile. Drag for section statistics, pinch to zoom, double-tap to show all."
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); dirty = true; setNeedsDisplay() }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); dirty = true; setNeedsDisplay() }

    private func distanceAt(_ px: CGFloat) -> Double { lo + Double(((px - left) / (right - left)).coerceIn(0, 1)) * (hi - lo) }
    func resetZoom() { if !zoomed { return }; v0 = 0; v1 = 0; dirty = true; setNeedsDisplay() }
    /// Shaded spans (a section of a walk), zoomed to.
    func focus(_ spans: [(Double, Double)]) {
        bands = spans
        guard let a = spans.map({ $0.0 }).min(), let b = spans.map({ $0.1 }).max() else { return }
        let pad = (b - a) * 0.06
        v0 = max(0, a - pad); v1 = min(total, b + pad)
        if v1 - v0 >= total * 0.999 || v1 <= v0 { v0 = 0; v1 = 0 }
        cursor = nil; range = nil; section = nil; picked = -1; dirty = true; setNeedsDisplay()
    }
    func showAll() { if bands.isEmpty && !zoomed { return }; bands = []; v0 = 0; v1 = 0; dirty = true; setNeedsDisplay() }
    func sectionStats(_ a: Double, _ b: Double) -> NativeGeo.Section? { index.section(a, b) }
    func highest(_ a: Double, _ b: Double) -> Double? { samples.filter { $0.distance >= a && $0.distance <= b }.compactMap { $0.height }.max() }
    /// A few words at the top right (when a recording was made).
    var note = "" { didSet { if note != oldValue { dirty = true; setNeedsDisplay() } } }
    /// [grown]: the same line with more on its end (a recording under way), so what is being looked at stays.
    func data(_ value: [NativeGeo.ProfilePoint], grown: Bool = false) {
        let same = grown || samples.count == value.count && zip(samples, value).allSatisfy { $0.point == $1.point && $0.distance == $1.distance }
        let distance = cursor?.distance
        samples = value; gradesOf = nil; index = ProfileIndex(value); plot()
        if same { cursor = distance.flatMap { NativeGeo.profileAt(value, $0) }; section = range.flatMap { directed($0.0, $0.1) } }
        else { cursor = nil; range = nil; start = nil; section = nil; v0 = 0; v1 = 0; picked = -1; bands = [] }
        dirty = true; setNeedsDisplay()
    }
    func clearInspection() { if cursor == nil && range == nil { return }; cursor = nil; range = nil; start = nil; section = nil; onRange(nil); onLeave(); setNeedsDisplay() }
    func refreshInspection() { if let c = cursor { onInspect(c, false) }; if range != nil { onRange(section) } }
    private func x(_ d: Double) -> CGFloat { left + CGFloat((d - lo) / max(1e-6, hi - lo)) * (right - left) }
    private func y(_ h: Double) -> CGFloat { bottom - CGFloat((h - low) / (high - low)) * (bottom - top) }
    private static func grouped(_ v: Int) -> String { let f = NumberFormatter(); f.numberStyle = .decimal; f.groupingSeparator = ","; return f.string(from: NSNumber(value: v)) ?? String(v) }
    private func label(_ s: String, _ size: CGFloat, _ color: UIColor, bold: Bool = false) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NativeUi.font(size, bold: bold), .foregroundColor: color])
    }
    private func draw(_ s: NSAttributedString, x: CGFloat, baseline: CGFloat, align: NSTextAlignment) {
        // An empty text (no message) has no attributes to read: nothing to draw.
        if s.length == 0 { return }
        let size = s.size(), font = s.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let ox: CGFloat = align == .center ? x - size.width / 2 : align == .right ? x - size.width : x
        s.draw(at: CGPoint(x: ox, y: baseline - (font?.ascender ?? size.height)))
    }
    private func rebuild() {
        dirty = false
        if bounds.width <= 0 || bounds.height <= 0 { return }
        let first = max(0, (plotted.firstIndex { $0.distance >= lo } ?? plotted.count) - 1)
        let last = min(plotted.count - 1, (plotted.lastIndex { $0.distance <= hi } ?? -1) + 1)
        let visible = plotted.isEmpty || last < first ? plotted : Array(plotted[first...last])
        var hs = visible.filter { $0.distance >= lo && $0.distance <= hi }.compactMap { $0.height }
        if hs.isEmpty { hs = visible.compactMap { $0.height } }
        let mn = hs.min() ?? 0, mx = hs.max() ?? 1
        // Round heights (0, 500, 1,000), the graph starting and ending on one.
        let hStep: Double
        if metric == .speed {
            let most = max(2.0, mx * 1.08)
            hStep = Axis.step(most, 3); low = 0; high = ceil(most / hStep) * hStep
        } else {
            let slope = metric == .slope, a = slope ? min(mn, 0) : mn, z = slope ? max(mx, 0) : mx
            let pad = max(slope ? 2.0 : 15.0, (z - a) * 0.08)
            hStep = Axis.step(z - a + 2 * pad, 3)
            low = floor((a - pad) / hStep) * hStep; high = ceil((z + pad) / hStep) * hStep
            if high <= low { high = low + 30 }
        }
        // Steepness is filled from level ground: uphill above it, downhill below.
        let floorY = metric == .slope ? y(0) : bottom
        let line = UIBezierPath(), fill = UIBezierPath()
        var pen = false, lastX: CGFloat = 0
        for p in RouteProfile.chartSamples(visible) {
            guard let h = p.height else { if pen { fill.addLine(to: CGPoint(x: lastX, y: floorY)); fill.close() }; pen = false; continue }
            let px = x(p.distance), py = y(h)
            if pen { line.addLine(to: CGPoint(x: px, y: py)); fill.addLine(to: CGPoint(x: px, y: py)) }
            else { line.move(to: CGPoint(x: px, y: py)); fill.move(to: CGPoint(x: px, y: floorY)); fill.addLine(to: CGPoint(x: px, y: py)) }
            lastX = px; pen = true
        }
        if pen { fill.addLine(to: CGPoint(x: lastX, y: floorY)); fill.close() }
        linePath = line; fillPath = fill
        let format = UIGraphicsImageRendererFormat.default(); format.opaque = false
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        base = renderer.image { r in
            let c = r.cgContext
            NativeUi.paper.setFill(); c.fill(bounds)
            draw(label(metric.axis, 10, NativeUi.muted), x: left, baseline: 13, align: .left)
            let behind = hills && measured
            if behind { draw(label("Elevation (m)", 10, NativeUi.muted), x: bounds.width - 6, baseline: 13, align: .right) }
            else if measured && !note.isEmpty { draw(label(note, 10, NativeUi.muted), x: right, baseline: 13, align: .right) }
            let total = self.total
            draw(label(total >= 1000 ? "Distance (km)" : "Distance (m)", 10, NativeUi.muted), x: (left + right) / 2, baseline: bounds.height - 3, align: .center)
            if !measured { draw(label(metric == .elevation || samples.isEmpty ? message : metric.label + " unavailable", 12, NativeUi.muted), x: bounds.width / 2, baseline: bounds.height / 2, align: .center); return }
            c.setLineWidth(0.7); c.setLineDash(phase: 0, lengths: [3, 4]); c.setStrokeColor(NativeUi.line.cgColor)
            for h in Axis.ticks(low, high, max(1, Int(((high - low) / hStep).rounded()))) {
                let yy = y(h)
                c.move(to: CGPoint(x: left, y: yy)); c.addLine(to: CGPoint(x: right, y: yy)); c.strokePath()
                let tick = hStep < 1 ? String(format: "%.1f", h) : ElevationProfileView.grouped(Int(h.rounded())).replacingOccurrences(of: "-", with: "−")
                draw(label(tick, 10, NativeUi.muted), x: left - 6, baseline: yy + 3.5, align: .right)
            }
            c.setLineDash(phase: 0, lengths: [])
            if behind { drawHills(c, first, last) }
            let span = hi - lo
            let dStep = Axis.step(span, max(2, min(5, Int((right - left) / 70))))
            for d in span > 0 ? Axis.ticks(lo, hi, max(1, Int((span / dStep).rounded()))) : [] {
                let text = total >= 1000 ? Axis.kilometres(d, dStep) : String(Int(d.rounded()))
                draw(label(text, 10, NativeUi.muted), x: x(d), baseline: bottom + 16, align: .center)
            }
            c.setStrokeColor(NativeUi.rgb(167, 178, 168).cgColor)
            c.move(to: CGPoint(x: left, y: bottom)); c.addLine(to: CGPoint(x: right, y: bottom)); c.move(to: CGPoint(x: left, y: top)); c.addLine(to: CGPoint(x: left, y: bottom))
            if metric == .slope { c.move(to: CGPoint(x: left, y: floorY)); c.addLine(to: CGPoint(x: right, y: floorY)) }
            c.strokePath()
            c.saveGState(); c.clip(to: CGRect(x: left, y: 0, width: right - left, height: bottom))
            NativeUi.argb(0x1F587d62).setFill(); for (a, b) in bands { c.fill(CGRect(x: x(a), y: top, width: x(b) - x(a), height: bottom - top)) }
            if !behind { (tint == ElevationProfileView.END ? NativeUi.argb(0x22e87944) : tint.withAlphaComponent(0.13)).setFill(); fill.fill() }
            tint.setStroke(); line.lineWidth = 2; line.lineJoinStyle = .round; line.stroke()
            if gradient && metric == .elevation { drawGradient(c, visible, line, fill) }
            c.restoreGState()
        }
        highlight = renderer.image { r in
            r.cgContext.clip(to: CGRect(x: left, y: 0, width: right - left, height: bottom))
            NativeUi.argb(0x52587d62).setFill(); fill.fill()
        }
    }
    /// The elevation of samples [first]...[last] as a grey shape, its heights down the right.
    private func drawHills(_ c: CGContext, _ first: Int, _ last: Int) {
        if last < first { return }
        let seen = Array(samples[first...last])
        var hs = seen.filter { $0.distance >= lo && $0.distance <= hi }.compactMap { $0.height }
        if hs.isEmpty { hs = seen.compactMap { $0.height } }
        guard let a = hs.min(), let z = hs.max() else { return }
        let pad = max(15.0, (z - a) * 0.08), step = Axis.step(z - a + 2 * pad, 3)
        let from = floor((a - pad) / step) * step, to = max(from + step, ceil((z + pad) / step) * step)
        func yy(_ h: Double) -> CGFloat { bottom - CGFloat((h - from) / (to - from)) * (bottom - top) }
        let shape = UIBezierPath()
        var pen = false, lastX: CGFloat = 0
        for p in RouteProfile.chartSamples(seen) {
            guard let h = p.height else { if pen { shape.addLine(to: CGPoint(x: lastX, y: bottom)); shape.close() }; pen = false; continue }
            let px = x(p.distance)
            if !pen { shape.move(to: CGPoint(x: px, y: bottom)); pen = true }
            shape.addLine(to: CGPoint(x: px, y: yy(h))); lastX = px
        }
        if pen { shape.addLine(to: CGPoint(x: lastX, y: bottom)); shape.close() }
        c.saveGState(); c.clip(to: CGRect(x: left, y: 0, width: right - left, height: bottom))
        (traitCollection.userInterfaceStyle == .dark ? NativeUi.argb(0x40a8afb8) : NativeUi.argb(0x388d9198)).setFill(); shape.fill()
        c.restoreGState()
        for h in Axis.ticks(from, to, max(1, Int(((to - from) / step).rounded()))) {
            draw(label(ElevationProfileView.grouped(Int(h.rounded())), 10, NativeUi.hint), x: right + 5, baseline: yy(h) + 3.5, align: .left)
        }
    }
    private func markerAt(_ i: Int) -> CGPoint? {
        guard let m = marks.getOrNull(i), m.0 >= lo, m.0 <= hi, let h = NativeGeo.profileAt(plotted, m.0)?.height else { return nil }
        return CGPoint(x: x(m.0), y: y(h) - (m.2 >= 0 ? 10 : 7))
    }
    private func drawMarkers(_ c: CGContext) {
        let r: CGFloat = 4.5
        for i in marks.indices {
            guard let at = markerAt(i) else { continue }
            let s: CGFloat = i == picked ? 1.35 : 1, mx = at.x, my = at.y
            if marks[i].2 >= 0 {
                let half: CGFloat = i == picked ? 9 : 7
                FieldUi.drawWaypoint(c, CGRect(x: mx - half, y: my - half, width: half * 2, height: half * 2), marks[i].2, pin: false); continue
            }
            let hut = UIBezierPath()
            hut.move(to: CGPoint(x: mx - r * s, y: my)); hut.addLine(to: CGPoint(x: mx, y: my - r * s)); hut.addLine(to: CGPoint(x: mx + r * s, y: my))
            hut.addLine(to: CGPoint(x: mx + r * 0.75 * s, y: my)); hut.addLine(to: CGPoint(x: mx + r * 0.75 * s, y: my + r * s)); hut.addLine(to: CGPoint(x: mx - r * 0.75 * s, y: my + r * s))
            hut.addLine(to: CGPoint(x: mx - r * 0.75 * s, y: my)); hut.close()
            (i == picked ? ElevationProfileView.END : NativeUi.ink).setFill(); hut.fill()
            NativeUi.paper.setStroke(); hut.lineWidth = 1; hut.stroke()
        }
        guard let at = markerAt(picked) else { return }
        let name = label(marks[picked].1, 11.5, .white, bold: true)
        let w = name.size().width + 16, h: CGFloat = 21
        let bx = (at.x - w / 2).coerceIn(left, max(left, right - w)), by = max(2, at.y - r * 1.4 - 6 - h)
        NativeUi.ink.setFill(); UIBezierPath(roundedRect: CGRect(x: bx, y: by, width: w, height: h), cornerRadius: h / 2).fill()
        name.draw(at: CGPoint(x: bx + 8, y: by + (h - name.size().height) / 2))
    }
    private func markerHit(_ px: CGFloat, _ py: CGFloat) -> Int {
        var best = -1, bestD = CGFloat.greatestFiniteMagnitude
        for i in marks.indices { guard let at = markerAt(i) else { continue }
            let dx = abs(px - at.x), dy = abs(py - at.y)
            if dx < 18 && dy < 26 && dx + dy < bestD { bestD = dx + dy; best = i } }
        return best
    }
    override func draw(_ rect: CGRect) {
        if dirty { rebuild() }
        guard let c = UIGraphicsGetCurrentContext() else { return }
        if let b = base { b.draw(at: .zero) } else { NativeUi.paper.setFill(); c.fill(bounds) }
        if !measured { return }
        drawWalked(c)
        if let selected = range {
            // Zoomed in, only what is in view.
            let a = inPlot(x(min(selected.0, selected.1))), b = inPlot(x(max(selected.0, selected.1)))
            if b > a, let h = highlight { c.saveGState(); c.clip(to: CGRect(x: floor(a), y: 0, width: ceil(b) - floor(a), height: bounds.height)); h.draw(at: .zero); c.restoreGState() }
            for (d, text, color) in [(selected.0, "A", ElevationProfileView.START), (selected.1, "B", ElevationProfileView.END)] {
                let px = x(d)
                if !inView(px) { continue }
                color.setStroke(); c.setLineWidth(1.5); c.move(to: CGPoint(x: px, y: top)); c.addLine(to: CGPoint(x: px, y: bottom)); c.strokePath()
                color.setFill(); c.fillEllipse(in: CGRect(x: px - 8, y: top - 8, width: 16, height: 16))
                let l = label(text, 10, .white, bold: true); l.draw(at: CGPoint(x: px - l.size().width / 2, y: top - l.size().height / 2))
            }
        }
        drawMarkers(c); drawHere(c)
        if let p = cursor, range == nil {
            NativeUi.ink.setStroke(); c.setLineWidth(1); c.move(to: CGPoint(x: x(p.distance), y: top)); c.addLine(to: CGPoint(x: x(p.distance), y: bottom)); c.strokePath()
            if let h = NativeGeo.profileAt(plotted, p.distance)?.height { tint.setFill(); c.fillEllipse(in: CGRect(x: x(p.distance) - 4, y: y(h) - 4, width: 8, height: 8)) }
        }
        tooltip(c, cursor, range)
    }
    private func tooltip(_ c: CGContext, _ p: NativeGeo.ProfilePoint?, _ selected: (Double, Double)?) {
        var lines: [(String, UIColor)]
        if let r = selected {
            guard let s = section else { return }
            if max(x(r.0), x(r.1)) < left || min(x(r.0), x(r.1)) > right { return }
            lines = [("Distance " + ElevationProfileView.distance(s.distance), NativeUi.ink),
                     ("↑ Ascent " + (s.complete ? "\(Int(s.ascent.rounded())) m" : "unavailable"), NativeUi.greenLink),
                     ("↓ Descent " + (s.complete ? "\(Int(s.descent.rounded())) m" : "unavailable"), ElevationProfileView.END)]
            // Between two places on a recording: how long it took.
            if let a = NativeGeo.profileAt(samples, s.start)?.time, let b = NativeGeo.profileAt(samples, s.end)?.time {
                lines.insert(("Time " + TrackLog.time(b - a), NativeUi.ink), at: 1)
                if metric == .speed { lines = Array(lines.prefix(2)) + [(b > a ? "Avg " + FieldGeo.speed(s.distance / (Double(b - a) / 1000)) + " with stops" : "Speed unavailable", NativeUi.ink)] }
            }
        } else {
            guard let p = p else { return }
            // Whole per cent: tenths suggest more than the terrain's heights can say.
            var slope = "Gradient unavailable"
            func percent(_ g: Double) -> String { let n = Int(g.rounded()); return "\(n > 0 ? "+" : n < 0 ? "−" : "")\(abs(n))%" }
            if let g = index.grade(p.distance) { slope = "Gradient " + percent(g) }
            let head: String
            switch metric {
            case .elevation: head = p.height.map { ElevationProfileView.grouped(Int($0.rounded())) + " m" } ?? "Elevation unavailable"
            case .speed: head = p.speed.map { FieldGeo.speed($0) } ?? "Speed unavailable"
            case .slope: head = NativeGeo.profileAt(plotted, p.distance)?.height.map { percent($0) + ($0 >= 0.5 ? " uphill" : $0 <= -0.5 ? " downhill" : "") } ?? "Steepness unavailable"
            }
            if let t = p.time { slope = "\(TrackLog.clock(t)) · \(TrackLog.time(t - (samples.first?.time ?? t))) in" }
            lines = [(head, NativeUi.ink),
                     (ElevationProfileView.distance(p.distance) + " from start", NativeUi.muted),
                     (slope, NativeUi.muted)]
        }
        let texts = lines.map { label($0.0, 11, $0.1) }
        let w = (texts.map { $0.size().width }.max() ?? 0) + 16, line: CGFloat = 15, h = CGFloat(lines.count) * line + 8
        // Beside the bar being moved, never over it: outside the section if it fits, else inside, else the roomier side.
        let anchor = selected.map { inPlot(x(moving == 0 ? $0.0 : $0.1)) } ?? x(p!.distance)
        let other = selected.map { inPlot(x(moving == 0 ? $0.1 : $0.0)) } ?? anchor - 1
        let rx = anchor + 12, lx = anchor - 12 - w, fitsR = rx + w <= right, fitsL = lx >= left
        let side: CGFloat? = anchor >= other ? (fitsR ? rx : fitsL ? lx : nil) : (fitsL ? lx : fitsR ? rx : nil)
        let bx = side ?? (right - anchor > anchor - left ? min(rx, right - w) : max(lx, left)), by = top + 12
        let box = UIBezierPath(roundedRect: CGRect(x: bx, y: by, width: w, height: h), cornerRadius: 6)
        (selected != nil ? NativeUi.chip : NativeUi.surface).setFill(); box.fill()
        (selected != nil ? NativeUi.rgb(128, 161, 138) : NativeUi.line).setStroke(); box.lineWidth = 1; box.stroke()
        for (i, t) in texts.enumerated() { draw(t, x: bx + 8, baseline: by + line * CGFloat(i + 1), align: .left) }
    }
    static func distance(_ m: Double) -> String { m >= 1000 ? String(format: "%.2f km", m / 1000) : "\(Int(m.rounded())) m" }
    private func inspect(_ d: Double) { cursor = NativeGeo.profileAt(samples, d); if let c = cursor { onInspect(c, false) }; setNeedsDisplay() }
    /// Section from A to B in drag order: dragging backwards swaps ascent and descent.
    private func directed(_ from: Double, _ to: Double) -> NativeGeo.Section? {
        guard let s = index.section(from, to) else { return nil }
        return to < from ? NativeGeo.Section(start: s.start, end: s.end, distance: s.distance, ascent: s.descent, descent: s.ascent, complete: s.complete) : s
    }
    private func select(_ from: Double, _ to: Double) { range = (from, to); section = directed(from, to); cursor = NativeGeo.profileAt(samples, to); onRange(section); setNeedsDisplay() }
    /// The chosen section, A then B as dragged (B before A runs it in reverse), or nil;
    /// at least MIN_SPAN long, as Compare takes it.
    func chosen() -> (Double, Double)? {
        guard let r = range else { return nil }
        return abs(r.1 - r.0) >= ElevationProfileView.MIN_SPAN ? r : nil
    }
    /// A and B as dragged, however short.
    func ends() -> (Double, Double)? { range }
    /// One shaded span (a leg focused on), or nil.
    func focusedSpan() -> (Double, Double)? { bands.count == 1 ? bands[0] : nil }
    /// Chooses the section [a] to [b], as a drag would (Compare's saved section).
    func choose(_ a: Double, _ b: Double) { if samples.count >= 2 { select(a, b) } }
    /// Section ends in drag order: A where the drag started, B where it is now.
    func rangeEnds() -> (Coordinate, Coordinate)? {
        guard let r = range, let a = NativeGeo.profileAt(samples, r.0)?.point, let b = NativeGeo.profileAt(samples, r.1)?.point else { return nil }
        return (a, b)
    }

    // ---- Touch: the page does not scroll while the chart is touched ----
    private var scrollHost: UIScrollView? { var v = superview; while let s = v { if let sv = s as? UIScrollView { return sv }; v = s.superview }; return nil }
    private func hold(_ on: Bool) { scrollHost?.isScrollEnabled = !on }
    private func inView(_ px: CGFloat) -> Bool { px >= left - 1 && px <= right + 1 }
    private func inPlot(_ px: CGFloat) -> CGFloat { min(right, max(left, px)) }
    override func touchesBegan(_ set: Set<UITouch>, with event: UIEvent?) {
        if samples.count < 2 || bounds.width == 0 || !measured { return }
        // Before the first finger, or before two that land together (one call for both).
        if touches.isEmpty { kept = range }
        for t in set where !touches.contains(where: { $0 === t }) { touches.append(t) }
        hold(true)
        if touches.count == 1 {
            let e = touches[0].location(in: self)
            pinching = false; grabEnd = -1
            if let r = range {
                func away(_ d: Double) -> CGFloat { let px = x(d); return inView(px) ? abs(px - e.x) : .greatestFiniteMagnitude }
                let da = away(r.0), db = away(r.1)
                if min(da, db) <= 22 { grabEnd = da <= db ? 0 : 1; moving = grabEnd; grabOther = grabEnd == 0 ? r.1 : r.0; start = nil; return }
            }
            let d = distanceAt(e.x); start = d; downX = e.x; moved = false; moving = 1; range = nil; section = nil; onRange(nil); inspect(d)
        } else if touches.count == 2 {
            pinching = true; grabEnd = -1; start = nil; cursor = nil; picked = -1; onLeave()
            if let k = kept { select(k.0, k.1) } else { range = nil; section = nil; onRange(nil) }
            if !zoomed { v0 = 0; v1 = total }
            anchorA = distanceAt(touches[0].location(in: self).x); anchorB = distanceAt(touches[1].location(in: self).x); setNeedsDisplay()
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
            dirty = true; setNeedsDisplay(); return
        }
        let ex = first.location(in: self).x
        if grabEnd >= 0 { let d = distanceAt(ex); if grabEnd == 0 { select(d, grabOther) } else { select(grabOther, d) }; return }
        guard let from = start else { return }
        let d = distanceAt(ex); moved = moved || abs(ex - downX) >= 4
        if moved { select(from, d) } else { inspect(d) }
    }
    override func touchesEnded(_ set: Set<UITouch>, with event: UIEvent?) {
        let wasFirst = touches.first.map { set.contains($0) } ?? false
        let e = touches.first?.location(in: self) ?? .zero
        touches.removeAll { set.contains($0) }
        if !touches.isEmpty { if pinching { return }; return }
        hold(false)
        if pinching { pinching = false; return }
        if grabEnd >= 0 { grabEnd = -1; picked = -1; return }
        guard wasFirst, let from = start else { return }
        start = nil
        let d = distanceAt(e.x)
        if moved { picked = -1; select(from, d); return }
        let now = CACurrentMediaTime()
        if zoomed && now - lastTapAt < 0.3 && abs(e.x - lastTapX) < 30 { lastTapAt = 0; resetZoom(); cursor = nil; picked = -1; onLeave(); if let k = tapKept { select(k.0, k.1) }; setNeedsDisplay(); return }
        lastTapAt = now; lastTapX = e.x; tapKept = kept
        let hit = markerHit(e.x, e.y)
        if hit >= 0 { picked = hit; cursor = nil; range = nil; section = nil; onRange(nil); if let p = NativeGeo.profileAt(samples, marks[hit].0) { onInspect(p, false) }; setNeedsDisplay(); return }
        picked = -1; range = nil; section = nil; onRange(nil); inspect(d)
    }
    override func touchesCancelled(_ set: Set<UITouch>, with event: UIEvent?) {
        touches.removeAll { set.contains($0) }
        if !touches.isEmpty { return }
        hold(false)
        if grabEnd >= 0 { grabEnd = -1; return }
        start = nil; pinching = false; cursor = nil; range = nil; section = nil; onRange(nil); onLeave(); setNeedsDisplay()
    }
}
