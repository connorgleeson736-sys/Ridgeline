import UIKit

/// Te Araroa's food stops and shops as round badges with a white symbol, like the waypoints
/// (FoodIcons.kt): supermarket (a trolley), store (a bag), café (a cup), a box to send (a parcel).
enum FoodIcons {
    private static var images: [String: MapSpriteImage] = [:]
    private static let lock = NSLock()
    /// Gives the map (Core, without UIKit) its badges.
    static func install() { MapLayerRules.foodBadge = { kind, size in image(kind, size) } }
    /// The badge [size] points across, for the map's label atlas.
    static func image(_ kind: String, _ size: Int) -> MapSpriteImage {
        lock.lock(); defer { lock.unlock() }
        let key = "\(kind):\(size)"
        if let i = images[key] { return i }
        let s = CGFloat(size)
        let i = MapSprites.drawn(CGSize(width: s, height: s)) { c, r in draw(c, kind, CGPoint(x: r.midX, y: r.midY), s / 2) }
        images[key] = i; return i
    }
    /// The badge for lists.
    static func view(_ kind: String, _ size: CGFloat) -> UIView {
        let v = BadgeView(kind); v.backgroundColor = .clear; v.isOpaque = false
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([v.widthAnchor.constraint(equalToConstant: size), v.heightAnchor.constraint(equalToConstant: size)])
        return v
    }
    private final class BadgeView: UIView {
        let kind: String
        init(_ kind: String) { self.kind = kind; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ rect: CGRect) {
            guard let c = UIGraphicsGetCurrentContext() else { return }
            FoodIcons.draw(c, kind, CGPoint(x: bounds.midX, y: bounds.midY), min(bounds.width, bounds.height) / 2)
        }
    }
    static func colour(_ kind: String) -> UIColor { NativeUi.argb(MapLayerRules.foodColour(kind)) }
    /// The badge centred on [o], [radius] points (y down).
    static func draw(_ c: CGContext, _ kind: String, _ o: CGPoint, _ radius: CGFloat) {
        let fill = colour(kind)
        c.setFillColor(UIColor(white: 0, alpha: 60 / 255).cgColor)
        c.fillEllipse(in: CGRect(x: o.x - radius + 0.2, y: o.y - radius + 0.7, width: 2 * radius - 0.4, height: 2 * radius - 0.4))
        let r = radius - 0.6
        c.setFillColor(fill.cgColor); c.fillEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r))
        c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(1.4)
        let e = r - 0.7; c.strokeEllipse(in: CGRect(x: o.x - e, y: o.y - e, width: 2 * e, height: 2 * e))
        symbol(c, kind, o.x, o.y, r * 0.5, fill)
    }
    private static func symbol(_ c: CGContext, _ kind: String, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ fill: UIColor) {
        func p(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + s * dx, y: y + s * dy) }
        func rect(_ l: CGFloat, _ t: CGFloat, _ r: CGFloat, _ b: CGFloat) -> CGRect { CGRect(x: x + s * l, y: y + s * t, width: s * (r - l), height: s * (b - t)) }
        UIColor.white.setFill(); UIColor.white.setStroke()
        switch kind {
        case "supermarket": // A trolley: handle, basket, wheels.
            let h = UIBezierPath(); h.move(to: p(-1.05, -0.8)); h.addLine(to: p(-0.7, -0.8)); h.addLine(to: p(-0.4, 0.35)); h.addLine(to: p(0.75, 0.35))
            h.lineWidth = s * 0.2; h.lineCapStyle = .round; h.lineJoinStyle = .round; h.stroke()
            let b = UIBezierPath(); b.move(to: p(-0.62, -0.5)); b.addLine(to: p(1.0, -0.5)); b.addLine(to: p(0.8, 0.18)); b.addLine(to: p(-0.45, 0.18)); b.close(); b.fill()
            UIBezierPath(ovalIn: rect(-0.5, 0.58, -0.1, 0.98)).fill(); UIBezierPath(ovalIn: rect(0.4, 0.58, 0.8, 0.98)).fill()
        case "store": // A shopping bag with a handle.
            UIBezierPath(roundedRect: rect(-0.8, -0.4, 0.8, 0.95), cornerRadius: s * 0.15).fill()
            let h = UIBezierPath(arcCenter: p(0, -0.525), radius: s * 0.42, startAngle: .pi, endAngle: 2 * .pi, clockwise: true); h.lineWidth = s * 0.2; h.stroke()
        case "cafe": // A cup with a handle, on a saucer, steaming.
            let cup = UIBezierPath(); cup.move(to: p(-0.85, -0.55)); cup.addLine(to: p(0.55, -0.55)); cup.addLine(to: p(0.45, 0.45))
            cup.addQuadCurve(to: p(0.15, 0.7), controlPoint: p(0.4, 0.7)); cup.addLine(to: p(-0.45, 0.7)); cup.addQuadCurve(to: p(-0.75, 0.45), controlPoint: p(-0.7, 0.7)); cup.close(); cup.fill()
            UIBezierPath(roundedRect: rect(-1.0, 0.82, 0.75, 1.0), cornerRadius: s * 0.09).fill()
            let h = UIBezierPath(ovalIn: rect(0.4, -0.36, 0.96, 0.2)); h.lineWidth = s * 0.18; h.stroke()
            for dx: CGFloat in [-0.45, -0.05] {
                let st = UIBezierPath(); st.move(to: p(dx, -0.75)); st.addQuadCurve(to: p(dx, -1.15), controlPoint: p(dx + 0.2, -0.95))
                st.lineWidth = s * 0.13; st.lineCapStyle = .round; st.stroke()
            }
        default: // A parcel with tape.
            UIBezierPath(roundedRect: rect(-0.9, -0.7, 0.9, 0.85), cornerRadius: s * 0.12).fill()
            fill.setFill(); UIBezierPath(rect: rect(-0.13, -0.7, 0.13, 0.85)).fill(); UIBezierPath(rect: rect(-0.9, -0.2, 0.9, -0.06)).fill()
        }
    }
}
