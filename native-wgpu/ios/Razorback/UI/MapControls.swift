import UIKit

/// The map's chrome (MapControls.kt): the menu launcher and locate button (top left),
/// the 2D/3D switch (top), compass and layers button (top right), the scale bar (bottom
/// left) and the compact attribution (bottom right). There are no zoom buttons.
enum MapControls {
    /// The white rounded map button, as the Capacitor/MapLibre controls.
    static func tile(_ view: UIView, radius: CGFloat = 8) {
        view.backgroundColor = NativeUi.surface; view.layer.cornerRadius = radius; view.elevate(2)
    }
    /// A map button with a drawn icon ([size] pt square, drawn in a 24-unit box).
    static func iconButton(_ description: String, size: CGFloat = 24, _ icon: @escaping (CGContext, CGRect) -> Void, _ action: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(type: .custom)
        tile(b); b.accessibilityLabel = description; b.action = action
        let art = DrawnView(icon); art.isUserInteractionEnabled = false
        b.addSubview(art); art.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([art.centerXAnchor.constraint(equalTo: b.centerXAnchor), art.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                                     art.widthAnchor.constraint(equalToConstant: size), art.heightAnchor.constraint(equalToConstant: size)])
        return b
    }
    /// The menu launcher (three lines; opens search and saved routes).
    static func logo(_ assets: AssetSource, _ action: @escaping () -> Void) -> ActionButton {
        let b = iconButton("Razorback Maps — open planner", menuIcon, action)
        b.layer.cornerRadius = 10
        return b
    }
    /// Three horizontal lines with round ends.
    static let menuIcon: (CGContext, CGRect) -> Void = { c, b in
        let u = b.width / 24
        c.setStrokeColor(NativeUi.ink.cgColor); c.setLineWidth(2.2 * u); c.setLineCap(.round)
        for y: CGFloat in [6, 12, 18] { c.move(to: CGPoint(x: b.minX + 4 * u, y: b.minY + y * u)); c.addLine(to: CGPoint(x: b.minX + 20 * u, y: b.minY + y * u)) }
        c.strokePath()
    }
    /// Capacitor's locate icon: ring, centre dot and four ticks; [filled] while the map follows.
    static func locateIcon(_ color: @escaping () -> UIColor, filled: @escaping () -> Bool = { false }) -> (CGContext, CGRect) -> Void {
        return { c, b in
            let u = b.width / 24, cx = b.midX, cy = b.midY
            c.setStrokeColor(color().cgColor); c.setFillColor(color().cgColor); c.setLineWidth(2 * u)
            c.strokeEllipse(in: CGRect(x: cx - 7 * u, y: cy - 7 * u, width: 14 * u, height: 14 * u))
            for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
                c.move(to: CGPoint(x: cx + CGFloat(dx) * 7 * u, y: cy + CGFloat(dy) * 7 * u)); c.addLine(to: CGPoint(x: cx + CGFloat(dx) * 11 * u, y: cy + CGFloat(dy) * 11 * u))
            }
            c.strokePath()
            let d: CGFloat = filled() ? 7 : 3
            c.fillEllipse(in: CGRect(x: cx - d * u, y: cy - d * u, width: 2 * d * u, height: 2 * d * u))
        }
    }
    /// Two stacked map sheets (the Capacitor layers icon).
    static let layersIcon: (CGContext, CGRect) -> Void = { c, b in
        let u = b.width / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.minX + x * u, y: b.minY + y * u) }
        c.setStrokeColor(NativeUi.ink.cgColor); c.setLineWidth(1.8 * u); c.setLineJoin(.round); c.setLineCap(.round)
        c.move(to: p(12, 3)); c.addLine(to: p(21, 8)); c.addLine(to: p(12, 13)); c.addLine(to: p(3, 8)); c.closePath()
        for dy: CGFloat in [4.5, 9] { c.move(to: p(3, 8 + dy)); c.addLine(to: p(12, 13 + dy)); c.addLine(to: p(21, 8 + dy)) }
        c.strokePath()
    }
    /// The compact "i" attribution icon.
    static let infoIcon: (CGContext, CGRect) -> Void = { c, b in
        let cx = b.midX, cy = b.midY, r = b.width * 0.42
        c.setFillColor(NativeUi.ink.cgColor); c.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        c.setFillColor(NativeUi.surface.cgColor)
        c.fillEllipse(in: CGRect(x: cx - r * 0.13, y: cy - r * 0.45 - r * 0.13, width: r * 0.26, height: r * 0.26))
        c.addPath(UIBezierPath(roundedRect: CGRect(x: cx - r * 0.12, y: cy - r * 0.18, width: r * 0.24, height: r * 0.73), cornerRadius: r * 0.06).cgPath); c.fillPath()
    }

    /// MapLibre's compass: dark north and grey south needle, turned with the map.
    final class Compass: ActionButton {
        var bearing: Float = 0 { didSet { if abs(bearing - oldValue) > 0.2 { needle.setNeedsDisplay() } } }
        private lazy var needle = DrawnView { [unowned self] c, b in
            let cx = b.midX, cy = b.midY, r = min(b.width, b.height) * 0.32
            c.translateBy(x: cx, y: cy); c.rotate(by: CGFloat(-self.bearing) * .pi / 180)
            c.setFillColor(NativeUi.ink.cgColor)
            c.move(to: CGPoint(x: 0, y: -r)); c.addLine(to: CGPoint(x: r * 0.42, y: 0)); c.addLine(to: CGPoint(x: -r * 0.42, y: 0)); c.closePath(); c.fillPath()
            c.setFillColor(NativeUi.rgb(170, 178, 174).cgColor)
            c.move(to: CGPoint(x: 0, y: r)); c.addLine(to: CGPoint(x: r * 0.42, y: 0)); c.addLine(to: CGPoint(x: -r * 0.42, y: 0)); c.closePath(); c.fillPath()
        }
        init(_ action: @escaping () -> Void) {
            super.init(frame: .zero)
            MapControls.tile(self); accessibilityLabel = "Reset bearing to north"; self.action = action
            needle.isUserInteractionEnabled = false
            pin(needle, top: 0, leading: 0, bottom: 0, trailing: 0)
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    /// The 2D | 3D segmented switch; the active side is filled dark green.
    final class Perspective: UIView {
        private let flat = ActionButton(type: .custom), relief = ActionButton(type: .custom)
        init(_ choose: @escaping (Bool) -> Void) {
            super.init(frame: .zero)
            MapControls.tile(self, radius: 10)
            for (b, label, description, value) in [(flat, "2D", "Show the map in 2D", false), (relief, "3D", "Show the map in 3D", true)] {
                b.setTitle(label, for: .normal); b.titleLabel?.font = NativeUi.font(12); b.accessibilityLabel = description
                b.layer.cornerRadius = 8; b.action = { choose(value) }
            }
            let row = UIStackView(arrangedSubviews: [flat, relief]); row.axis = .horizontal; row.distribution = .fillEqually
            pin(row, top: 3, leading: 3, bottom: 3, trailing: 3)
            flat.widthAnchor.constraint(equalToConstant: 38).isActive = true
            set(true)
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ threeD: Bool) {
            for (view, active) in [(flat, !threeD), (relief, threeD)] {
                view.setTitleColor(active ? NativeUi.onInk : NativeUi.ink, for: .normal)
                view.backgroundColor = active ? NativeUi.ink : .clear
                view.isSelected = active
                view.accessibilityTraits = active ? [.button, .selected] : .button
            }
        }
    }

    /// MapLibre's ScaleControl (at most 100 pt, metric) measured at the map centre.
    final class Scale: UIView {
        private var label = "", bar: CGFloat = 0
        override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .clear; isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        func update(_ pose: CameraPose) {
            let ppm = CameraMath.pixelsPerMeter(pose, 1.0)
            if !ppm.isFinite || ppm <= 0 { if bar != 0 { bar = 0; setNeedsDisplay() }; return }
            let max = 100 / ppm, rounded = Scale.round(max)
            let next = rounded >= 1000 ? "\(Scale.fmt(rounded / 1000)) km" : "\(Scale.fmt(rounded)) m"
            let width = CGFloat(rounded / max * 100)
            if next != label || abs(width - bar) >= 0.5 { label = next; bar = width; accessibilityLabel = "Scale \(next)"; setNeedsDisplay() }
        }
        private static func fmt(_ v: Double) -> String { v == floor(v) ? String(Int64(v)) : String(format: "%.1f", v) }
        /// MapLibre's getRoundNum: 1, 2, 3 or 5 times a power of ten.
        static func round(_ value: Double) -> Double {
            let pow10 = pow(10.0, floor(log10(Swift.max(1.0, value)))), d = value / pow10
            return pow10 * (d >= 10 ? 10 : d >= 5 ? 5 : d >= 3 ? 3 : d >= 2 ? 2 : d >= 1 ? 1 : d)
        }
        override func draw(_ rect: CGRect) {
            guard bar > 0, let c = UIGraphicsGetCurrentContext() else { return }
            let w: CGFloat = 2, right = min(bar, bounds.width), h = bounds.height
            c.setFillColor(UIColor(white: 0, alpha: 0.2).cgColor); c.fill(CGRect(x: 0, y: 0, width: right, height: h))
            c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(w)
            c.move(to: CGPoint(x: w / 2, y: 0)); c.addLine(to: CGPoint(x: w / 2, y: h - w / 2)); c.addLine(to: CGPoint(x: right - w / 2, y: h - w / 2)); c.addLine(to: CGPoint(x: right - w / 2, y: 0))
            c.strokePath()
            let shadow = NSShadow(); shadow.shadowBlurRadius = 2; shadow.shadowColor = UIColor(white: 0, alpha: 0.6)
            let text = NSAttributedString(string: label, attributes: [.font: NativeUi.font(12), .foregroundColor: UIColor.white, .shadow: shadow])
            text.draw(at: CGPoint(x: 6, y: (h - text.size().height) / 2))
        }
    }
}
