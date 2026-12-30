import Foundation

/// One GPS fix of a recording (TrackLog.kt). [gap]: the first one after a pause (the way to
/// it was not recorded).
struct TrackFix {
    let point: Coordinate
    let altitude: Double?
    let time: Int64
    let accuracy: Double
    var gap = false
    var line: String { "\(point.longitude),\(point.latitude),\(altitude.map { String($0) } ?? ""),\(time),\(accuracy)\(gap ? ",1" : "")" }
    /// A line of the recording file; nil for one cut short (the phone went off part way).
    static func parse(_ line: String) -> TrackFix? {
        let v = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard v.count >= 5, let lon = Double(v[0]), let lat = Double(v[1]), let p = Coordinate.valid(lon, lat), let t = Int64(v[3]), let a = Double(v[4]) else { return nil }
        return TrackFix(point: p, altitude: Double(v[2]), time: t, accuracy: a, gap: v.count > 5 && v[5] == "1")
    }
}

/// Metres climbed and dropped, counting a climb only once it passes [step] (GPS heights wander by metres).
struct Climb {
    private(set) var up = 0.0, down = 0.0
    private var base: Double?
    private static let step = 4.0
    /// A break in the line: the height across it was not walked.
    mutating func rest() { base = nil }
    mutating func add(_ h: Double) {
        guard let b = base else { base = h; return }
        if h - b >= Climb.step { up += h - b; base = h } else if b - h >= Climb.step { down += b - h; base = h }
    }
}

