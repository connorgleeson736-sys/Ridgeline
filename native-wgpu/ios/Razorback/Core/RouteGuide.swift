import Foundation

/// The route open when Record was pressed, followed while recording (RouteGuide.kt): how far
/// along it the walk is, and what is left to the next hut or its end. [line] is its elevation
/// profile (heights nil when the map had none), [huts] their distances along it. Fed every fix
/// in order, so a recording read back from disk ends up at the same place.
final class RouteGuide {
    let id: String, name: String, line: [NativeGeo.ProfilePoint], huts: [(Double, String)], length: Double
    private let kx: Double, xs: [Double], ys: [Double]
    /// Metres along the line as drawn; nil until the walk has reached it.
    private(set) var along: Double?
    /// Walked from its end to its start.
    private(set) var back = false
    /// Metres from the line at the last fix.
    private(set) var away = 0.0
    private var furthest = 0.0, px = 0.0, py = 0.0, moved = false
    /// Metres done in the direction walked.
    var done: Double? { along.map { back ? length - $0 : $0 } }
    /// It has heights to draw a graph from.
    let measured: Bool
    /// On the route at the last fix, not off to its side.
    var on: Bool { along != nil && away <= RouteGuide.REACH }
    init(_ id: String, _ name: String, _ line: [NativeGeo.ProfilePoint], _ huts: [(Double, String)]) {
        self.id = id; self.name = name; self.line = line; self.huts = huts; length = line.last?.distance ?? 0
        measured = line.filter { $0.height != nil }.count >= 2
        // Local metres (equirectangular about the route).
        let latitude = line.isEmpty ? 0 : line.reduce(0.0) { $0 + $1.point.latitude } / Double(line.count)
        let k = RouteGuide.METRES * cos(latitude * .pi / 180)
        kx = k; xs = line.map { $0.point.longitude * k }; ys = line.map { $0.point.latitude * RouteGuide.METRES }
    }
    func move(_ p: Coordinate) {
        if line.count < 2 { return }
        let x = p.longitude * kx, y = p.latitude * RouteGuide.METRES
        let step = moved ? hypot(x - px, y - py) : 0
        px = x; py = y; moved = true
        let was = along, expected = was.map { $0 + (back ? -step : step) }
        var near = Double.greatestFiniteMagnitude, best = Double.greatestFiniteMagnitude, at = 0.0
        for i in 1..<line.count {
            let dx = xs[i] - xs[i - 1], dy = ys[i] - ys[i - 1], len = dx * dx + dy * dy
            let t = len > 0 ? min(1, max(0, ((x - xs[i - 1]) * dx + (y - ys[i - 1]) * dy) / len)) : 0
            let d = hypot(xs[i - 1] + dx * t - x, ys[i - 1] + dy * t - y)
            near = min(near, d)
            if d > RouteGuide.REACH { continue }
            let m = line[i - 1].distance + (line[i].distance - line[i - 1].distance) * t
            // Where the line passes the same place twice (there and back, a switchback), the pass
            // that carries on from the last fix; at first, the earlier one.
            let cost = d + (expected.map { min(abs(m - $0) * 0.5, RouteGuide.JUMP) } ?? m * 0.001)
            if cost < best { best = cost; at = m }
        }
        away = near
        if best == Double.greatestFiniteMagnitude { return }
        along = at
        guard let before = was else {
            let toEnd = FieldGeo.meters(p, line[line.count - 1].point), toStart = FieldGeo.meters(p, line[0].point)
            back = toEnd < RouteGuide.ENDS && toEnd < toStart; furthest = done ?? 0; return
        }
        // Off a loop's start towards its end: the loop walked the other way round.
        if !back && before < RouteGuide.REACH && at > length - 2 * RouteGuide.REACH && length > 6 * RouteGuide.REACH { back = true; furthest = done ?? 0; return }
        let now = done ?? 0
        if abs(at - before) > step * 3 + RouteGuide.REACH { furthest = now } // a short cut, or back on the line further along
        furthest = max(furthest, now)
        // Turned round: what is ahead now is the way back.
        if furthest - now > RouteGuide.TURN { back.toggle(); furthest = done ?? 0 }
    }
    /// What the card says is ahead: a hut or the end ([name]), and how far ([note]).
    struct Ahead: Equatable { let name: String, note: String }
    func ahead() -> Ahead {
        guard let at = done, let here = along else { return Ahead(name: name, note: moved ? "\(RouteGuide.short(away)) to the route" : "Finding GPS…") }
        let stops = huts.map { (back ? length - $0.0 : $0.0, $0.1) }.sorted { $0.0 < $1.0 }
        // A hut at the end is the end.
        let end = stops.last { length - $0.0 <= RouteGuide.END_HUT }?.1 ?? name
        let next = stops.first { $0.0 > at + RouteGuide.PASSED && length - $0.0 > RouteGuide.END_HUT }
        let to = next?.0 ?? length, title = next?.1 ?? end
        if away > RouteGuide.REACH { return Ahead(name: title, note: "\(RouteGuide.short(away)) off the route") }
        if to - at <= RouteGuide.ARRIVED { return Ahead(name: title, note: "You’re there") }
        var climb = 0
        if let s = NativeGeo.section(line, here, back ? length - to : to), s.complete { climb = Int(((back ? s.descent : s.ascent) / 10).rounded()) * 10 }
        let left = RouteGuide.short(to - at)
        return Ahead(name: title, note: climb > 0 ? "\(left) · \(FieldGeo.height(Double(climb))) up to go" : "\(left) to go")
    }
    /// Its profile in the direction walked.
    func walked() -> [NativeGeo.ProfilePoint] {
        back ? line.reversed().map { NativeGeo.ProfilePoint(point: $0.point, distance: length - $0.distance, height: $0.height) } : line
    }
    /// The line still ahead, from the nearest place on it; all of it until the walk reaches it.
    func rest() -> [Coordinate] {
        guard let at = done else { return line.map { $0.point } }
        let way = walked()
        guard let i = way.firstIndex(where: { $0.distance > at }) else { return [] }
        if i == 0 { return way.map { $0.point } }
        let a = way[i - 1], b = way[i], k = (at - a.distance) / (b.distance - a.distance)
        return [Coordinate(a.point.longitude + (b.point.longitude - a.point.longitude) * k, a.point.latitude + (b.point.latitude - a.point.latitude) * k)] + way[i...].map { $0.point }
    }
    func encode() -> String {
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ") }
        var s = "#1\n\(id)\n\(plain(name))\n" + huts.map { "\($0.0)|\(plain($0.1))" }.joined(separator: "\t") + "\n"
        for p in line { s += "\(p.point.longitude),\(p.point.latitude),\(p.distance),\(p.height.map { "\($0)" } ?? "")\n" }
        return s
    }
    private static let METRES = 111_320.0
    /// On the route: tracks on the map can be a good way from where they are walked.
    static let REACH = 150.0
    /// The most a break in the way along the line counts against it, in metres off the line.
    private static let JUMP = 60.0
    private static let TURN = 300.0, ENDS = 500.0, END_HUT = 300.0, PASSED = 100.0, ARRIVED = 50.0
    /// "4.6 km", "320 m" (to 10 m: it is read at a glance).
    static func short(_ m: Double) -> String { m < 995 ? "\(Int((m / 10).rounded()) * 10) m" : String(format: "%.1f km", m / 1000) }
    /// A route whose heights are not to hand: its line alone.
    static func flat(_ points: [Coordinate]) -> [NativeGeo.ProfilePoint] {
        var d = 0.0
        return points.enumerated().map { i, p in if i > 0 { d += NativeGeo.distance(points[i - 1], p) }; return NativeGeo.ProfilePoint(point: p, distance: d) }
    }
    static func decode(_ text: String) -> RouteGuide? {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if rows.count < 6 || rows[0] != "#1" { return nil }
        let huts: [(Double, String)] = rows[3].split(separator: "\t").compactMap { h in
            guard let k = h.firstIndex(of: "|"), let d = Double(h[..<k]) else { return nil }
            return (d, String(h[h.index(after: k)...]))
        }
        let line: [NativeGeo.ProfilePoint] = rows.dropFirst(4).compactMap { r in
            let v = r.split(separator: ",", omittingEmptySubsequences: false)
            guard v.count >= 4, let lon = Double(v[0]), let lat = Double(v[1]), let d = Double(v[2]) else { return nil }
            return NativeGeo.ProfilePoint(point: Coordinate(lon, lat), distance: d, height: Double(v[3]))
        }
        return line.count < 2 ? nil : RouteGuide(rows[1], rows[2], line, huts)
    }
}

