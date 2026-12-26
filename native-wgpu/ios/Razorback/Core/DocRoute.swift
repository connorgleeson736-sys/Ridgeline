import Foundation

/// A walk's route from DOC's line pieces (as DOC draws it: its own line, not
/// rerouted): the pieces become a network (split where one ends on another, ends
/// that touch merged, separate parts joined across their shortest gaps, a loop's
/// two open ends closed); dead-end branches are side trips; what remains is the
/// loop, or for a walk from one end to another its longest path. (DocRoute.kt)
enum DocRoute {
    static let JOIN_METERS = 60.0
    static let MERGE_METERS = 30.0
    static let GAP_METERS = 3000.0
    static let LOOP_GAP_METERS = 1500.0
    static let LOOP_FACTOR = 5.0
    static let LOOP_SHARE = 0.6
    static let ACCESS_CANDIDATES = 6
    static let TARGET_SHARE = 0.1

    private final class Edge {
        let u: Int, v: Int, points: [Coordinate], length: Double
        init(_ u: Int, _ v: Int, _ points: [Coordinate]) { self.u = u; self.v = v; self.points = points; length = DocTracks.length(points) }
    }
    /// Ordered unique values (Kotlin's toSet() keeps insertion order).
    private static func ordered(_ xs: [Int]) -> [Int] { var seen = Set<Int>(); return xs.filter { seen.insert($0).inserted } }

