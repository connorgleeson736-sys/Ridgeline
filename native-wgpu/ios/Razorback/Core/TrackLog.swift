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

/// A saved recording as the GPS gave it: every fix with its time and height, kept beside the
/// route made from it (a route holds its line only). [elapsed]: without the pauses. [mark]:
/// the route's line as it was saved, so the times are not shown for a line since edited.
final class TrackLog {
    let started: Int64, elapsed: Int64, fixes: [TrackFix], mark: Int64
    /// Time on the move: legs slower than about 1 km/h (a rest, or the GPS wandering) are left out.
    let moving: Int64
    let distance: Double
    private static let MOVING = 0.27
    init(started: Int64, elapsed: Int64, fixes: [TrackFix], mark: Int64) {
        self.started = started; self.elapsed = elapsed; self.fixes = fixes; self.mark = mark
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
    /// The GPX of a saved route: its recording with heights and times while the line is as recorded.
    static func gpxOf(_ route: String?, _ name: String, _ points: [Coordinate]) throws -> Data {
        if let id = route, let log = read(id), log.matches(points), log.fixes.count >= 2 { return log.gpx(name.ktrim.ifEmpty("Mountain route")) }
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
