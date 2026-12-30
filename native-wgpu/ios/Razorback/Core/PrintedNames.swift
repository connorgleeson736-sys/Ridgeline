import Foundation

/// The hut and track names of LINZ's Topo50 picture, where they are printed, and what each
/// names (assets search/printed-names.txt, made by website/tools/topo-print). The names are part
/// of the picture, so a tap on one is matched here. (PrintedNames.kt)
struct PrintedNames {
    /// A printed name's middle, half its width and height and its slope, in zoom-15 pixels; the
    /// hut, or the point on the track nearest the word; and the hut's name (nil: a track).
    struct Name {
        let x: Double, y: Double, w: Double, h: Double
        let at: Coordinate
        let hut: String?
        fileprivate let c: Double, s: Double
        /// How far a place is outside the name's box (0 inside).
        func outside(_ px: Double, _ py: Double) -> Double {
            let dx = px - x, dy = py - y
            let along = abs(dx * c + dy * s) - w, across = abs(dy * c - dx * s) - h
            return hypot(max(0, along), max(0, across))
        }
    }
    private static let world = 8388608.0
    /// Names can be read, and so tapped, from this map zoom.
    static let MIN_ZOOM = 12.0
    /// A tap this close (points) to a name is on it.
    static let TAP_DP = 6.0
    private let rows: [Name]

    init(_ text: String) {
        rows = text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 7 else { return nil }
            let n = f.prefix(7).compactMap { Double($0) }
            guard n.count == 7 else { return nil }
            let turn = n[4] * .pi / 180
            let at = Coordinate(n[5] / PrintedNames.world * 360 - 180, CameraMath.latitude(n[6] / PrintedNames.world))
            let hut = f.count > 7 && !f[7].isEmpty ? String(f[7]) : nil
            return Name(x: n[0], y: n[1], w: n[2] / 2, h: n[3] / 2, at: at, hut: hut, c: cos(turn), s: sin(turn))
        }
    }
    /// The name at a place on the map (0–1 across the world), within [margin] points at [zoom].
    func at(_ mx: Double, _ my: Double, _ zoom: Double, _ margin: Double) -> Name? {
        let x = mx * PrintedNames.world, y = my * PrintedNames.world
        let reach = margin * PrintedNames.world / (512.0 * pow(2.0, zoom))
        var best: Name?, bestAway = 0.0, bestMiddle = 0.0
        for n in rows {
            let far = n.w + n.h + reach
            if abs(n.y - y) > far || abs(n.x - x) > far { continue }
            let away = n.outside(x, y)
            if away > reach { continue }
            let middle = hypot(n.x - x, n.y - y)
            if best == nil || away < bestAway || away == bestAway && middle < bestMiddle { best = n; bestAway = away; bestMiddle = middle }
        }
        return best
    }
}