/// A saved recording as the GPS gave it: every fix with its time and height, kept beside the
/// route made from it (a route holds its line only). [elapsed]: without the pauses. [mark]:
/// the route's line as it was saved, so the times are not shown for a line since edited.
final class TrackLog {
    let started: Int64, elapsed: Int64, fixes: [TrackFix], mark: Int64
    /// Time on the move: legs slower than about 1 km/h (a rest, or the GPS wandering) are left out.
    let moving: Int64
    let distance: Double
    /// Climbed, dropped and the highest point, as recorded (nil: no heights).
    let ascent: Double, descent: Double, highest: Double?
    private static let MOVING = 0.27
    init(started: Int64, elapsed: Int64, fixes: [TrackFix], mark: Int64) {
        self.started = started; self.elapsed = elapsed; self.fixes = fixes; self.mark = mark
        var climb = Climb()
        for (i, f) in fixes.enumerated() {
            if i > 0 && (f.gap || TrackLog.jump(fixes[i - 1], f)) { climb.rest() }
            if let h = f.altitude { climb.add(h) }
        }
        ascent = climb.up; descent = climb.down; highest = fixes.compactMap { $0.altitude }.max()
        var time: Int64 = 0, metres = 0.0
        for (a, b) in zip(fixes, fixes.dropFirst()) where !b.gap && !TrackLog.jump(a, b) {
            let m = FieldGeo.meters(a.point, b.point), t = b.time - a.time
            metres += m
            if t > 0 && m / (Double(t) / 1000) >= TrackLog.MOVING { time += t }
        }
        distance = metres; moving = min(time, elapsed)
    }
    /// Metres a second while moving, or nil when there is too little to say.
    var speed: Double? { moving >= 10_000 && distance >= 20 ? distance / (Double(moving) / 1000) : nil }
    func matches(_ points: [Coordinate]) -> Bool { mark == TrackLog.markOf(points) }
    /// Its elevation profile along the saved line ([length] metres), or nil when the GPS gave too few heights.
    func profile(_ length: Double) -> [NativeGeo.ProfilePoint]? {
        let inside = fixes.filter { $0.point.inNewZealand() }
        if inside.count < 2 || inside.filter({ $0.altitude != nil }).count < max(2, inside.count * 8 / 10) { return nil }
        return TrackLog.profile(inside, length)
    }
    /// Heights are evened out over this far either way: a GPS height wanders a metre or two a fix.
    private static let even = 20.0
    /// The elevation profile of [fixes], with their times. Its distance is what was walked (no
    /// pauses), or, given [length], the whole line's, fitted to it.
    static func profile(_ fixes: [TrackFix], _ length: Double? = nil) -> [NativeGeo.ProfilePoint] {
        let n = fixes.count
        var d = [Double](repeating: 0, count: n), sum = [Double](repeating: 0, count: n + 1), count = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            let f = fixes[i]
            if i > 0 { let a = fixes[i - 1]; d[i] = d[i - 1] + (length == nil && (f.gap || jump(a, f)) ? 0 : FieldGeo.meters(a.point, f.point)) }
            sum[i + 1] = sum[i] + (f.altitude ?? 0); count[i + 1] = count[i] + (f.altitude == nil ? 0 : 1)
        }
        var fit = 1.0
        if let length = length, let last = d.last, last > 0 { fit = length / last }
        let speed = speeds(fixes)
        var lo = 0, hi = 0, out: [NativeGeo.ProfilePoint] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            while d[i] - d[lo] > even { lo += 1 }
            while hi < n && d[hi] - d[i] <= even { hi += 1 }
            // As far either way, so that a steady slope stays itself right to its ends.
            let reach = min(i - lo, hi - 1 - i), from = i - reach, to = i + reach + 1
            let height: Double? = fixes[i].altitude == nil ? nil : (sum[to] - sum[from]) / Double(count[to] - count[from])
            out.append(NativeGeo.ProfilePoint(point: fixes[i].point, distance: d[i] * fit, height: height, time: fixes[i].time, speed: speed[i]))
        }
        return out
    }
    /// Speed is taken over this long either side of a fix (or to the fixes beside it when they
    /// are further apart): from one fix to the next it is mostly the GPS wandering.
    private static let speedMillis: Int64 = 20_000
    /// Metres a second at each fix, never across a pause; nil where there is nothing to go by.
    static func speeds(_ fixes: [TrackFix]) -> [Double?] {
        let n = fixes.count
        var d = [Double](repeating: 0, count: n), run = [Int](repeating: 0, count: n)
        for i in 0..<n where i > 0 {
            let broken = fixes[i].gap || jump(fixes[i - 1], fixes[i])
            run[i] = run[i - 1] + (broken ? 1 : 0)
            d[i] = d[i - 1] + (broken ? 0 : FieldGeo.meters(fixes[i - 1].point, fixes[i].point))
        }
        var lo = 0, hi = 0, out: [Double?] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            while lo < i && (run[lo] != run[i] || fixes[i].time - fixes[lo].time > speedMillis) { lo += 1 }
            hi = max(hi, i)
            while hi + 1 < n && run[hi + 1] == run[i] && fixes[hi + 1].time - fixes[i].time <= speedMillis { hi += 1 }
            let a = lo == i && i > 0 && run[i - 1] == run[i] ? i - 1 : lo
            let b = hi == i && i + 1 < n && run[i + 1] == run[i] ? i + 1 : hi
            let t = fixes[b].time - fixes[a].time
            out.append(t > 0 ? (d[b] - d[a]) / (Double(t) / 1000) : nil)
        }
        return out
    }
    private static func format(_ t: Int64, _ pattern: String, _ locale: Locale) -> String {
        let f = DateFormatter(); f.locale = locale; f.dateFormat = pattern
        return f.string(from: Date(timeIntervalSince1970: Double(t) / 1000))
    }
    /// "14:05".
    static func clock(_ t: Int64) -> String { format(t, "HH:mm", Locale(identifier: "en_US_POSIX")) }
    /// "7 Dec 2026, 14:05–16:20".
    func dates() -> String {
        let end = fixes.last?.time ?? (started + elapsed)
        let a = TrackLog.format(started, "d MMM yyyy", .current), b = TrackLog.format(end, "d MMM yyyy", .current)
        return "\(a), \(TrackLog.clock(started))–\(a == b ? "" : b + ", ")\(TrackLog.clock(end))"
    }
    func encode() -> String { (["#1,\(started),\(elapsed),\(mark)"] + fixes.map { $0.line }).joined(separator: "\n") + "\n" }
    /// A GPX track with each fix's height and time, a segment for each stretch between pauses.
    func gpx(_ name: String) -> Data {
        let iso = ISO8601DateFormatter()
        func stamp(_ t: Int64) -> String { iso.string(from: Date(timeIntervalSince1970: Double(t / 1000))) }
        let title = GpxCodec.escape(name)
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>"
        s += "\(title)</name><time>\(stamp(started))</time></metadata><trk><name>\(title)</name><trkseg>"
        var last: TrackFix?
        for f in fixes where f.point.inNewZealand() {
            if let l = last, f.gap || TrackLog.jump(l, f) { s += "</trkseg><trkseg>" }
            last = f
            s += "<trkpt lat=\"\(JavaValue.doubleString(f.point.latitude))\" lon=\"\(JavaValue.doubleString(f.point.longitude))\">"
            if let h = f.altitude { s += "<ele>\(String(format: "%.1f", h))</ele>" }
            s += "<time>\(stamp(f.time))</time></trkpt>"
        }
        return Data((s + "</trkseg></trk></gpx>").utf8)
    }
    /// The GPX of its line since edited: each point still where a fix was keeps that fix's height
    /// and time (no times when the line now runs another way); nil when none is.
    func gpx(_ name: String, _ points: [Coordinate]) -> Data? {
        struct Place: Hashable { let x: UInt64, y: UInt64; init(_ p: Coordinate) { x = p.longitude.bitPattern; y = p.latitude.bitPattern } }
        var at: [Place: TrackFix] = [:]
        for f in fixes where at[Place(f.point)] == nil { at[Place(f.point)] = f }
        let found = points.map { at[Place($0)] }, known = found.compactMap { $0 }
        if known.isEmpty { return nil }
        let timed = zip(known, known.dropFirst()).allSatisfy { $1.time >= $0.time }
        let iso = ISO8601DateFormatter(), title = GpxCodec.escape(name)
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>"
        s += "\(title)</name></metadata><trk><name>\(title)</name><trkseg>"
        for (p, f) in zip(points, found) {
            s += "<trkpt lat=\"\(JavaValue.doubleString(p.latitude))\" lon=\"\(JavaValue.doubleString(p.longitude))\">"
            if let h = f?.altitude { s += "<ele>\(String(format: "%.1f", h))</ele>" }
            if timed, let t = f?.time { s += "<time>\(iso.string(from: Date(timeIntervalSince1970: Double(t / 1000))))</time>" }
            s += "</trkpt>"
        }
        return Data((s + "</trkseg></trk></gpx>").utf8)
    }
    /// Over a kilometre at more than 250 km/h: no one walked it.
    static func jump(_ a: TrackFix, _ b: TrackFix) -> Bool {
        let m = FieldGeo.meters(a.point, b.point); if m < 1000 { return false }
        let s = Double(b.time - a.time) / 1000
        return s <= 0 || m / s > 70
    }
    static func markOf(_ points: [Coordinate]) -> Int64 {
        points.reduce(Int64(points.count)) { h, p in
            (h &* 31 &+ Int64(bitPattern: p.longitude.bitPattern)) &* 31 &+ Int64(bitPattern: p.latitude.bitPattern)
        }
    }
    static func decode(_ text: String) -> TrackLog? {
        let lines = text.split(separator: "\n")
        guard let head = lines.first?.split(separator: ","), head.count >= 4, head[0] == "#1", let s = Int64(head[1]), let e = Int64(head[2]), let m = Int64(head[3]) else { return nil }
        return TrackLog(started: s, elapsed: e, fixes: lines.dropFirst().compactMap { TrackFix.parse(String($0)) }, mark: m)
    }
    /// "14:38 /km".
    static func pace(_ metresPerSecond: Double) -> String { let s = Int((1000 / metresPerSecond).rounded()); return "\(s / 60):" + String(format: "%02d", s % 60) + " /km" }
    /// "2 h 05 min" / "48 min".
    static func time(_ millis: Int64) -> String { let m = millis / 60_000; return m >= 60 ? "\(m / 60) h " + String(format: "%02d", Int(m % 60)) + " min" : "\(m) min" }

    static func file(_ route: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tracks").appendingPathComponent(route + ".csv")
    }
    static func read(_ route: String) -> TrackLog? { (try? String(contentsOf: file(route), encoding: .utf8)).flatMap(decode) }
    func write(_ route: String) {
        let to = TrackLog.file(route)
        try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(encode().utf8).write(to: to, options: .atomic)
    }
    /// The GPX of a saved route: its recording with heights and times (after an edit, for the points still as recorded).
    static func gpxOf(_ route: String?, _ name: String, _ points: [Coordinate]) throws -> Data {
        if let id = route, let log = read(id), log.fixes.count >= 2 {
            let title = name.ktrim.ifEmpty("Mountain route")
            if log.matches(points) { return log.gpx(title) }
            if let edited = log.gpx(title, points) { return edited }
        }
        return try GpxCodec.encode(name, points)
    }
}

/// The recording's line for drawing, kept as it grows (RecordedLine in TrackLog.kt): what is
/// behind is thinned once, a stretch at a time, so a long day costs no more to draw than a
/// short one. The saved route keeps every fix.
struct RecordedLine {
    private var settled: [Coordinate] = [], upTo = 0, first: Int64 = 0
    private static let STRETCH = 200, LIVE = 50, MOST = 1600
    mutating func of(_ fixes: [TrackFix]) -> [Coordinate] {
        let start = fixes.first?.time ?? 0
        if fixes.count < upTo || start != first { settled = []; upTo = 0; first = start }
        while fixes.count - upTo > RecordedLine.STRETCH + RecordedLine.LIVE {
            // Each stretch ends on the next one's first point, which that one adds.
            settled += DocTracks.thin(fixes[upTo...(upTo + RecordedLine.STRETCH)].map { $0.point }, 1).dropLast(); upTo += RecordedLine.STRETCH
            if settled.count > RecordedLine.MOST { settled = DocTracks.simplify(settled, RecordedLine.MOST / 2) }
        }
        return settled + fixes[upTo...].map { $0.point }
    }
}
