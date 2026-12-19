import Foundation

/// A drawn route's "from here to there" along the map's tracks and walkable roads:
/// a tap close to one is reached from the route's last point by the shortest way,
/// ending on it, fording a river or stream where that is within reason. (TrackFollow.kt)
enum TrackFollow {
    static let START_REACH_METERS = 200.0
    static let SPLIT_METERS = 20.0
    static let TOLERANCE_METERS = 2.0
    static let ROAD_COST = 1.25
    static let FORD_MAX_METERS = 120.0
    static let FORD_FACTOR = 3.0
    static let FORD_EXTRA_METERS = 150.0
    static let SPLIT_NEAR_METERS = 600.0
    typealias Named = WalkOptions.Named

    /// From [from] along [tracks] and walkable [roads] to the point on a track or road
    /// nearest [to] (see TrackFollow.kt); nil when not reachable within the limits.
    static func route(_ from: Coordinate, _ to: Coordinate, _ tracks: [Named], _ reach: Double, roads: [Named] = [], water: [[Coordinate]] = []) -> [Coordinate]? {
        let near = { (c: Coordinate) -> Bool in DocTracks.meters(c, from) <= SPLIT_NEAR_METERS || DocTracks.meters(c, to) <= SPLIT_NEAR_METERS }
        let graph = Graph(tracks, roads, water, near)
        return graph.net.points.isEmpty ? nil : route(from, to, graph, reach)
    }
    /// The tracks and walkable roads of an area as one network, built once.
    final class Graph {
        let net: WalkOptions.Network
        let water: [[Coordinate]]
        init(_ tracks: [Named], _ roads: [Named] = [], _ water: [[Coordinate]] = [], _ near: (Coordinate) -> Bool = { _ in true }) {
            self.water = water
            var lines: [Named] = [], road: [Bool] = []
            for t in tracks where t.1.count >= 2 { lines.append((t.0, TrackFollow.split(t.1, near))); road.append(false) }
            for t in roads where t.1.count >= 2 { lines.append((t.0, TrackFollow.split(t.1, near))); road.append(true) }
            let isRoad = road
            net = WalkOptions.Network(lines, cost: { isRoad[$0] ? TrackFollow.ROAD_COST : 1.0 })
        }
        /// The point on a track or road nearest [p], if within [reach] metres.
        func snap(_ p: Coordinate, _ reach: Double) -> Coordinate? {
            guard let v = net.nearest(p, reach + TrackFollow.SPLIT_METERS) else { return nil }
            let q = TrackFollow.onTrack(net, v, p).0
            return DocTracks.meters(q, p) <= reach ? q : nil
        }
    }
    /// A dragged point and the route beside it.
    final class Dragged {
        let point: Coordinate, before: [Coordinate], after: [Coordinate]
        init(_ point: Coordinate, _ before: [Coordinate], _ after: [Coordinate]) { self.point = point; self.before = before; self.after = after }
    }
    /// Dragging a point between [prev] and [next] (nil at the route's ends) to [p].
    static func drag(_ graph: Graph, _ prev: Coordinate?, _ p: Coordinate, _ next: Coordinate?, _ reach: Double) -> Dragged {
        guard let on = graph.snap(p, reach) else { return Dragged(p, [p], []) }
        var before = [on]
        if let pr = prev, let r = route(pr, on, graph, reach) { let d = Array(r.dropFirst()); if !d.isEmpty { before = d } }
        let point = before.last!
        var after: [Coordinate] = []
        if let n = next, let r = route(n, point, graph, reach) { let l = Array(r.reversed()); if l.count >= 2 { after = Array(l[1..<(l.count - 1)]) } }
        return Dragged(point, before, after)
    }
    /// As [route] over a [graph] already built.
    static func route(_ from: Coordinate, _ to: Coordinate, _ graph: Graph, _ reach: Double) -> [Coordinate]? {
        let net = graph.net, water = graph.water
        if net.points.isEmpty { return nil }
        guard let b = net.nearest(to, reach + SPLIT_METERS) else { return nil }
        let end = onTrack(net, b, to)
        if DocTracks.meters(end.0, to) > reach { return nil }
        guard let a = net.nearest(from, START_REACH_METERS + SPLIT_METERS) else { return nil }
        let start = onTrack(net, a, from)
        if DocTracks.meters(start.0, from) > START_REACH_METERS { return nil }
        let (dist, prev) = net.from(a)
        var nodes: [Int]? = dist[b] < WalkOptions.INFINITE ? net.path(prev, b) : nil
        if !water.isEmpty {
            let (back, prevB) = net.from(b)
            if let (u, v) = ford(net, dist, back, water, nodes != nil ? dist[b] : WalkOptions.INFINITE) { nodes = net.path(prev, u) + net.path(prevB, v).reversed() }
        }
        guard let path = nodes else { return nil }
        var line: [Coordinate] = [from]
        func finish() -> [Coordinate] { simplify(line.enumerated().filter { $0.offset == 0 || DocTracks.meters($0.element, line[$0.offset - 1]) > 0.05 }.map { $0.element }) }
        if path.count == 1 && start.1 >= 0 && start.1 == end.1 { line.append(start.0); line.append(end.0); return finish() }
        if path.count >= 2 && path[1] == start.1 { line.append(start.0) } else { line.append(start.0); line.append(net.points[a]) }
        if path.count > 2 { for i in 1..<(path.count - 1) { line.append(net.points[path[i]]) } }
        if path.count >= 2 { if path[path.count - 2] == end.1 { line.append(end.0) } else { line.append(net.points[b]); line.append(end.0) } }
        else { line.append(end.0) }
        return finish()
    }
    /// The best ford (u, v), or nil.
    private static func ford(_ net: WalkOptions.Network, _ fromA: [Double], _ toB: [Double], _ water: [[Coordinate]], _ limit: Double) -> (Int, Int)? {
        if net.points.isEmpty { return nil }
        let lat0 = net.points[0].latitude, kx = 111_320.0 * cos(lat0.radians), ky = 111_320.0
        func x(_ c: Coordinate) -> Double { c.longitude * kx }
        func y(_ c: Coordinate) -> Double { c.latitude * ky }
        let cell = FORD_MAX_METERS
        func key(_ cx: Int64, _ cy: Int64) -> Int64 { (cx << 32) | (cy & 0xffffffff) }
        func fl(_ v: Double) -> Int64 { Int64(v.rounded(.down)) }
        var ends: [Int64: [Int]] = [:]
        for v in net.points.indices where toB[v] < WalkOptions.INFINITE { ends[key(fl(x(net.points[v]) / cell), fl(y(net.points[v]) / cell)), default: []].append(v) }
        let wcell = 60.0
        var waterCells: [Int64: [[Double]]] = [:]
        for w in water where w.count >= 2 {
            for i in 1..<w.count {
                let ax = x(w[i - 1]), ay = y(w[i - 1]), bx = x(w[i]), by = y(w[i])
                for cx in fl(min(ax, bx) / wcell)...fl(max(ax, bx) / wcell) { for cy in fl(min(ay, by) / wcell)...fl(max(ay, by) / wcell) { waterCells[key(cx, cy), default: []].append([ax, ay, bx, by]) } }
            }
        }
        if waterCells.isEmpty { return nil }
        func crosses(_ px: Double, _ py: Double, _ qx: Double, _ qy: Double) -> Bool {
            for cx in fl(min(px, qx) / wcell)...fl(max(px, qx) / wcell) { for cy in fl(min(py, qy) / wcell)...fl(max(py, qy) / wcell) {
                for s in waterCells[key(cx, cy)] ?? [] where intersects(px, py, qx, qy, s[0], s[1], s[2], s[3]) { return true }
            } }
            return false
        }
        var best = limit, pick: (Int, Int)?
        for u in net.points.indices {
            let du = fromA[u]
            if du == WalkOptions.INFINITE || du + FORD_EXTRA_METERS >= best { continue }
            let ux = x(net.points[u]), uy = y(net.points[u]), cx = fl(ux / cell), cy = fl(uy / cell)
            for dx in Int64(-1)...1 { for dy in Int64(-1)...1 {
                for v in ends[key(cx + dx, cy + dy)] ?? [] {
                    let vx = x(net.points[v]), vy = y(net.points[v]), d = hypot(vx - ux, vy - uy)
                    if d > FORD_MAX_METERS || d < 1 { continue }
                    let c = du + FORD_FACTOR * d + FORD_EXTRA_METERS + toB[v]
                    if c < best && crosses(ux, uy, vx, vy) { best = c; pick = (u, v) }
                }
            } }
        }
        return pick
    }
    /// Whether segments p-q and a-b cross.
    private static func intersects(_ px: Double, _ py: Double, _ qx: Double, _ qy: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Bool {
        func side(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x3: Double, _ y3: Double) -> Double { (x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1) }
        let d1 = side(ax, ay, bx, by, px, py), d2 = side(ax, ay, bx, by, qx, qy), d3 = side(px, py, qx, qy, ax, ay), d4 = side(px, py, qx, qy, bx, by)
        return (d1 > 0) != (d2 > 0) && (d3 > 0) != (d4 > 0)
    }
    /// The point on the track nearest [p] beside node [v], and that piece's other node (-1: the node itself).
    fileprivate static func onTrack(_ net: WalkOptions.Network, _ v: Int, _ p: Coordinate) -> (Coordinate, Int) {
        var best = net.points[v], bestD = DocTracks.meters(best, p), other = -1
        for (n, _, t) in net.edges[v] {
            if t < 0 { continue }
            let a = net.points[v], c = net.points[n]
            if DocTracks.meters(a, c) > SPLIT_METERS * 1.05 { continue }
            let k = cos(p.latitude.radians)
            let ax = (a.longitude - p.longitude) * k, ay = a.latitude - p.latitude, dx = (c.longitude - a.longitude) * k, dy = c.latitude - a.latitude
            let l = dx * dx + dy * dy
            if l == 0.0 { continue }
            let f = (-(ax * dx + ay * dy) / l).coerceIn(0.0, 1.0)
            let q = Coordinate(a.longitude + (c.longitude - a.longitude) * f, a.latitude + (c.latitude - a.latitude) * f)
            let d = DocTracks.meters(q, p)
            if d < bestD - 1e-9 { bestD = d; best = q; other = f > 0.0 ? n : -1 }
        }
        return (best, other)
    }
    /// [line] with points added so no piece is longer than [SPLIT_METERS] (only pieces with an end where [near] holds).
    static func split(_ line: [Coordinate], _ near: (Coordinate) -> Bool = { _ in true }) -> [Coordinate] {
        var out = [line[0]]
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], len = DocTracks.meters(a, b)
            let n = near(a) || near(b) || len > SPLIT_NEAR_METERS ? jint((len / SPLIT_METERS).rounded(.up)).coerceIn(1, 500) : 1
            if n > 1 { for k in 1..<n { let t = Double(k) / Double(n); out.append(Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t)) } }
            out.append(b)
        }
        return out
    }
    /// Douglas–Peucker at [TOLERANCE_METERS]: the ends always kept.
    static func simplify(_ line: [Coordinate]) -> [Coordinate] {
        if line.count <= 2 { return line }
        var keep = [Bool](repeating: false, count: line.count); keep[0] = true; keep[line.count - 1] = true
        var stack = [(0, line.count - 1)]
        while let (a, b) = stack.popLast() {
            var far = -1, farD = TOLERANCE_METERS
            if b > a + 1 { for i in (a + 1)..<b { let d = DocTracks.distanceTo([line[a], line[b]], line[i]); if d > farD { farD = d; far = i } } }
            if far >= 0 { keep[far] = true; stack.append((a, far)); stack.append((far, b)) }
        }
        return line.enumerated().filter { keep[$0.offset] }.map { $0.element }
    }
}
