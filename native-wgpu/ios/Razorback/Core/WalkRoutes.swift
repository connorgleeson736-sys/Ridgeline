import Foundation

/// A DOC walk as DOC describes it: its legs followed in order over DOC's walk line,
/// in DOC's direction, with each leg's span for its time, distance and text.
/// (WalkRoutes.kt)
enum WalkRoutes {
    final class Section {
        let title: String, time: String, km: Double?, from: Double, to: Double, blocks: [DocPages.Block]
        init(_ title: String, _ time: String, _ km: Double?, _ from: Double, _ to: Double, _ blocks: [DocPages.Block]) {
            self.title = title; self.time = time; self.km = km; self.from = from; self.to = to; self.blocks = blocks
        }
    }
    final class Route {
        let points: [Coordinate], sections: [Section]
        init(_ points: [Coordinate], _ sections: [Section]) { self.points = points; self.sections = sections }
        var meters: Double { DocTracks.length(points) }
    }
    private static let toWord = JRegex("\\s+to\\s+", ignoreCase: true), dash = JRegex("\\s+[-–—]\\s+")
    /// A leg's title as its two ends: "Lewis Pass - Cannibal Gorge Hut - Ada Pass Hut" → "Lewis Pass to Ada Pass Hut".
    static func title(_ heading: String) -> String {
        let stops = (toWord.containsMatchIn(heading) ? toWord.split(heading) : dash.split(heading)).map { $0.ktrim }.filter { !$0.isEmpty }
        return stops.count < 2 ? heading : plain(stops.first!) + " to " + plain(stops.last!)
    }
    private static let via = JRegex("\\s+via\\s+.*$", ignoreCase: true), dashTail = JRegex("\\s+[–—-]\\s+.*$"), brackets = JRegex("\\s*\\(.*?\\)")
    /// "Kerin Forks to Makarora – SH6" ends at "Makarora".
    static func plain(_ name: String) -> String {
        brackets.replace(dashTail.replace(via.replace(name, ""), ""), "").ktrim.trimEnd([",", ";", ":", "."]).ktrim
    }
    /// "Kerin Forks Hut" and "Kerin Forks" are one leg end.
    static func same(_ a: String, _ b: String) -> Bool { key(a) == key(b) }
    private static func key(_ name: String) -> String { DocTracks.hutKey(PlaceSearch.normalize(plain(name))) }
    /// The legs walked, in order (see WalkRoutes.kt).
    static func walked(_ legs: [DocPages.Leg]) -> [DocPages.Leg] {
        if legs.isEmpty { return [] }
        var out = [legs[0]], index = 0
        while out.count <= legs.count {
            let end = out.last!.to
            let next = legs.enumerated().filter { $0.offset > index && same($0.element.from, end) }
            guard let first = next.first else { break }
            // A summary: a later chain of legs from the same place reaching the same end.
            let finer = next.dropFirst().first { c in !same(c.element.to, first.element.to) && chains(legs, c.offset, first.element.to) }
            let pick = finer ?? first
            out.append(pick.element); index = pick.offset
        }
        return out
    }
    /// Legs after [start] (from it) reach [to] within a few steps.
    private static func chains(_ legs: [DocPages.Leg], _ start: Int, _ to: String) -> Bool {
        var at = legs[start], i = start
        for _ in 0..<6 {
            if same(at.to, to) { return true }
            guard let n = legs.enumerated().first(where: { $0.offset > i && same($0.element.from, at.to) }) else { return false }
            at = n.element; i = n.offset
        }
        return same(at.to, to)
    }
    private static let hoursRe = JRegex("([0-9]+(?:\\.[0-9]+)?)\\s*(?:[-–]\\s*[0-9.]+\\s*)?(h|hr|hrs|hour|hours)\\b", ignoreCase: true)
    private static let minutesRe = JRegex("([0-9]+)\\s*min", ignoreCase: true)
    /// "3 hr 30 min", "9–10 hours one way" → hours (the first figure).
    static func hours(_ time: String) -> Double {
        if let h = hoursRe.find(time)?[1].flatMap({ Double($0) }) { return h }
        if let m = minutesRe.find(time)?[1].flatMap({ Double($0) }) { return m / 60 }
        return Double.greatestFiniteMagnitude / 8
    }

