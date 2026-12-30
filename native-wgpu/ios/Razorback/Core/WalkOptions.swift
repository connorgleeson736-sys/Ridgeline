import Foundation

/// Where a DOC walk can start and end, followed over the map's own tracks (LINZ,
/// whatever each piece is called): each leg's ends found by name, the leg the
/// shortest way between them over the map's tracks, kept only within [MATCH] of
/// DOC's own distance for it. (WalkOptions.kt)
enum WalkOptions {
    typealias Named = (String, [Coordinate])
    /// The map around a walk: tracks (name, line), aerial lifts and named peaks; [box]: the
    /// area read; [ways]: roads a walker may use; [water]: rivers and streams.
    final class Area {
        let tracks: [Named], lifts: [[Coordinate]], peaks: [(String, Coordinate)], box: [Double]?, roads: [Named], ways: [Named], water: [[Coordinate]]
        init(_ tracks: [Named], lifts: [[Coordinate]] = [], peaks: [(String, Coordinate)] = [], box: [Double]? = nil, roads: [Named] = [], ways: [Named] = [], water: [[Coordinate]] = []) {
            self.tracks = tracks; self.lifts = lifts; self.peaks = peaks; self.box = box; self.roads = roads; self.ways = ways; self.water = water
        }
        /// Within [m] metres of the edge of the area read (where the map's tracks are cut off).
        func atEdge(_ c: Coordinate, _ m: Double) -> Bool {
            guard let b = box else { return false }
            let dy = m / 111_320.0, dx = dy / max(0.2, cos(c.latitude.radians))
            return c.longitude < b[0] + dx || c.longitude > b[2] - dx || c.latitude < b[1] + dy || c.latitude > b[3] - dy
        }
    }
    /// One way to walk it: from start [start] to end [end] (indexes into the choice's
    /// names) along [line], DOC's [leg] when DOC describes it, the map's named tracks it
    /// follows; [time]: DOC's time; [stops]: places named on it and where they are.
    final class Option {
        let start: Int, end: Int, line: [Coordinate], leg: DocPages.Leg?, pieces: [Named], time: String, stops: [(String, Double)]
        init(_ start: Int, _ end: Int, _ line: [Coordinate], _ leg: DocPages.Leg?, _ pieces: [Named], _ time: String = "", _ stops: [(String, Double)] = []) {
            self.start = start; self.end = end; self.line = line; self.leg = leg; self.pieces = pieces; self.time = time; self.stops = stops
        }
    }
    final class Choice {
        let starts: [String], ends: [String], options: [Option]
        init(_ starts: [String], _ ends: [String], _ options: [Option]) { self.starts = starts; self.ends = ends; self.options = options }
        func option(_ s: Int, _ e: Int) -> Option? { options.first { $0.start == s && $0.end == e } }
    }
    /// The lists [read] adds to (WalkOptions.read's MutableLists; nil: not collected).
    final class Lists {
        var tracks: [Named] = [], lifts: [[Coordinate]] = [], peaks: [(String, Coordinate)] = []
        var roads: [Named]?, ways: [Named]?, water: [[Coordinate]]?
        init(roads: Bool = false, ways: Bool = false, water: Bool = false) { self.roads = roads ? [] : nil; self.ways = ways ? [] : nil; self.water = water ? [] : nil }
    }
    /// Adds one zoom-14 map tile's tracks (clipped to it), aerial lifts and named peaks to the lists.
    static func read(_ id: TileId, _ features: [VectorTile.Feature], _ into: Lists) {
        func c(_ p: VectorTile.Point) -> Coordinate { Coordinate((p.x * 360 - 180).coerceIn(-180, 180), CameraMath.latitude(p.y)) }
        let box = id.bounds
        for f in features {
            let kind = f.properties["kind"] as? String
            if into.ways != nil, f.layer == "streets", let k = kind, WALKABLE_ROADS.contains(k) {
                for path in f.paths { for part in BoundaryIndex.clip(path, box) where part.count >= 2 { into.ways!.append(((f.properties["name"] as? String) ?? "", part.map(c))) } }
            }
            if into.water != nil, f.layer == "water_lines" || f.layer == "water_polygons", kind == "river" {
                for path in f.paths { for part in BoundaryIndex.clip(path, box) where part.count >= 2 { into.water!.append(part.map(c)) } }
            }
        }
        for f in features {
            let kind = f.properties["kind"] as? String
            if into.roads != nil, f.layer == "streets", kind != "track", let name = f.properties["name"] as? String {
                for path in f.paths { for part in BoundaryIndex.clip(path, box) where part.count >= 2 { into.roads!.append((name, part.map(c))) } }
            } else if f.layer == "streets" && kind == "track" {
                for path in f.paths { for part in BoundaryIndex.clip(path, box) where part.count >= 2 { into.tracks.append(((f.properties["name"] as? String) ?? "", part.map(c))) } }
            } else if f.layer == "aerialways" {
                for path in f.paths where path.count >= 2 { into.lifts.append(path.map(c)) }
            } else if f.layer == "place_labels" && f.properties["natural"] as? String == "peak" {
                let n = (f.properties["name"] as? String) ?? (f.properties["label"] as? String)
                if let n = n, !n.isBlank, let p = f.paths.first?.first { into.peaks.append((n, c(p))) }
            }
        }
    }
    /// Map layers [read] uses.
    static let LAYERS: Set<String> = ["streets", "aerialways", "place_labels"]
    /// Map layers for a route along tracks and roads, with its fords.
    static let FOLLOW_LAYERS: Set<String> = ["streets", "water_lines", "water_polygons"]
    /// Roads a walker may follow.
    static let WALKABLE_ROADS: Set<String> = ["primary", "secondary"]
    static let MATCH = 0.25
    static let SNAP_METERS = 2.0
    static let JOIN_METERS = 15.0
    static let CROSSING_METERS = 400.0
    static let JOIN_FAR_METERS = 80.0
    static let BRIDGE_METERS = 200.0
    static let NEAR_METERS = 400.0
    static let LINE_END_METERS = 150.0
    static let INFINITE = Double.greatestFiniteMagnitude

