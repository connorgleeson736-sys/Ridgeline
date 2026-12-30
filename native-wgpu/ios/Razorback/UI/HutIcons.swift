import UIKit

/// The map's hut and bivouac symbols (HutIcons.kt, the website's huts.js), in the hut names'
/// cream with a dark outline: a small hut, and NZ Topo50's own bivouac, a rock shelter's round
/// mouth on a ground line.
enum HutIcons {
    private static var images: [String: MapSpriteImage] = [:]
    private static let lock = NSLock()
    /// Gives the map (Core, without UIKit) its symbols.
    static func install() { MapLayerRules.hutSymbol = { kind, zoom in image(kind, zoom < 13 ? 17 : zoom < 14.5 ? 19 : 22) } }
    /// The symbol [size] points across, for the map's label atlas.
    private static func image(_ kind: String, _ size: Int) -> MapSpriteImage {
        lock.lock(); defer { lock.unlock() }
        let key = "\(kind):\(size)"
        if let i = images[key] { return i }
        let i = MapSprites.drawn(CGSize(width: size, height: size)) { c, r in draw(c, kind, r) }
        images[key] = i; return i
    }
    /// The ring round the hut whose page is open, in an open track's yellow with the symbols' dark edge.
    static let ring = MapSprites.drawn(CGSize(width: 42, height: 42)) { c, r in
        let circle = CGRect(x: r.midX - 17, y: r.midY - 17, width: 34, height: 34)
        c.setStrokeColor(NativeUi.argb(Int32(bitPattern: 0xFF233D34)).cgColor); c.setLineWidth(6); c.strokeEllipse(in: circle)
        c.setStrokeColor(NativeUi.argb(Int32(bitPattern: 0xFFFFC94A)).cgColor); c.setLineWidth(3.4); c.strokeEllipse(in: circle)
    }
    /// Both, side by side, for the Layers panel.
    static let key: (CGContext, CGRect) -> Void = { c, b in
        draw(c, "hut", CGRect(x: b.minX, y: b.minY, width: b.height, height: b.height))
        draw(c, "bivouac", CGRect(x: b.maxX - b.height, y: b.minY, width: b.height, height: b.height))
    }
    private static func lines(_ v: [(CGFloat, CGFloat)]) -> CGPath {
        let p = CGMutablePath(); p.addLines(between: v.map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath(); return p
    }
    /// Both are drawn in a 20 by 20 box. Walls under wide eaves, a chimney, and its door.
    private static let hut = lines([(10, 2.6), (18, 9.7), (16.6, 11.3), (15.6, 10.4), (15.6, 17), (4.4, 17), (4.4, 10.4), (3.4, 11.3), (2, 9.7), (4.9, 7.1), (4.9, 3.9), (7, 3.9), (7, 5.3)])
    private static let door = lines([(8.3, 17), (8.3, 12.2), (11.7, 12.2), (11.7, 17)])
    /// Topo50's proportions: the disc cut 0.72 of its radius below its middle, the line 1.7 out each way.
    private static let bivouac: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 1.7, y: 13.5)); p.addLine(to: CGPoint(x: 6.36, y: 13.5))
        // Over the top: angles grow clockwise on screen (y down), which UIKit's paths call clockwise: false.
        p.addArc(center: CGPoint(x: 10, y: 10), radius: 5.05, startAngle: 136.1 * .pi / 180, endAngle: 403.9 * .pi / 180, clockwise: false)
        p.addLine(to: CGPoint(x: 18.3, y: 13.5)); p.addLine(to: CGPoint(x: 18.3, y: 15.1)); p.addLine(to: CGPoint(x: 1.7, y: 15.1)); p.closeSubpath()
        return p
    }()
    /// [kind] filling the square [box] (y down).
    static func draw(_ c: CGContext, _ kind: String, _ box: CGRect) {
        let body = kind == "bivouac" ? bivouac : hut, edge = NativeUi.argb(Int32(bitPattern: 0xFF233D34)).cgColor, cream = NativeUi.argb(Int32(bitPattern: 0xFFF6DB94)).cgColor
        c.saveGState(); c.translateBy(x: box.minX, y: box.minY); c.scaleBy(x: box.width / 20, y: box.height / 20)
        c.setStrokeColor(edge); c.setLineWidth(2.8); c.setLineJoin(.round); c.addPath(body); c.strokePath()
        c.setFillColor(cream); c.addPath(body); c.fillPath()
        if kind != "bivouac" { c.setFillColor(edge); c.addPath(door); c.fillPath() }
        c.restoreGState()
    }
}
