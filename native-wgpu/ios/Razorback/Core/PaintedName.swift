import Foundation

/// A name painted onto the map like print on a paper map (PaintedName.kt): each
/// letter's filled outline as overlay lines on the ground (widths in Mercator units, so
/// the lettering scales, tilts and drapes over the terrain with the map and never moves
/// on it), laid along a curve. The only thing about it that depends on the camera is
/// which way it reads. The letters' outlines come from the platform's fonts (Map/).
enum PaintedName {
    /// Font units per em.
    static let UNITS = 100.0
    /// Letter spacing (em), as the website's.
    static let TRACKING = 0.36
    /// Fill rows across the lettering's height.
    private static let ROWS = 28
    /// A letter in font units (y down, baseline at 0): its closed outlines and advance.
    struct Glyph { let contours: [[[Double]]]; let advance: Double }
    /// The letters of a text and the text's ink extent (y, font units).
    struct Font {
        let glyphs: [Glyph]; let top: Double; let bottom: Double
        var width: Double { glyphs.sumOf { $0.advance } + TRACKING * UNITS * Double(glyphs.count - 1) }
        var height: Double { bottom - top }
    }
    /// A curve with its lengths; points before its start or past its end continue straight on.
    private struct Curve {
        let x: [Double], y: [Double], s: [Double]
        init(_ points: [VectorTile.Point]) {
            x = points.map { $0.x }; y = points.map { $0.y }
            var s = [Double](repeating: 0, count: points.count)
            for i in 1..<max(1, points.count) { s[i] = s[i - 1] + hypot(x[i] - x[i - 1], y[i] - y[i - 1]) }
            self.s = s
        }
        var length: Double { s.last! }
        func at(_ t: Double) -> (Double, Double) {
            var i = 1
            while i < x.count - 1 && s[i] < t { i += 1 }
            let f = (t - s[i - 1]) / max(1e-15, s[i] - s[i - 1])
            return (x[i - 1] + (x[i] - x[i - 1]) * f, y[i - 1] + (y[i] - y[i - 1]) * f)
        }
    }
    /// The direction (unit, Mercator) from the name's first letter to its last along
    /// [curve], written [height] tall (Mercator units) and not reversed.
    static func chord(_ font: Font, _ curve: [VectorTile.Point], _ height: Double) -> (Double, Double) {
        let c = Curve(curve); let half = font.width * height / font.height / 2; let m = c.length / 2
        let a = c.at(m - half), b = c.at(m + half); let l = max(1e-15, hypot(b.0 - a.0, b.1 - a.1))
        return ((b.0 - a.0) / l, (b.1 - a.1) / l)
    }
    /// Whether a name along [chord] reads upside down (right to left on screen) at map
    /// [bearing] (degrees, clockwise): with [was], it turns only once clearly so.
    static func reversed(_ chord: (Double, Double), _ bearing: Double, _ was: Bool?) -> Bool {
        let b = bearing * 0.017453292519943295
        let right = chord.0 * cos(b) + chord.1 * sin(b)
        guard let was = was else { return right < 0 }
        return was ? right < 0.2 : right < -0.2
    }
    /// Whether [p] (Mercator) falls on the name as [lines] paints it: within about its
    /// height of the letters' middles, along the span the letters take.
    static func covers(_ font: Font, _ curve: [VectorTile.Point], _ height: Double, _ above: Double, _ p: VectorTile.Point) -> Bool {
        if curve.count < 2 || font.height <= 0 { return false }
        let c = Curve(curve)
        if c.length <= 0 { return false }
        let total = font.width * height / font.height, mid = c.length / 2, d = max(total * 0.02, 1e-12)
        var s = mid - total / 2
        while s <= mid + total / 2 {
            let a = c.at(s - d), b = c.at(s + d)
            var tx = b.0 - a.0, ty = b.1 - a.1; let l = hypot(tx, ty)
            if l > 0 {
                tx /= l; ty /= l
                var nx = -ty, ny = tx
                if ny > 0 { nx = -nx; ny = -ny }
                let o = c.at(s)
                if hypot(p.x - (o.0 + nx * above), p.y - (o.1 + ny * above)) < height * 0.9 { return true }
            }
            s += total / 60
        }
        return false
    }
    /// The lines painting [font]'s text [height] tall (Mercator units: the ink's height)
    /// centred on [curve]'s middle, letter by letter along it, each letter turned to the
    /// curve there; [above]: how far its middle sits north of the curve (Mercator).
    /// [reversed]: read from the curve's end to its start (kept upright).
    static func lines(_ font: Font, _ curve: [VectorTile.Point], _ height: Double, _ reversed: Bool, _ above: Double, _ color: Int32, _ halo: Int32, _ order: Int) -> [TopographyStyle.Line] {
        if curve.count < 2 || font.height <= 0 { return [] }
        let c = Curve(curve)
        if c.length <= 0 { return [] }
        let k = height / font.height, mid = c.length / 2, total = font.width * k
        let spacing = font.height / Double(ROWS), middle = (font.top + font.bottom) / 2
        let row = -Float(spacing * k * 1.3), edge = -Float(spacing * k * 0.8), ring = -Float(height * 0.24)
        var halos: [TopographyStyle.Line] = [], fills: [TopographyStyle.Line] = []
        var u = 0.0
        for g in font.glyphs {
            let centre = u + g.advance / 2; u += g.advance + TRACKING * UNITS
            let s = reversed ? mid + total / 2 - centre * k : mid - total / 2 + centre * k
            // The letter turned to the curve's general line across it (not one point's).
            let d = max(g.advance * k / 2, total * 0.02); let a = c.at(s - d), b = c.at(s + d)
            var tx = b.0 - a.0, ty = b.1 - a.1; let l = hypot(tx, ty)
            if l <= 0 { continue }
            tx /= l; ty /= l
            // North of the curve, whichever way the name reads.
            var nx = -ty, ny = tx
            if ny > 0 { nx = -nx; ny = -ny }
            let o = c.at(s); let ox = o.0 + nx * above, oy = o.1 + ny * above
            if reversed { tx = -tx; ty = -ty }
            let dx = -ty, dy = tx
            func world(_ x: Double, _ y: Double) -> VectorTile.Point {
                let lx = (x - g.advance / 2) * k, ly = (y - middle) * k
                return VectorTile.Point(ox + lx * tx + ly * dx, oy + lx * ty + ly * dy)
            }
            for contour in g.contours {
                var ring2 = contour.map { world($0[0], $0[1]) }; ring2.append(world(contour[0][0], contour[0][1]))
                halos.append(TopographyStyle.Line(points: ring2, color: halo, width: ring, dash: 0, gap: 0, order: order))
                fills.append(TopographyStyle.Line(points: ring2, color: color, width: edge, dash: 0, gap: 0, order: order + 1))
            }
            for r in 0..<ROWS {
                let y = font.top + (Double(r) + 0.5) * spacing
                for (x0, x1) in spans(g.contours, y) where abs(x1 - x0) > 1e-9 {
                    fills.append(TopographyStyle.Line(points: [world(x0, y), world(x1, y)], color: color, width: row, dash: 0, gap: 0, order: order + 1))
                }
            }
        }
        return halos + fills
    }
    /// The inside of [contours] along the row [y] (non-zero winding, as fonts are filled).
    static func spans(_ contours: [[[Double]]], _ y: Double) -> [(Double, Double)] {
        var hits: [(Double, Int)] = []
        for c in contours { for i in c.indices {
            let a = c[i], b = c[(i + 1) % c.count]
            if (a[1] <= y) == (b[1] <= y) { continue }
            hits.append((a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]), b[1] > a[1] ? 1 : -1))
        } }
        hits = hits.sortedBy { $0.0 }
        var out: [(Double, Double)] = []; var winding = 0; var start = 0.0
        for (x, d) in hits {
            let was = winding; winding += d
            if was == 0 && winding != 0 { start = x } else if was != 0 && winding == 0 { out.append((start, x)) }
        }
        return out
    }
}