    private final class Graph {
        var points: [Coordinate] = [], edges: [[(Int, Double)]] = []
        /// Ends of DOC's pieces: where a walk can start or end.
        var ends: [Int] = []
        func link(_ a: Int, _ b: Int, _ cost: Double = 1.0, _ extra: Double = 0.0) {
            if a == b { return }
            let d = DocTracks.meters(points[a], points[b]) * cost + extra
            edges[a].append((b, d)); edges[b].append((a, d))
        }
        init(_ paths: [[Coordinate]]) {
            var pathOf: [Int] = []
            for (pi, p) in paths.enumerated() {
                let start = points.count
                for c in p { points.append(c); edges.append([]); pathOf.append(pi) }
                if points.count > start + 1 { for i in (start + 1)..<points.count { link(i - 1, i) } }
                if !p.isEmpty { ends.append(start); ends.append(points.count - 1) }
            }
            // Pieces meet at junctions: each end joins the nearest point of another piece.
            for e in ends {
                var best = -1, bestD = WalkRoutes.GAP_METERS
                for i in points.indices where pathOf[i] != pathOf[e] { let d = DocTracks.meters(points[e], points[i]); if d < bestD { bestD = d; best = i } }
                if best >= 0 { if bestD <= WalkRoutes.JOIN_METERS { link(e, best) } else { link(e, best, 3.0, 500.0) } }
            }
        }
        var deadEnds: [Int] { var seen = Set<Int>(); return ends.filter { seen.insert($0).inserted } }
        func nearest(_ c: Coordinate, _ within: Double) -> Int? {
            guard let i = points.indices.minByOrNull({ DocTracks.meters(points[$0], c) }), DocTracks.meters(points[i], c) <= within else { return nil }
            return i
        }
        /// Distances and previous points from [source] (Dijkstra).
        func from(_ source: Int) -> ([Double], [Int]) {
            var dist = [Double](repeating: Double.greatestFiniteMagnitude, count: points.count), prev = [Int](repeating: -1, count: points.count)
            dist[source] = 0
            var queue = distanceQueue(); queue.add((0.0, source))
            while let (d, u) = queue.poll() {
                if d > dist[u] { continue }
                for (v, w) in edges[u] where d + w < dist[v] { dist[v] = d + w; prev[v] = u; queue.add((dist[v], v)) }
            }
            return (dist, prev)
        }
        func path(_ prev: [Int], _ to: Int) -> [Int] { var out: [Int] = [], v = to; while v >= 0 { out.append(v); v = prev[v] }; return out.reversed() }
    }
    static let JOIN_METERS = 600.0
    static let ROUTE_SHARE = 0.6
    /// The walk's main line when DOC's legs do not give one: the longest of the
    /// shortest paths between ends of DOC's line.
    static func mainLine(_ paths: [[Coordinate]]) -> [Coordinate] {
        let g = Graph(paths.filter { $0.count >= 2 })
        if g.points.count < 2 { return [] }
        let ends = g.deadEnds.isEmpty ? [0] : g.deadEnds
        var best: [Int]?, bestD = -1.0
        for a in ends {
            let (dist, prev) = g.from(a)
            for b in ends where b != a && dist[b] < Double.greatestFiniteMagnitude && dist[b] > bestD { bestD = dist[b]; best = g.path(prev, b) }
        }
        let line = (best ?? [0]).map { g.points[$0] }
        return line.count >= 2 ? line : (paths.maxByOrNull { DocTracks.length($0) } ?? [])
    }
    /// Ways along DOC's line: the shortest path between each two of its ends, longest first, at most [limit].
    static func endPaths(_ paths: [[Coordinate]], _ limit: Int = 40) -> [[Coordinate]] {
        let g = Graph(paths.filter { $0.count >= 2 })
        if g.points.count < 2 { return [] }
        let ends = g.deadEnds
        var found: [(Double, Int, Int)] = []
        for a in ends { let (dist, _) = g.from(a); for b in ends where b > a && dist[b] < Double.greatestFiniteMagnitude { found.append((dist[b], a, b)) } }
        // sortedByDescending is stable.
        let sorted = found.enumerated().sorted { x, y in x.element.0 > y.element.0 || (x.element.0 == y.element.0 && x.offset < y.offset) }.map { $0.element }
        return sorted.prefix(limit).map { t in g.path(g.from(t.1).1, t.2).map { g.points[$0] } }.filter { $0.count >= 2 }
    }
    private static let kmRe = JRegex("([0-9]+(?:[.,][0-9]+)?)\\s*km", ignoreCase: true), various = JRegex("\\bvarious\\b", ignoreCase: true)
    private static let returnRe = JRegex("\\breturn\\b", ignoreCase: true), loopOrOneWay = JRegex("\\b(loop|one way)\\b", ignoreCase: true)
    /// The length DOC gives the walk on its page, in metres ("16 km return": half).
    static func stated(_ distance: String) -> Double? {
        let all = kmRe.findAll(distance)
        if all.count != 1 || various.containsMatchIn(distance) { return nil }
        guard let km = all[0][1].flatMap({ Double($0.replacingOccurrences(of: ",", with: ".")) }) else { return nil }
        let twice = returnRe.containsMatchIn(distance) && !loopOrOneWay.containsMatchIn(distance)
        return km * 1000 / (twice ? 2 : 1)
    }
    /// The walk itself, of DOC's line; second: whether it is DOC's legs (DOC's direction).
    static func extent(_ route: Route?, _ paths: [[Coordinate]], _ distance: String = "") -> ([[Coordinate]], Bool) {
        let main = mainLine(paths), whole = paths.filter { $0.count >= 2 }
        let legsOk = route != nil && route!.meters >= ROUTE_SHARE * max(1.0, DocTracks.length(main))
        let target = stated(distance)
        let wholeM = whole.sumOf { DocTracks.length($0) }
        guard let t = target else {
            if legsOk && route!.meters >= 0.5 * wholeM { return ([route!.points], true) }
            return DocTracks.length(main) < 0.5 * wholeM ? (whole, false) : ([main], false)
        }
        var options: [([[Coordinate]], Bool)] = []
        if let r = route { options.append(([r.points], true)) }
        options.append(([main], false)); options.append((whole, false))
        options = options.filter { !$0.0.isEmpty && $0.0.sumOf { DocTracks.length($0) } > 0 }
        func error(_ o: ([[Coordinate]], Bool)) -> Double { abs(o.0.sumOf { DocTracks.length($0) } - t) / t }
        guard let best = options.minByOrNull(error) else { return ([main], false) }
        if let legs = options.first(where: { $0.1 }), error(legs) <= error(best) + 0.1 { return legs }
        return best
    }
    /// [extent] as one line for a summary (pieces joined end to end).
    static func walkLine(_ route: Route?, _ paths: [[Coordinate]], _ distance: String = "") -> [Coordinate] {
        let (lines, _) = extent(route, paths, distance)
        return lines.count == 1 ? lines[0] : DocTracks.chain(lines, lines.first!.first!, 3000.0)
    }
    static let SNAP_METERS = 2500.0
    static let EXACT_METERS = 300.0
    static let OTHER_END_METERS = 500.0
    private static let POINT = JRegex("\\b(hut|huts|biv|bivvy|bivouac|shelter|lodge|campsite)\\b", ignoreCase: true)
    static let MATCH = 0.25
    static let GAP_METERS = 4000.0
    static let END_METERS = 12000.0