    /// The map's tracks as a graph: points joined along each track; tracks meet where
    /// they share a point or where one ends within [JOIN_METERS] of another. [cost]:
    /// per track, how much each metre counts; [gap]: per track, the longest gap from its
    /// dead ends bridged to another part of the network.
    final class Network {
        typealias Edge = (first: Int, second: Double, third: Int)
        let tracks: [Named]
        private(set) var points: [Coordinate] = []
        private var dead: [Int] = []
        private var pieceEnds: [(Int, Int)] = []
        /// Per point: (neighbour, metres, track index).
        private(set) var edges: [[Edge]] = []
        private let kx: Double, ky = 110_574.0
        private var cells: [Int64: [Int]] = [:]
        private static let CELL = 25.0
        private func cell(_ x: Double, _ y: Double) -> Int64 { (Int64((x / Network.CELL).rounded(.down)) << 32) | (Int64((y / Network.CELL).rounded(.down)) & 0xffffffff) }
        private func x(_ c: Coordinate) -> Double { c.longitude * kx }
        private func y(_ c: Coordinate) -> Double { c.latitude * ky }
        private func node(_ c: Coordinate) -> Int {
            let px = x(c), py = y(c)
            for dx in -1...1 { for dy in -1...1 {
                guard let list = cells[cell(px + Double(dx) * Network.CELL, py + Double(dy) * Network.CELL)] else { continue }
                for i in list where hypot(x(points[i]) - px, y(points[i]) - py) <= WalkOptions.SNAP_METERS { return i }
            } }
            points.append(c); edges.append([]); cells[cell(px, py), default: []].append(points.count - 1)
            return points.count - 1
        }
        private func link(_ a: Int, _ b: Int, _ m: Double, _ track: Int) { if a == b { return }; edges[a].append((b, m, track)); edges[b].append((a, m, track)) }
        init(_ tracks: [Named], cost: (Int) -> Double = { _ in 1.0 }, gap: (Int) -> Double = { _ in WalkOptions.BRIDGE_METERS }) {
            self.tracks = tracks
            let lat0 = tracks.first { !$0.1.isEmpty }?.1.first?.latitude ?? 0.0
            kx = 111_320.0 * cos(lat0.radians)
            var segments: [(Int, Int, Int)] = []
            for (ti, t) in tracks.enumerated() {
                var prev = -1, first = -1
                for c in t.1 {
                    let v = node(c)
                    if first < 0 { first = v }
                    if prev >= 0 && prev != v { link(prev, v, DocTracks.meters(points[prev], c) * cost(ti), ti); segments.append((prev, v, ti)) }
                    prev = v
                }
                if first >= 0 { pieceEnds.append((first, ti)); pieceEnds.append((prev, ti)) }
            }
            // A track ending at another without sharing a point (a T junction): joined to the nearest point of that track's segment.
            var bySeg: [Int64: [Int]] = [:]
            for (si, s) in segments.enumerated() {
                let a = points[s.0], b = points[s.1]
                for cx in Int((min(x(a), x(b)) / Network.CELL).rounded(.down))...Int((max(x(a), x(b)) / Network.CELL).rounded(.down)) {
                    for cy in Int((min(y(a), y(b)) / Network.CELL).rounded(.down))...Int((max(y(a), y(b)) / Network.CELL).rounded(.down)) {
                        bySeg[(Int64(cx) << 32) | (Int64(cy) & 0xffffffff), default: []].append(si)
                    }
                }
            }
            // The tracks' own dead ends, before any joins.
            dead = points.indices.filter { edges[$0].count == 1 }
            for v in dead {
                if edges[v].count != 1 { continue }
                let own = edges[v][0].third, px = x(points[v]), py = y(points[v])
                var close = Set<Int>([v])
                for a in edges[v] { close.insert(a.first); for b in edges[a.first] { close.insert(b.first) } }
                var best = -1, bestD = WalkOptions.JOIN_FAR_METERS, bestT = 0.0
                let reachCells = Int((WalkOptions.JOIN_FAR_METERS / Network.CELL).rounded(.up))
                for dx in -reachCells...reachCells { for dy in -reachCells...reachCells {
                    guard let list = bySeg[cell(px + Double(dx) * Network.CELL, py + Double(dy) * Network.CELL)] else { continue }
                    for si in list {
                        let s = segments[si]
                        if s.2 == own || close.contains(s.0) || close.contains(s.1) { continue }
                        let ax = x(points[s.0]), ay = y(points[s.0]), bx = x(points[s.1]), by = y(points[s.1])
                        let l = (bx - ax) * (bx - ax) + (by - ay) * (by - ay)
                        let t = l == 0.0 ? 0.0 : (((px - ax) * (bx - ax) + (py - ay) * (by - ay)) / l).coerceIn(0.0, 1.0)
                        let d = hypot(ax + (bx - ax) * t - px, ay + (by - ay) * t - py)
                        if d < bestD { bestD = d; best = si; bestT = t }
                    }
                } }
                // A join over [JOIN_METERS] counts three times its length.
                if best >= 0 {
                    let s = segments[best], len = DocTracks.meters(points[s.0], points[s.1]), j = bestD > WalkOptions.JOIN_METERS ? bestD * 3 : bestD
                    edges[v].append((s.0, j + len * bestT, s.2)); edges[s.0].append((v, j + len * bestT, s.2))
                    edges[v].append((s.1, j + len * (1 - bestT), s.2)); edges[s.1].append((v, j + len * (1 - bestT), s.2))
                }
            }
            // Separate parts of the network are joined across the shortest gaps from their dead ends, nearest first.
            var root = Array(0..<points.count)
            func find(_ v: Int) -> Int { var r = v; while root[r] != r { r = root[r] }; var c = v; while root[c] != r { let n = root[c]; root[c] = r; c = n }; return r }
            for v in points.indices { for e in edges[v] { root[find(v)] = find(e.first) } }
            var gaps: [(Int, Int, Double)] = []
            for v in dead {
                let limit = edges[v].map { $0.third >= 0 ? gap($0.third) : WalkOptions.BRIDGE_METERS }.max() ?? WalkOptions.BRIDGE_METERS
                let px = x(points[v]), py = y(points[v]), reach = Int((limit / Network.CELL).rounded(.up))
                var best = -1, bestD = limit
                for dx in -reach...reach { for dy in -reach...reach {
                    guard let list = cells[cell(px + Double(dx) * Network.CELL, py + Double(dy) * Network.CELL)] else { continue }
                    for i in list where find(i) != find(v) { let d = hypot(x(points[i]) - px, y(points[i]) - py); if d < bestD { bestD = d; best = i } }
                } }
                if best >= 0 { gaps.append((v, best, bestD)) }
            }
            for (a, b, d) in gaps.sortedBy({ $0.2 }) where find(a) != find(b) { root[find(a)] = find(b); edges[a].append((b, d, -1)); edges[b].append((a, d, -1)) }
            // A crossing the map lacks: where a fallback line ends within [CROSSING_METERS]
            // of track that is far round by the network, the two are joined at three times the distance.
            for (v, t) in pieceEnds {
                if gap(t) <= WalkOptions.BRIDGE_METERS { continue }
                let near = points.indices.filter { $0 != v && DocTracks.meters(points[$0], points[v]) <= WalkOptions.CROSSING_METERS && !edges[$0].contains { e in e.third == t } }
                if near.isEmpty { continue }
                let (dist, _) = from(v)
                guard let far = near.filter({ dist[$0] > 5 * DocTracks.meters(points[$0], points[v]) + 1000 }).minByOrNull({ DocTracks.meters(points[$0], points[v]) }) else { continue }
                let d = DocTracks.meters(points[far], points[v]) * 3
                edges[v].append((far, d, -1)); edges[far].append((v, d, -1))
            }
        }
        func nearest(_ c: Coordinate, _ within: Double) -> Int? {
            var best = -1, bestD = within
            for i in points.indices { let d = DocTracks.meters(points[i], c); if d < bestD { bestD = d; best = i } }
            return best >= 0 ? best : nil
        }
        /// Points within [within] metres of [line].
        func near(_ line: [Coordinate], _ within: Double) -> Set<Int> {
            var out = Set<Int>()
            let reach = Int((within / Network.CELL).rounded(.up))
            for c in DocTracks.resample(line, max(5.0, within / 2), 100_000) {
                let px = x(c), py = y(c)
                for dx in -reach...reach { for dy in -reach...reach {
                    guard let list = cells[cell(px + Double(dx) * Network.CELL, py + Double(dy) * Network.CELL)] else { continue }
                    for i in list where hypot(x(points[i]) - px, y(points[i]) - py) <= within { out.insert(i) }
                } }
            }
            return out
        }
        /// Metres and previous points from [source] (Dijkstra). [avoid]: points not to pass
        /// through; [walked]: steps already taken, costing [again] times as much; [prefer]:
        /// tracks counted at [preferred] of their length.
        func from(_ source: Int, _ avoid: Set<Int> = [], _ walked: Set<Int64> = [], _ again: Double = 1.0, _ prefer: Set<Int> = [], _ preferred: Double = 0.6) -> ([Double], [Int]) {
            var dist = [Double](repeating: WalkOptions.INFINITE, count: points.count), prev = [Int](repeating: -1, count: points.count)
            dist[source] = 0
            var queue = distanceQueue(); queue.add((0.0, source))
            while let (d, u) = queue.poll() {
                if d > dist[u] { continue }
                for (v, w1, t) in edges[u] {
                    if avoid.contains(v) { continue }
                    let w0 = prefer.contains(t) ? w1 * preferred : w1
                    let w = !walked.isEmpty && walked.contains(step(u, v)) ? w0 * again : w0
                    if d + w < dist[v] { dist[v] = d + w; prev[v] = u; queue.add((dist[v], v)) }
                }
            }
            return (dist, prev)
        }
        /// Plain distances from several points at once (Dijkstra).
        func fromAll(_ sources: [Int]) -> ([Double], [Int]) {
            var dist = [Double](repeating: WalkOptions.INFINITE, count: points.count), prev = [Int](repeating: -1, count: points.count)
            var queue = distanceQueue()
            for s in sources { dist[s] = 0; queue.add((0.0, s)) }
            while let (d, u) = queue.poll() {
                if d > dist[u] { continue }
                for (v, w, _) in edges[u] where d + w < dist[v] { dist[v] = d + w; prev[v] = u; queue.add((dist[v], v)) }
            }
            return (dist, prev)
        }
        /// A ford the map has no track over: (from, to, cost) or nil.
        func crossing(_ reached: [Double], _ toTarget: [Double], _ maxMeters: Double, _ factor: Double) -> (Int, Int, Double)? {
            let size = maxMeters
            var grid: [Int64: [Int]] = [:]
            func key(_ c: Coordinate) -> Int64 { (Int64((x(c) / size).rounded(.down)) << 32) | (Int64((y(c) / size).rounded(.down)) & 0xffffffff) }
            for v in points.indices where toTarget[v] < WalkOptions.INFINITE { grid[key(points[v]), default: []].append(v) }
            var best: (Int, Int, Double)?
            for u in points.indices where reached[u] != WalkOptions.INFINITE {
                let cx = Int64((x(points[u]) / size).rounded(.down)), cy = Int64((y(points[u]) / size).rounded(.down))
                for dx in Int64(-1)...1 { for dy in Int64(-1)...1 {
                    guard let list = grid[((cx + dx) << 32) | ((cy + dy) & 0xffffffff)] else { continue }
                    for v in list {
                        let d = hypot(x(points[u]) - x(points[v]), y(points[u]) - y(points[v]))
                        if d > maxMeters { continue }
                        let c = reached[u] + factor * d + toTarget[v]
                        if best == nil || c < best!.2 { best = (u, v, c) }
                    }
                } }
            }
            return best
        }
        func step(_ a: Int, _ b: Int) -> Int64 { (Int64(min(a, b)) << 32) | Int64(max(a, b)) }
        func path(_ prev: [Int], _ to: Int) -> [Int] { var out: [Int] = [], v = to; while v >= 0 { out.append(v); v = prev[v] }; return out.reversed() }
        /// The named tracks a path of points follows.
        func trackNames(_ path: [Int]) -> [Named] {
            var used: [Int] = [], seen = Set<Int>()
            if path.count >= 2 {
                for i in 1..<path.count {
                    if let e = edges[path[i - 1]].first(where: { $0.first == path[i] && $0.third >= 0 }), seen.insert(e.third).inserted { used.append(e.third) }
                }
            }
            return used.map { tracks[$0] }
        }
    }