/// What the lock screen says while recording (RecordingCard in RouteGuide.kt): the Live
/// Activity here. [graph]: heights as 0–100 of the card's graph (empty: none yet), walked up
/// to [done].
struct RecordingCard: Equatable {
    let title: String, note: String, graph: [Int], done: Double
    static let COLUMNS = 80
    /// Ground flatter than this is not drawn as mountains.
    private static let LEAST = 120.0
    /// [position]: the grid reference may show (Map layers > Advanced).
    static func of(_ paused: Bool, _ fixes: [TrackFix], _ guide: RouteGuide?, _ position: Bool) -> RecordingCard {
        let ahead = guide?.ahead()
        let title = ahead?.name ?? (paused ? "Recording paused" : "Recording")
        let note: String
        if let a = ahead { note = paused ? "Paused · \(a.note)" : a.note }
        else if let last = fixes.last { note = position ? NzGrid.topo50(last.point) ?? "" : "" }
        else { note = "Finding GPS…" }
        if let g = guide, let done = g.done {
            let planned = graph(g.walked())
            if !planned.isEmpty { return RecordingCard(title: title, note: note, graph: planned, done: min(1, max(0, done / g.length))) }
        }
        return RecordingCard(title: title, note: note, graph: graph(TrackLog.profile(fixes)), done: 1)
    }
    /// [profile] evenly spaced over the card's width; empty with too little to draw.
    static func graph(_ profile: [NativeGeo.ProfilePoint]) -> [Int] {
        let known = profile.filter { $0.height != nil }
        guard let first = profile.first?.distance, let last = profile.last?.distance, last - first >= 50, known.count >= 2, known.count >= profile.count * 8 / 10 else { return [] }
        let heights = (0..<COLUMNS).map { NativeGeo.profileAt(known, first + (last - first) * Double($0) / Double(COLUMNS - 1))?.height ?? 0 }
        let low = heights.min() ?? 0, span = max((heights.max() ?? 0) - low, LEAST)
        return heights.map { Int((($0 - low) / span * 100 + 0.5).rounded(.down)) }
    }
}