    /// Why the last [route] was not used (tests and surveys).
    private(set) static var lastFailure = ""
    private static func fail(_ reason: String) -> Route? { lastFailure = reason; return nil }
    /// The walk over [paths] (DOC's line) following [legs]; [locate] places a name near a point.
    static func route(_ paths: [[Coordinate]], _ legs: [DocPages.Leg], _ locate: (String, Coordinate) -> Coordinate?) -> Route? {
        let walked = walked(legs)
        if walked.isEmpty || paths.isEmpty { return fail("no legs or line") }
        if walked.count == 1 && legs.count >= 3 { return fail("legs do not chain") }
        let g = Graph(paths.filter { $0.count >= 2 })
        if g.points.count < 2 { return fail("no line") }
        var minLon = Double.infinity, maxLon = -Double.infinity, minLat = Double.infinity, maxLat = -Double.infinity
        for c in g.points { minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude); minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude) }
        let center = Coordinate((minLon + maxLon) / 2, (minLat + maxLat) / 2)
        let names = Array(walked[0].stops.prefix(1)) + walked.flatMap { $0.stops.dropFirst() }
        let places = names.map { locate(plain($0), center) }
        var stops = [Int?](repeating: nil, count: names.count)
        if names.count > 2 { for i in 1..<(names.count - 1) { stops[i] = places[i].flatMap { g.nearest($0, SNAP_METERS) } } }
        func precise(_ i: Int) -> Int? {
            guard let p = places[i], let n = g.nearest(p, SNAP_METERS), POINT.containsMatchIn(plain(names[i])), DocTracks.meters(g.points[n], p) <= EXACT_METERS else { return nil }
            return n
        }
        func end(_ i: Int, _ neighbour: Int?, _ km: Double?, _ avoid: Int?) -> Int? {
            let place = places[i]
            if place == nil && km == nil { return nil }
            let near = place.flatMap { g.nearest($0, SNAP_METERS) }
            var candidates = g.deadEnds.filter { place == nil || DocTracks.meters(g.points[$0], place!) <= END_METERS }
            if let n = near { candidates.append(n) }
            var seen = Set<Int>()
            candidates = candidates.filter { seen.insert($0).inserted }.filter { c in avoid == nil || DocTracks.meters(g.points[c], g.points[avoid!]) > OTHER_END_METERS }
            if candidates.isEmpty { return near }
            let reach = neighbour.map { g.from($0).0 }
            return candidates.minByOrNull { c -> Double in
                let off = place.map { DocTracks.meters(g.points[c], $0) } ?? 0.0
                if let r = reach, let k = km, r[c] < Double.greatestFiniteMagnitude { return abs(r[c] - k * 1000) + 0.2 * off }
                return off
            }
        }
        let firstNext = (1..<max(1, names.count)).lazy.compactMap { stops.getOrNull($0) ?? nil }.first
        let lastPrev = names.count >= 3 ? stride(from: names.count - 2, through: 1, by: -1).lazy.compactMap { stops.getOrNull($0) ?? nil }.first : nil
        let loop = same(names.first!, names.last!)
        stops[0] = precise(0); stops[names.count - 1] = precise(names.count - 1)
        if stops[0] == nil { stops[0] = end(0, firstNext, walked.first!.km, loop ? nil : stops[names.count - 1]) }
        if stops[names.count - 1] == nil { stops[names.count - 1] = end(names.count - 1, lastPrev ?? stops[0], walked.last!.km, loop ? nil : stops[0]) }
        let order = stops.indices.filter { stops[$0] != nil }
        if order.count < 2 { return fail("fewer than two places on the line") }
        var route: [Int] = [], along: [Int: Double] = [:], walkedM = 0.0
        for k in 1..<order.count {
            let a = stops[order[k - 1]]!, b = stops[order[k]]!
            let (dist, prev) = g.from(a)
            if dist[b] == Double.greatestFiniteMagnitude { return fail("no way between two places") }
            let piece = g.path(prev, b)
            if k == 1 { route += piece; along[order[0]] = 0.0 } else { route += piece.dropFirst() }
            walkedM += dist[b]; along[order[k]] = walkedM
        }
        // A walk does not go back the way it came.
        let repeats = route.count - Set(route).count
        if Double(repeats) > Double(route.count) * 0.1 {
            return fail("retraces itself (\(repeats) of \(route.count) points; places \(order.map { k in names[k] + " " + String(format: "%.3f,%.3f", g.points[stops[k]!].longitude, g.points[stops[k]!].latitude) }))")
        }
        let points = route.map { g.points[$0] }
        // Sections: every leg DOC describes between its ends' places on the route.
        var sections: [Section] = [], cursor = 0
        for l in legs {
            guard let i = (cursor..<max(cursor, names.count)).first(where: { same(names[$0], l.from) && along[$0] != nil }) ?? names.indices.first(where: { same(names[$0], l.from) && along[$0] != nil }) else { continue }
            guard let j = ((i + 1)..<max(i + 1, names.count)).first(where: { same(names[$0], l.to) && along[$0] != nil }) else { continue }
            sections.append(Section(l.title, l.time, l.km, along[i]!, along[j]!, l.blocks)); cursor = i
        }
        let km = walked.map { $0.km }
        let meters = DocTracks.length(points)
        if meters < 200 { return fail("too short") }
        if km.allSatisfy({ $0 != nil }) {
            let total = km.reduce(0.0) { $0 + $1! }
            if abs(meters / 1000 - total) > MATCH * total { return fail("total far from DOC's distances") }
        }
        let measured = sections.filter { $0.km != nil }
        let fit = measured.filter { s in abs((s.to - s.from) / 1000 - s.km!) <= max(1.5, 0.5 * s.km!) }
        if measured.count >= 2 && fit.count * 3 < measured.count * 2 { return fail("legs far from DOC's distances") }
        return Route(points, sections.filter { s in s.km == nil || fit.contains { $0 === s } })
    }
}