    private static let LIFT = JRegex("\\b(gondola|chairlift|chair lift|cable car|cableway|skyline)\\b", ignoreCase: true)
    private static let BASE = JRegex("\\b(base|bottom|lower|terminal)\\b", ignoreCase: true)
    private static let SUMMIT = JRegex("\\b(summit|top|trig|trig station)\\b", ignoreCase: true)
    private static let RETURN = JRegex("\\breturn\\b", ignoreCase: true)
    private static let ONE_WAY = JRegex("\\b(one way|loop)\\b", ignoreCase: true)
    private static let spaces = JRegex("\\s+")
    /// DOC's distance for a leg one way, in metres.
    static func oneWay(_ leg: DocPages.Leg) -> Double? {
        guard let km = leg.km else { return nil }
        let text = leg.time + " " + leg.title
        return km * 1000 / (RETURN.containsMatchIn(text) && !ONE_WAY.containsMatchIn(text) ? 2 : 1)
    }
    private static func distanceTo(_ line: [[Coordinate]], _ p: Coordinate) -> Double { line.map { DocTracks.distanceTo($0, p) }.min() ?? INFINITE }
    private static func ordered(_ xs: [Int]) -> [Int] { var seen = Set<Int>(); return xs.filter { seen.insert($0).inserted } }

