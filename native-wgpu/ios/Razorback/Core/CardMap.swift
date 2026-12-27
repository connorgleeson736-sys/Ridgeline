import Foundation

/// The small NZ Topo map on the recording's card (CardMap.kt): what it shows. Drawn by
/// CardMapImage in the app, for the Lock Screen and the opened Dynamic Island.
enum CardMap {
    /// How far the card's zoom button shows: about 1 km, about 2.5 km, the whole route.
    static let STEPS = 3
    private static let AROUND = 40_075_016.686
    /// Metres over the map's height at the first two.
    private static let SPAN = [1000.0, 2500.0]
    /// The whole route, at most this far over the map's height (then about where you are).
    private static let FARTHEST = 60_000.0
    /// What is ahead of you is given this much of the map's height and width, from its middle:
    /// little enough that a shallower cut of the same picture (the Dynamic Island) keeps the dot.
    private static let LEAN = 0.2
    /// How far the dot moves before the map is drawn again, in points (about 50 m at the closest).
    private static let MOVE = 8.0
    static let TOPO_ZOOM = 17
    private static let LEAST_ZOOM = 5
    static func x(_ p: Coordinate) -> Double { (p.longitude + 180) / 360 }
    static func y(_ p: Coordinate) -> Double { (1 - asinh(tan(p.latitude * .pi / 180)) / .pi) / 2 }
    static func label(_ step: Int, _ guided: Bool) -> String { step == 0 ? "1 km" : step == 1 ? "2.5 km" : guided ? "Route" : "Walk" }

    struct Tile: Hashable { let x: Int, y: Int }
    /// [x],[y]: the map's middle in the world square (0–1); [scale]: world units to one point
    /// of a map [w] × [h] points.
    struct View {
        let x: Double, y: Double, scale: Double, w: Double, h: Double
        func px(_ p: Coordinate) -> Double { (CardMap.x(p) - x) / scale + w / 2 }
        func py(_ p: Coordinate) -> Double { (CardMap.y(p) - y) / scale + h / 2 }
        /// The tile zoom with at least about a tile pixel to each of the picture's ([density] to a point).
        func zoom(_ density: Double) -> Int { min(max(Int((log2(density / (256 * scale)) - 0.35).rounded(.up)), LEAST_ZOOM), TOPO_ZOOM) }
        /// The tiles under it at [z], the one with [at] first.
        func tiles(_ z: Int, _ at: Coordinate) -> [Tile] {
            let n = Double(1 << z)
            func t(_ v: Double) -> Int { Int((v * n).rounded(.down)) }
            let first = Tile(x: t(CardMap.x(at)), y: t(CardMap.y(at)))
            var out: [Tile] = [], rest: [Tile] = []
            for b in t(y - h / 2 * scale)...t(y + h / 2 * scale) { for a in t(x - w / 2 * scale)...t(x + w / 2 * scale) {
                let tile = Tile(x: a, y: b)
                if tile == first { out.append(tile) } else { rest.append(tile) }
            } }
            return out + rest
        }
    }
    /// [ahead]: the route left, from about where you are ([whole]: all of it; empty with none).
    /// [walked]: the walk so far.
    static func view(_ at: Coordinate, _ ahead: [Coordinate], _ whole: [Coordinate], _ walked: [Coordinate], _ step: Int, _ w: Double, _ h: Double) -> View {
        let metre = 1 / (AROUND * cos(at.latitude * .pi / 180)), x = self.x(at), y = self.y(at)
        if step >= SPAN.count {
            // All of the route and where you are; with no route, the walk so far.
            var west = x, east = x, north = y, south = y
            for p in whole.isEmpty ? walked : whole {
                let a = self.x(p), b = self.y(p)
                west = min(west, a); east = max(east, a); north = min(north, b); south = max(south, b)
            }
            let scale = max((east - west) / (w * 0.86), (south - north) / (h * 0.82), SPAN[0] * metre / h)
            if scale <= FARTHEST * metre / h { return View(x: (west + east) / 2, y: (north + south) / 2, scale: scale, w: w, h: h) }
            return View(x: x, y: y, scale: FARTHEST * metre / h, w: w, h: h)
        }
        let scale = SPAN[step] * metre / h
        // Leaning towards the route ahead, a third of the map's height on.
        var left = SPAN[step] * 0.4, tx = x, ty = y, last = at
        for p in ahead {
            let d = FieldGeo.meters(last, p)
            tx = self.x(p); ty = self.y(p)
            if d >= left { let k = left / d; tx = self.x(last) + (self.x(p) - self.x(last)) * k; ty = self.y(last) + (self.y(p) - self.y(last)) * k; break }
            left -= d; last = p
        }
        let dx = min(max((tx - x) / scale * 0.6, -w * LEAN), w * LEAN), dy = min(max((ty - y) / scale * 0.6, -h * LEAN), h * LEAN)
        return View(x: x + dx * scale, y: y + dy * scale, scale: scale, w: w, h: h)
    }
    /// The zoom button goes in the map's bottom right corner, not its left: less of the route
    /// ahead (or you) is under it there.
    static func buttonRight(_ view: View, _ at: Coordinate, _ ahead: [Coordinate]) -> Bool {
        var left = 0.0, right = 0.0
        func add(_ x: Double, _ y: Double, _ weight: Double) {
            if y < view.h - BUTTON_H || y > view.h { return }
            if x >= 0 && x <= BUTTON_W { left += weight }
            if x >= view.w - BUTTON_W && x <= view.w { right += weight }
        }
        for (a, b) in zip(ahead, ahead.dropFirst()) {
            let ax = view.px(a), ay = view.py(a), bx = view.px(b), by = view.py(b)
            if max(ay, by) < view.h - BUTTON_H || min(ay, by) > view.h || max(ax, bx) < 0 || min(ax, bx) > view.w { continue }
            let length = hypot(bx - ax, by - ay), n = min(max(Int((length / 4).rounded(.up)), 1), 500)
            for k in 0..<n { let t = (Double(k) + 0.5) / Double(n); add(ax + (bx - ax) * t, ay + (by - ay) * t, length / Double(n)) }
        }
        // You count for more than any line.
        add(view.px(at), view.py(at), 1e6)
        return left > right
    }
    private static let BUTTON_W = 92.0, BUTTON_H = 48.0
    /// The same for as long as the picture need not be drawn again: a few points' walk.
    static func signature(_ at: Coordinate, _ guide: RouteGuide?, _ step: Int, _ view: View) -> String {
        func cell(_ v: Double) -> Int { Int((v / (view.scale * MOVE)).rounded()) }
        return "\(step)|\(guide?.id ?? "")|\(guide?.line.count ?? 0)|\(guide?.back ?? false)|\(cell(x(at)))|\(cell(y(at)))|\(Int(view.w))x\(Int(view.h))"
    }
}