    /// The walk's route over [pieces] (DOC's line), or empty. [target]: DOC's stated distance in metres.
    static func route(_ pieces: [[Coordinate]], _ target: Double? = nil) -> [Coordinate] {
        let parts = pieces.filter { $0.count >= 2 && DocTracks.length($0) > 0 }
        if parts.isEmpty { return [] }
        if parts.count == 1 { return parts[0] }
        let start = parts[0].first!
        var nodes: [Coordinate] = []
        func node(_ c: Coordinate) -> Int { for i in nodes.indices where DocTracks.meters(nodes[i], c) <= MERGE_METERS { return i }; nodes.append(c); return nodes.count - 1 }
        var edges: [Edge] = []
        func connect(_ a: Int, _ b: Int) { if a != b { edges.append(Edge(a, b, [nodes[a], nodes[b]])) } }
        // Where a piece's end meets another piece part way along: split that piece there.
        var cuts = parts.map { _ in [Double]() }, links: [(Coordinate, Coordinate)] = []
        for (j, q) in parts.enumerated() {
            for e in [q.first!, q.last!] {
                for (i, p) in parts.enumerated() where i != j {
                    let (d, along, at) = nearest(p, e), len = DocTracks.length(p)
                    if d <= JOIN_METERS && along > JOIN_METERS && along < len - JOIN_METERS { cuts[i].append(along); if d > MERGE_METERS { links.append((e, at)) } }
                }
            }
        }
        for (i, p) in parts.enumerated() { for piece in split(p, cuts[i]) { edges.append(Edge(node(piece.first!), node(piece.last!), piece)) } }
        for (e, at) in links { connect(node(e), node(at)) }
        // Separate parts: joined across their shortest gaps; beyond [GAP_METERS], the longest part only.
        while true {
            let comp = components(nodes.count, edges)
            if Set(comp).count <= 1 { break }
            var best: (Int, Int)?, bestD = GAP_METERS
            for a in nodes.indices { for b in (a + 1)..<max(a + 1, nodes.count) where comp[a] != comp[b] { let d = DocTracks.meters(nodes[a], nodes[b]); if d < bestD { bestD = d; best = (a, b) } } }
            guard let pair = best else {
                var sizes: [Int: Double] = [:], order: [Int] = []
                for e in edges { if sizes[comp[e.u]] == nil { order.append(comp[e.u]) }; sizes[comp[e.u], default: 0] += e.length }
                // HashMap order (Java's) for equal sizes.
                let keep = javaHashOrder(order).maxByOrNull { sizes[$0]! }!
                edges = edges.filter { comp[$0.u] == keep }
                break
            }
            connect(pair.0, pair.1)
        }
        // A loop left open (at its car park): its two ends close together, far apart along the line.
        let ends = nodes.indices.filter { degree($0, edges) == 1 }
        var pairs: [(Int, Int, Double)] = []
        for a in ends { for b in ends where b > a { let d = DocTracks.meters(nodes[a], nodes[b]); if d <= LOOP_GAP_METERS { pairs.append((a, b, d)) } } }
        pairs = pairs.sortedBy { $0.2 }
        for (a, b, d) in pairs {
            if degree(a, edges) != 1 || degree(b, edges) != 1 { continue }
            if distances(nodes.count, edges, a)[b] > LOOP_FACTOR * d + 1000 { connect(a, b) }
        }
        // Dead-end branches are side trips: what is left is the loop.
        var core = edges
        while true {
            let dead = core.filter { e in degree(e.u, core) == 1 || degree(e.v, core) == 1 }
            if dead.isEmpty { break }
            core = core.filter { e in !dead.contains { $0 === e } }
        }
        let loop = cycle(core)
        // More than one loop: DOC's pieces end to end as it lists them, from where its line starts.
        if loop == nil && !core.isEmpty { return DocTracks.chain(parts, start, GAP_METERS) }
        let longest = longestPath(nodes, edges, start)
        guard let ring = loop else { return longest }
        let (round, stemmed) = aroundLoop(ring, core, nodes, edges, parts, start)
        if let t = target, t > 0 {
            var tried: [[Coordinate]] = [round]
            if let s = stemmed { tried.append(s) }
            tried.append(longest)
            tried += accessRoutes(ring, core, nodes, edges, parts)
            func error(_ l: [Coordinate]) -> Double { abs(DocTracks.length(l) - t) / t }
            return tried.first { error($0) <= TARGET_SHARE } ?? tried.minByOrNull(error)!
        }
        return DocTracks.length(ring) >= LOOP_SHARE * edges.sumOf { $0.length } ? round : longest
    }
    /// For each dead end off [loop] (at most [ACCESS_CANDIDATES], the furthest first):
    /// in from it to the loop, round, and back out.
    private static func accessRoutes(_ loop: [Coordinate], _ core: [Edge], _ nodes: [Coordinate], _ edges: [Edge], _ parts: [[Coordinate]]) -> [[Coordinate]] {
        let onLoop = ordered(core.flatMap { [$0.u, $0.v] })
        var found: [(Double, [Coordinate])] = []
        for end in nodes.indices where !onLoop.contains(end) && degree(end, edges) == 1 {
            let (dist, via) = search(nodes.count, edges, end)
            guard let join = onLoop.filter({ dist[$0] < Double.greatestFiniteMagnitude }).minByOrNull({ dist[$0] }) else { continue }
            found.append((dist[join], walk(nodes, via, end, join)))
        }
        let sorted = found.enumerated().sorted { x, y in x.element.0 > y.element.0 || (x.element.0 == y.element.0 && x.offset < y.offset) }.map { $0.element }
        return sorted.prefix(ACCESS_CANDIDATES).map { (_, stem) in aroundLoop(loop, core, nodes, edges, parts, stem.first!).1 ?? (stem + loop + stem.reversed()) }
    }
    /// [loop] from where DOC's line starts, the way DOC's line goes round it; and, when
    /// DOC's line starts away from it, in along that track, round, and back out (else nil).
    private static func aroundLoop(_ loop: [Coordinate], _ core: [Edge], _ nodes: [Coordinate], _ edges: [Edge], _ parts: [[Coordinate]], _ start: Coordinate) -> ([Coordinate], [Coordinate]?) {
        let first = nodes.indices.filter { n in edges.contains { $0.u == n || $0.v == n } }.minByOrNull { DocTracks.meters(nodes[$0], start) }!
        let onLoop = ordered(core.flatMap { [$0.u, $0.v] })
        var stem: [Coordinate] = []
        if !onLoop.contains(first) && DocTracks.distanceTo(loop, nodes[first]) > MERGE_METERS {
            let (dist, via) = search(nodes.count, edges, first)
            if let join = onLoop.filter({ dist[$0] < Double.greatestFiniteMagnitude }).minByOrNull({ dist[$0] }) { stem = walk(nodes, via, first, join) }
        }
        func rotate(_ from: Coordinate) -> [Coordinate] {
            let at = loop.indices.minByOrNull { DocTracks.meters(loop[$0], from) }!
            let round = Array(loop[at...]) + Array(loop[1..<(at + 1)])
            guard let p = parts.first(where: { p in DocTracks.distanceTo(round, p[p.count / 2]) < MERGE_METERS }) else { return round }
            let probe = p[p.count / 2]
            return DocTracks.along(round, probe) > DocTracks.length(round) / 2 ? round.reversed() : round
        }
        let round = rotate(start)
        let stemmed: [Coordinate]? = stem.count >= 2 ? { let r = rotate(stem.last!); return stem + r.dropFirst() + stem.reversed().dropFirst() }() : nil
        return (round, stemmed)
    }
    /// Distance from [p] to [line], how far along it, and the point there.
    private static func nearest(_ line: [Coordinate], _ p: Coordinate) -> (Double, Double, Coordinate) {
        var best = Double.greatestFiniteMagnitude, along = 0.0, at = line[0], walked = 0.0
        let k = cos(p.latitude.radians) * 111_320.0, m = 111_320.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], len = DocTracks.meters(a, b)
            let ax = (a.longitude - p.longitude) * k, ay = (a.latitude - p.latitude) * m, dx = (b.longitude - a.longitude) * k, dy = (b.latitude - a.latitude) * m
            let l = dx * dx + dy * dy, t = l == 0.0 ? 0.0 : (-(ax * dx + ay * dy) / l).coerceIn(0.0, 1.0)
            let d = hypot(ax + dx * t, ay + dy * t)
            if d < best { best = d; along = walked + len * t; at = Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t) }
            walked += len
        }
        return (best, along, at)
    }
    /// [line] cut at the distances [cuts] along it.
    private static func split(_ line: [Coordinate], _ cuts: [Double]) -> [[Coordinate]] {
        if cuts.isEmpty { return [line] }
        var out: [[Coordinate]] = [], current = [line[0]], walked = 0.0
        var at: [Double] = []
        for c in cuts.sorted() where at.last != c { at.append(c) }
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], len = DocTracks.meters(a, b)
            while let first = at.first, first <= walked + len {
                at.removeFirst()
                let t = len == 0.0 ? 0.0 : ((first - walked) / len).coerceIn(0.0, 1.0)
                let c = Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t)
                current.append(c)
                if current.count >= 2 { out.append(current) }
                current = [c]
            }
            current.append(b); walked += len
        }
        if current.count >= 2 { out.append(current) }
        return out.filter { DocTracks.length($0) > 0 }
    }
    private static func degree(_ n: Int, _ edges: [Edge]) -> Int { var c = 0; for e in edges { if e.u == n { c += 1 }; if e.v == n { c += 1 } }; return c }
    private static func components(_ n: Int, _ edges: [Edge]) -> [Int] {
        var root = Array(0..<n)
        func find(_ v: Int) -> Int { var r = v; while root[r] != r { r = root[r] }; return r }
        for e in edges { root[find(e.u)] = find(e.v) }
        let used = Set(edges.flatMap { [$0.u, $0.v] })
        return (0..<n).map { used.contains($0) ? find($0) : -1 - $0 }
    }
    /// Metres along [edges] from [from] to every node (Dijkstra), and the edge taken into each.
    private static func search(_ n: Int, _ edges: [Edge], _ from: Int) -> ([Double], [Edge?]) {
        var dist = [Double](repeating: Double.greatestFiniteMagnitude, count: n), via = [Edge?](repeating: nil, count: n)
        dist[from] = 0
        var queue = distanceQueue(); queue.add((0.0, from))
        while let (d, u) = queue.poll() {
            if d > dist[u] { continue }
            for e in edges {
                let v: Int
                if e.u == u { v = e.v } else if e.v == u { v = e.u } else { continue }
                if d + e.length < dist[v] { dist[v] = d + e.length; via[v] = e; queue.add((dist[v], v)) }
            }
        }
        return (dist, via)
    }
    private static func distances(_ n: Int, _ edges: [Edge], _ from: Int) -> [Double] { search(n, edges, from).0 }
    /// A walk from one end to another: its longest path, from the end nearer [start].
    private static func longestPath(_ nodes: [Coordinate], _ edges: [Edge], _ start: Coordinate) -> [Coordinate] {
        let used = ordered(edges.flatMap { [$0.u, $0.v] })
        if used.isEmpty { return [] }
        func far(_ from: Int) -> Int { let d = search(nodes.count, edges, from).0; return used.filter { d[$0] < Double.greatestFiniteMagnitude }.maxByOrNull { d[$0] }! }
        let a = far(used[0]), b = far(a)
        let (from, to) = DocTracks.meters(nodes[a], start) <= DocTracks.meters(nodes[b], start) ? (a, b) : (b, a)
        return walk(nodes, search(nodes.count, edges, from).1, from, to)
    }
    /// The points from [from] to [to] by the edges [via] (from a search from [from]).
    private static func walk(_ nodes: [Coordinate], _ via: [Edge?], _ from: Int, _ to: Int) -> [Coordinate] {
        var steps: [[Coordinate]] = [], v = to
        while v != from {
            guard let e = via[v] else { break }
            let back = e.v == v
            steps.append(back ? e.points : e.points.reversed()); v = back ? e.u : e.v
        }
        var out: [Coordinate] = []
        for s in steps.reversed() { if out.isEmpty { out += s } else { out += s.dropFirst() } }
        return out.isEmpty ? [nodes[from]] : out
    }
    /// The closed line round [core] when it is one simple loop, else nil.
    private static func cycle(_ core: [Edge]) -> [Coordinate]? {
        if core.isEmpty { return nil }
        let nodes = Set(core.flatMap { [$0.u, $0.v] })
        if nodes.contains(where: { degree($0, core) != 2 }) { return nil }
        var left = core
        let first = left.removeFirst()
        var out = first.points, at = first.v
        while !left.isEmpty {
            guard let i = left.firstIndex(where: { $0.u == at || $0.v == at }) else { return nil }
            let e = left.remove(at: i)
            let pts = e.u == at ? e.points : e.points.reversed()
            out += pts.dropFirst(); at = e.u == at ? e.v : e.u
        }
        return at == first.u ? out : nil
    }
}