    /// Where the leg end [name] may be on [net], each way of reading it.
    private static func places(_ name: String, _ toward: Coordinate?, _ doc: [[Coordinate]], _ centre: Coordinate, _ net: Network, _ area: Area, _ locate: (String, Coordinate) -> Coordinate?) -> [Int] {
        let clean = WalkRoutes.plain(name)
        if clean.isBlank { return [] }
        var out: [Int] = []
        func on(_ c: Coordinate?) { if let c = c, let n = net.nearest(c, NEAR_METERS), !out.contains(n) { out.append(n) } }
        if LIFT.containsMatchIn(clean) && !area.lifts.isEmpty && !doc.isEmpty {
            let ends = area.lifts.flatMap { [$0.first!, $0.last!] }.filter { DocTracks.meters($0, centre) < 15_000 }
            on(BASE.containsMatchIn(clean) ? ends.maxByOrNull { distanceTo(doc, $0) } : ends.minByOrNull { distanceTo(doc, $0) })
        }
        let bare = spaces.replace(SUMMIT.replace(clean, ""), " ").ktrim
        var names: [String] = []
        for n in [clean, bare] where !n.isBlank && !names.contains(n) { names.append(n) }
        for n in names { on(area.peaks.filter { PlaceSearch.normalize($0.0) == PlaceSearch.normalize(n) }.minByOrNull { DocTracks.meters($0.1, centre) }?.1) }
        let named = area.tracks.filter { !$0.0.isBlank && DocWalks.sameName($0.0, clean) }
        if !named.isEmpty { let ref = toward ?? centre; on(named.flatMap { [$0.1.first!, $0.1.last!] }.maxByOrNull { DocTracks.meters($0, ref) }) }
        for n in names { on(locate(n, centre)) }
        return out
    }
    /// A place a leg goes through ("via Cone Ridge"; "via the Maketawa Track": its middle).
    private static func through(_ name: String, _ doc: [[Coordinate]], _ centre: Coordinate, _ net: Network, _ area: Area, _ locate: (String, Coordinate) -> Coordinate?) -> Int? {
        let clean = WalkRoutes.plain(name)
        if clean.isBlank { return nil }
        if let t = area.tracks.filter({ !$0.0.isBlank && DocWalks.sameName($0.0, clean) }).maxByOrNull({ DocTracks.length($0.1) }) {
            return net.nearest(DocTracks.pointAt(t.1, DocTracks.length(t.1) / 2), 30.0)
        }
        return locate(clean, centre).flatMap { net.nearest($0, NEAR_METERS) }
    }

    /// Why legs were not used in the last [choose] (surveys).
    private(set) static var notes = ""
    private static func note(_ s: String) { notes += s + "\n" }
    static let CLOSED_METERS = 200.0
    /// [line] turned to go clockwise ([clockwise] true) or anticlockwise; unchanged when nil.
    static func turn(_ line: [Coordinate], _ clockwise: Bool?) -> [Coordinate] {
        guard let cw = clockwise, line.count >= 3 else { return line }
        let k = cos(line[0].latitude.radians)
        var a = 0.0
        for i in line.indices { let p = line[i], q = line[(i + 1) % line.count]; a += p.longitude * k * q.latitude - q.longitude * k * p.latitude }
        // Positive area: anticlockwise (east to the right, north up).
        return (a < 0) == cw ? line : line.reversed()
    }
    /// A loop walk whose [line] does not come back to its start: closed over the map's
    /// tracks by the shortest way back that does not retrace it, when the whole is within
    /// [MATCH] of [target]. Nil when it cannot be closed so.
    static func closeLoop(_ line: [Coordinate], _ area: Area, _ target: Double, _ clockwise: Bool?) -> [Coordinate]? {
        if line.count < 2 || target <= 0 || area.tracks.isEmpty { return nil }
        let have = DocTracks.length(line)
        if DocTracks.meters(line.first!, line.last!) <= CLOSED_METERS { return nil }
        let net = Network(area.tracks)
        guard let a = net.nearest(line.first!, 30.0), let b = net.nearest(line.last!, 30.0) else { return nil }
        let avoid = Set(net.near(line, 12.0).filter { DocTracks.meters(net.points[$0], line.first!) > 60 && DocTracks.meters(net.points[$0], line.last!) > 60 })
        let (dist, prev) = net.from(b, avoid)
        if dist[a] == INFINITE { return nil }
        let back = net.path(prev, a).map { net.points[$0] }
        let total = have + DocTracks.length(back)
        if abs(total - target) > MATCH * target { note("loop \(jroundInt(total)) m"); return nil }
        var loop = line + back.dropFirst()
        func road(_ c: Coordinate) -> Double { area.roads.map { DocTracks.distanceTo($0.1, c) }.min() ?? INFINITE }
        if road(line.last!) < road(line.first!) { loop = back + line.dropFirst() }
        return turn(loop, clockwise)
    }
    /// [line] (stopping short of DOC's stated length [target]) continued at one or both
    /// ends over the map's tracks to their natural ends; nil unless within [MATCH] of [target].
    static func extend(_ line: [Coordinate], _ area: Area, _ target: Double) -> [Coordinate]? {
        let have = DocTracks.length(line)
        if line.count < 2 || target <= 0 || have >= target || abs(have - target) <= MATCH * target || area.tracks.isEmpty { return nil }
        let net = Network(area.tracks), on = net.near(line, 12.0)
        func run(_ forward: Bool) -> [Coordinate] {
            let l = forward ? line : line.reversed(), end = l.last!
            guard var v = net.nearest(end, 30.0) else { return [] }
            var seen: Set<Int> = [v], out: [Coordinate] = [], walked = 0.0
            while walked < target {
                let first = out.isEmpty
                let next = ordered(net.edges[v].filter { $0.third >= 0 && !seen.contains($0.first) }.map { $0.first })
                    .filter { u in !(first && on.contains(u) && DocTracks.along(l, net.points[u]) < have - 5) }
                if next.count != 1 { break }
                let u = next[0]
                if on.contains(u) && DocTracks.meters(net.points[u], end) > 60 { break }
                walked += DocTracks.meters(net.points[v], net.points[u]); v = u; seen.insert(u); out.append(net.points[u])
            }
            return !out.isEmpty && area.atEdge(out.last!, 100.0) ? [] : out
        }
        let after = run(true), before = Array(run(false).reversed())
        let candidates = [before + line + after, line + after, before + line].filter { $0.count > line.count }
        guard let best = candidates.minByOrNull({ abs(DocTracks.length($0) - target) }), abs(DocTracks.length(best) - target) <= MATCH * target else { return nil }
        return best
    }
    private static let VIA = JRegex("\\bvia\\s+(?:the\\s+)?([^,(]+)", ignoreCase: true)
    static let ON_LINE = 0.5
    static let COVERED = 0.7
    /// Share of [line] within 60 m of DOC's line [doc].
    static func onLine(_ line: [Coordinate], _ doc: [[Coordinate]]) -> Double {
        let pts = DocTracks.resample(line, 20.0, 3000)
        if pts.isEmpty || doc.isEmpty { return 0.0 }
        return Double(pts.filter { distanceTo(doc, $0) < 60 }.count) / Double(pts.count)
    }
    /// Share of DOC's line [doc] within 60 m of [line].
    static func covered(_ doc: [[Coordinate]], _ line: [Coordinate]) -> Double {
        let pts = doc.flatMap { DocTracks.resample($0, 20.0, 3000) }
        if pts.isEmpty { return 0.0 }
        return Double(pts.filter { DocTracks.distanceTo(line, $0) < 60 }.count) / Double(pts.count)
    }
    /// No leg starts where another ends: DOC's legs are ways to walk it, not one route.
    static func alternatives(_ legs: [DocPages.Leg]) -> Bool {
        !legs.isEmpty && !legs.indices.contains { i in legs.indices.contains { j in j != i && WalkRoutes.same(legs[j].from, legs[i].to) } }
    }
    private static func centreOf(_ all: [Coordinate]) -> Coordinate { Coordinate(all.sumOf { $0.longitude } / Double(all.count), all.sumOf { $0.latitude } / Double(all.count)) }
    /// The ways to walk a DOC walk from [legs] that are alternatives, over the map's tracks in [area].
    static func choose(_ legs: [DocPages.Leg], _ doc: [[Coordinate]], _ area: Area, _ locate: (String, Coordinate) -> Coordinate?) -> Choice? {
        notes = ""
        if legs.isEmpty || area.tracks.isEmpty { return nil }
        if !alternatives(legs) { return nil }
        let net = Network(area.tracks)
        if net.points.count < 2 { return nil }
        let flat = doc.flatMap { $0 }
        let centre = centreOf(flat.isEmpty ? area.tracks.flatMap { $0.1 } : flat)
        let lineEnds = ordered(doc.filter { $0.count >= 2 }.flatMap { [$0.first!, $0.last!] }.compactMap { net.nearest($0, LINE_END_METERS) })
        final class Found { let from: Int, to: Int, path: [Int], meters: Double, leg: DocPages.Leg; init(_ f: Int, _ t: Int, _ p: [Int], _ m: Double, _ l: DocPages.Leg) { from = f; to = t; path = p; meters = m; leg = l } }
        var found: [Found] = []
        for leg in legs {
            guard let km = oneWay(leg) else { note("\(leg.title): no distance"); continue }
            let via = VIA.find(leg.title)?[1].flatMap { through($0, doc, centre, net, area, locate) }
            if leg.stops.count > 2 && RETURN.containsMatchIn(leg.time + " " + leg.title) { note("\(leg.title): a circuit"); continue }
            let named = places(leg.from, nil, doc, centre, net, area, locate)
            if named.isEmpty && places(leg.to, nil, doc, centre, net, area, locate).isEmpty { note("\(leg.title): ends not found"); continue }
            let froms = named.isEmpty ? lineEnds : named
            var best: Found?, why = "ends not found"
            for a in froms {
                let namedTos = places(leg.to, net.points[a], doc, centre, net, area, locate)
                let tos = namedTos.isEmpty ? (named.isEmpty ? [] : lineEnds) : namedTos
                let tolerance = !named.isEmpty && !namedTos.isEmpty ? WalkDirections.LOOSE : MATCH
                let (d1, p1) = net.from(a)
                let (d2, p2) = via.map { net.from($0) } ?? (d1, p1)
                for b in tos where b != a {
                    let path: [Int]?
                    if let v = via, v != a, v != b { path = d1[v] == INFINITE || d2[b] == INFINITE ? nil : net.path(p1, v) + net.path(p2, b).dropFirst() }
                    else { path = d1[b] == INFINITE ? nil : net.path(p1, b) }
                    guard let p = path else { why = "not joined"; continue }
                    let meters = DocTracks.length(p.map { net.points[$0] })
                    if abs(meters - km) > tolerance * km { why = "\(jroundInt(meters)) m"; continue }
                    let share = onLine(p.map { net.points[$0] }, doc)
                    if share < ON_LINE { why = "\(jroundInt(share * 100))% on DOC's line"; continue }
                    if best == nil || abs(meters - km) < abs(best!.meters - km) { best = Found(a, b, p, meters, leg) }
                }
            }
            guard let b = best else { note("\(leg.title): \(why)"); continue }
            found.append(b)
        }
        if found.isEmpty { return nil }
        var starts: [(Int, String)] = [], ends: [(Int, String)] = []
        func index(_ list: inout [(Int, String)], _ v: Int, _ name: String) -> Int {
            if let i = list.firstIndex(where: { DocTracks.meters(net.points[$0.0], net.points[v]) < 100 || $0.1.lowercased() == WalkRoutes.plain(name).lowercased() }) { return i }
            list.append((v, WalkRoutes.plain(name))); return list.count - 1
        }
        var options: [Option] = []
        for f in found {
            let s = index(&starts, f.from, f.leg.from), e = index(&ends, f.to, f.leg.to)
            if !options.contains(where: { $0.start == s && $0.end == e }) { options.append(Option(s, e, f.path.map { net.points[$0] }, f.leg, net.trackNames(f.path))) }
        }
        if options.count == 1 && covered(doc, options[0].line) < COVERED { note("one way, covering \(jroundInt(covered(doc, options[0].line) * 100))% of DOC's line"); return nil }
        let longest = found.map { $0.meters }.max()!
        for s in starts.indices { for e in ends.indices {
            if options.contains(where: { $0.start == s && $0.end == e }) { continue }
            let a = starts[s].0, b = ends[e].0
            if a == b { continue }
            let (dist, prev) = net.from(a)
            if dist[b] == INFINITE || dist[b] < 200 || dist[b] > 1.3 * longest { continue }
            let path = net.path(prev, b)
            if onLine(path.map { net.points[$0] }, doc) < ON_LINE { continue }
            options.append(Option(s, e, path.map { net.points[$0] }, nil, net.trackNames(path)))
        } }
        return Choice(starts.map { $0.1 }, ends.map { $0.1 }, options)
    }

    private static let roadWord = JRegex("\\b(road|street|highway|drive|lane|avenue)$")
    private static func roadKey(_ name: String) -> String {
        let k = PlaceSearch.normalize(name).ksplit(" ").map { w -> String in
            switch w { case "rd": return "road"; case "st", "saint": return "street"; case "hwy": return "highway"; default: return w }
        }.joined(separator: " ")
        return roadWord.containsMatchIn(k) ? k : "\u{0}"
    }
    private static let PLACE_TAIL = JRegex("\\s+(?:visitor centre|information centre|i-site|national park|conservation park|car ?parks?|road ?end|picnic area|campground|campsite|shelter|end|road)$", ignoreCase: true)
    private static let HOURS = JRegex("([0-9]+(?:\\.[0-9]+)?)\\s*(?:[-–]|to)?\\s*(?:([0-9]+(?:\\.[0-9]+)?)\\s*)?(?:h|hr|hrs|hour|hours)\\b", ignoreCase: true)
    private static let WALK_WORDS = JRegex("\\b(track|tracks|walk|walks|walking|walkway|route|routes|trail|loop|circuit)\\b", ignoreCase: true)
    /// Each of DOC's [starts] followed over the map's tracks to the far end of DOC's line.
    /// Nil unless two or more starts count.
    static func fromStarts(_ starts: [DocPages.Start], _ walk: String, _ time: String, _ doc: [[Coordinate]], _ area: Area, _ locate: (String, Coordinate) -> Coordinate?) -> Choice? {
        if starts.count < 2 || doc.isEmpty || area.tracks.isEmpty { return nil }
        notes = ""
        let net = Network(area.tracks)
        if net.points.count < 2 { return nil }
        let centre = centreOf(doc.flatMap { $0 })
        let lineEnds = ordered(doc.filter { $0.count >= 2 }.flatMap { [$0.first!, $0.last!] }.compactMap { net.nearest($0, LINE_END_METERS) })
        if lineEnds.isEmpty { return nil }
        let h = HOURS.find(time)
        let back = RETURN.containsMatchIn(time) && !ONE_WAY.containsMatchIn(time) ? 2.0 : 1.0
        let low = h?[1].flatMap { Double($0) }.map { $0 / back }
        let high = (h?[2].flatMap { Double($0) } ?? h?[1].flatMap { Double($0) }).map { $0 / back }
        var names: [String] = [], options: [Option] = []
        for st in starts {
            var variants: [String] = [st.place.ktrim]
            while true { let v = variants.last!, n = PLACE_TAIL.replace(v, "").ktrim; if n != v && !n.isBlank { variants.append(n) } else { break } }
            var point: Coordinate? = nil
            for v in variants { if let c = locate(v, centre) ?? area.peaks.first(where: { PlaceSearch.normalize($0.0) == PlaceSearch.normalize(v) })?.1 { point = c; break } }
            let on: Set<Int> = st.track.map { t in Set(area.tracks.enumerated().filter { !$0.element.0.isBlank && DocWalks.sameName($0.element.0, t) }.map { $0.offset }) } ?? []
            // A road ("Glen Lyon Road"): where the walk's tracks meet it, nearest DOC's line.
            var road: Int? = nil
            if point == nil {
                var roadsNamed: [Named]? = nil
                for v in variants { let k = roadKey(v); let r = area.roads.filter { roadKey($0.0) == k }; if !r.isEmpty { roadsNamed = r; break } }
                if let rs = roadsNamed {
                    road = net.points.indices.filter { i in rs.contains { DocTracks.distanceTo($0.1, net.points[i]) < 40 } }.minByOrNull { distanceTo(doc, net.points[$0]) }
                    if let r = road, distanceTo(doc, net.points[r]) >= 2000 { road = nil }
                }
            }
            let a: Int?
            if let p = point {
                if !on.isEmpty {
                    let c = net.points.indices.filter { v in net.edges[v].contains { on.contains($0.third) } }.minByOrNull { DocTracks.meters(net.points[$0], p) }
                    a = c.flatMap { DocTracks.meters(net.points[$0], p) <= 1000 ? $0 : nil }
                } else {
                    var found = lineEnds.minByOrNull { DocTracks.meters(net.points[$0], p) }.flatMap { DocTracks.meters(net.points[$0], p) <= NEAR_METERS ? $0 : nil }
                    if found == nil { found = net.nearest(p, NEAR_METERS) }
                    if found == nil {
                        // A town ("the Woodville end"): the end of DOC's line nearest it, when clearly nearest.
                        let e = lineEnds.sortedBy { DocTracks.meters(net.points[$0], p) }
                        if let f = e.first, DocTracks.meters(net.points[f], p) < 10_000, e.count < 2 || DocTracks.meters(net.points[e[1]], p) > DocTracks.meters(net.points[f], p) + 2000 { found = f }
                    }
                    a = found
                }
            } else {
                var byName: Int? = nil
                if road == nil { for v in variants { if let f = places(v, nil, doc, centre, net, area, locate).first { byName = f; break } } }
                a = road ?? byName
            }
            guard let start = a else { note("\(st.place): not found"); continue }
            if distanceTo(doc, net.points[start]) > 5000 { note("\(st.place): far from DOC's line"); continue }
            let (dist, prev) = net.from(start)
            guard let b = lineEnds.filter({ $0 != start && dist[$0] < INFINITE }).maxByOrNull({ dist[$0] }) else { note("\(st.place): not joined"); continue }
            let line = net.path(prev, b).map { net.points[$0] }, m = DocTracks.length(line)
            if covered(doc, line) < COVERED { note("\(st.place): covers \(jroundInt(covered(doc, line) * 100))% of DOC's line"); continue }
            if let lo = low, let hi = high, m < lo * 750 || m > hi * 6000 { note("\(st.place): \(jroundInt(m)) m in \(time)"); continue }
            if options.contains(where: { DocTracks.meters($0.line.first!, line.first!) < 100 }) { continue }
            names.append(WalkRoutes.plain(st.place)); options.append(Option(names.count - 1, 0, line, nil, net.trackNames(net.path(prev, b))))
        }
        if options.count < 2 { return nil }
        let end = spaces.replace(WALK_WORDS.replace(walk, ""), " ").ktrim
        let far = options[0].line.last!
        let named = !end.isEmpty && ((locate(end, far).map { DocTracks.meters($0, far) < 1000 } ?? false) || area.peaks.contains { PlaceSearch.normalize($0.0) == PlaceSearch.normalize(end) && DocTracks.meters($0.1, far) < 1000 })
        return Choice(names, [named ? end : ""], options)
    }
}
