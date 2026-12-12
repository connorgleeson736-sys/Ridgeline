import Foundation

/// NZTM2000 (EPSG:2193: GRS80, central meridian 173°, scale 0.9996, false origin
/// 1,600,000 E / 10,000,000 N) and Topo50 sheet references ("BX15 693 691"). (FieldMath.kt)
enum NzGrid {
    struct Grid: Equatable { let easting: Double; let northing: Double }
    private static let A = 6378137.0
    private static let F = 1 / 298.257222101
    private static let K0 = 0.9996
    private static let FALSE_EASTING = 1_600_000.0
    private static let FALSE_NORTHING = 10_000_000.0
    private static let LON0 = 173.0 * .pi / 180
    /// Topo50 sheets: 24 km wide, 36 km tall; column 01 starts at 1,012,000 E and row AS at 6,234,000 N.
    static let SHEET_WEST = 1_012_000.0
    static let SHEET_NORTH = 6_234_000.0
    static let SHEET_WIDTH = 24_000.0
    static let SHEET_HEIGHT = 36_000.0
    /// Row letters: pairs of A–Z without I and O, from AS to CK.
    static let ROWS: [String] = {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let all = letters.flatMap { a in letters.map { b in String(a) + String(b) } }
        return Array(all[all.firstIndex(of: "AS")!...all.firstIndex(of: "CK")!])
    }()
    /// Transverse Mercator forward (Snyder's series, well under a millimetre across New Zealand).
    static func nztm(_ latitude: Double, _ longitude: Double) -> Grid {
        let phi = latitude * .pi / 180, lam = longitude * .pi / 180
        let e2 = 2 * F - F * F, ep2 = e2 / (1 - e2)
        let s = sin(phi), c = cos(phi), t = tan(phi)
        let n = A / (1 - e2 * s * s).squareRoot(), tt = t * t, cc = ep2 * c * c, a = (lam - LON0) * c
        let m1 = (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256) * phi
        let m2 = (3 * e2 / 8 + 3 * e2 * e2 / 32 + 45 * e2 * e2 * e2 / 1024) * sin(2 * phi)
        let m3 = (15 * e2 * e2 / 256 + 45 * e2 * e2 * e2 / 1024) * sin(4 * phi)
        let m4 = (35 * e2 * e2 * e2 / 3072) * sin(6 * phi)
        let m = A * (m1 - m2 + m3 - m4)
        let x = K0 * n * (a + (1 - tt + cc) * pow(a, 3) / 6 + (5 - 18 * tt + tt * tt + 72 * cc - 58 * ep2) * pow(a, 5) / 120)
        let y = K0 * (m + n * t * (a * a / 2 + (5 - tt + 9 * cc + 4 * cc * cc) * pow(a, 4) / 24 + (61 - 58 * tt + tt * tt + 600 * cc - 330 * ep2) * pow(a, 6) / 720))
        return Grid(easting: FALSE_EASTING + x, northing: FALSE_NORTHING + y)
    }
    static func nztm(_ point: Coordinate) -> Grid { nztm(point.latitude, point.longitude) }
    /// The Topo50 sheet ("BX15") a grid position is on, or nil outside the series.
    static func sheet(_ g: Grid) -> String? {
        let column = Int(floor((g.easting - SHEET_WEST) / SHEET_WIDTH)) + 1
        let row = Int(floor((SHEET_NORTH - g.northing) / SHEET_HEIGHT))
        if !(1...99).contains(column) || !ROWS.indices.contains(row) { return nil }
        return ROWS[row] + (column < 10 ? "0" : "") + String(column)
    }
    /// A Topo50 grid reference to 100 m: sheet, then three easting and three northing figures.
    static func topo50(_ g: Grid) -> String? {
        guard let sheet = sheet(g) else { return nil }
        func figures(_ v: Double) -> String { let n = Int64(floor(v)) % 100_000 / 100; return String(repeating: "0", count: max(0, 3 - String(n).count)) + String(n) }
        return "\(sheet) \(figures(g.easting)) \(figures(g.northing))"
    }
    static func topo50(_ point: Coordinate) -> String? { topo50(nztm(point)) }
    /// "1369 289 E  5169 138 N": metres, the last three figures apart.
    static func nztmText(_ g: Grid) -> String {
        func split(_ v: Double) -> String { let s = String(Int64(floor(v))); return "\(s.dropLast(3)) \(s.suffix(3))" }
        return "\(split(g.easting)) E  \(split(g.northing)) N"
    }
    static func latLonText(_ p: Coordinate) -> String { String(format: "%.5f, %.5f", p.latitude, p.longitude) }
}

/// Distances, bearings and their text for the ruler, waypoints and recording.
enum FieldGeo {
    private static let R = 6371008.8
    static func meters(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
        let dp = p2 - p1, dl = (b.longitude - a.longitude) * .pi / 180
        let h = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 2 * R * asin(min(1, h.squareRoot()))
    }
    /// Initial great-circle bearing from [a] to [b], degrees true (0–360).
    static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180, dl = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
    static func length(_ points: [Coordinate]) -> Double { points.count < 2 ? 0 : (1..<points.count).reduce(0) { $0 + meters(points[$1 - 1], points[$1]) } }
    static func distance(_ m: Double) -> String {
        if m < 1000 { return "\(Int(m.rounded())) m" }
        return m < 10_000 ? String(format: "%.2f km", m / 1000) : String(format: "%.1f km", m / 1000)
    }
    static func degrees(_ d: Double) -> String {
        let v = (d.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return "\(Int(v.rounded()) % 360)°"
    }
    /// "1,234 m".
    static func height(_ m: Double) -> String {
        let v = Int(m.rounded()), s = String(abs(v))
        var out = ""
        for (i, ch) in s.enumerated() { if i > 0 && (s.count - i) % 3 == 0 { out.append(",") }; out.append(ch) }
        return (v < 0 ? "-" : "") + out + " m"
    }
    /// "+640 m" / "−640 m" (a true minus sign).
    static func signedHeight(_ m: Double) -> String { (m < 0 ? "−" : "+") + height(abs(m)) }
    /// "1:24:05" / "24:05".
    static func duration(_ millis: Int64) -> String {
        let s = millis / 1000, h = s / 3600, m = s / 60 % 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
    static func speed(_ metresPerSecond: Double) -> String { String(format: "%.1f km/h", metresPerSecond * 3.6) }
}

/// A place the user marked: a name, one of [Waypoint.KINDS], a note and where it is.
struct Waypoint: Equatable {
    let id: String, name: String, kind: Int, note: String, point: Coordinate, height: Double?, created: Int64
    static let KINDS = ["Camp", "Water", "Hazard", "Photo", "Flag"]
    /// Pin colours (ARGB): green, blue, red, purple, orange.
    static let COLOURS: [Int32] = [Int32(bitPattern: 0xff2e7d46), Int32(bitPattern: 0xff2478d6), Int32(bitPattern: 0xffd8342b), Int32(bitPattern: 0xff8a49b8), Int32(bitPattern: 0xffe8831f)]
    /// GPX symbol names (Garmin's, as most apps read them).
    static let SYMBOLS = ["Campground", "Drinking Water", "Danger Area", "Scenic Area", "Flag, Blue"]
    var title: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? Waypoint.KINDS[kind] : name }
    func json() -> [String: Any] {
        ["id": id, "name": name, "kind": kind, "note": note, "lon": point.longitude, "lat": point.latitude, "height": height.map { $0 as Any } ?? NSNull(), "created": created]
    }
    static func from(_ o: [String: Any]) -> Waypoint? {
        guard let id = o["id"] as? String, let lon = (o["lon"] as? NSNumber)?.doubleValue, let lat = (o["lat"] as? NSNumber)?.doubleValue,
              let p = Coordinate.valid(lon, lat) else { return nil }
        let kind = min(max((o["kind"] as? NSNumber)?.intValue ?? 0, 0), KINDS.count - 1)
        return Waypoint(id: id, name: o["name"] as? String ?? "", kind: kind, note: o["note"] as? String ?? "", point: p,
                        height: (o["height"] as? NSNumber)?.doubleValue, created: (o["created"] as? NSNumber)?.int64Value ?? 0)
    }
}

/// Waypoints, kept on the phone (a small JSON list in preferences).
final class WaypointStore {
    private let defaults: UserDefaults
    private(set) var all: [Waypoint] = []
    var onChange: () -> Void = {}
    init(_ defaults: UserDefaults = UserDefaults(suiteName: "waypoints") ?? .standard) {
        self.defaults = defaults
        all = WaypointStore.parse(defaults.string(forKey: "list") ?? "[]")
    }
    static func parse(_ text: String) -> [Waypoint] {
        guard let data = text.data(using: .utf8), let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list.compactMap(Waypoint.from)
    }
    static func encode(_ list: [Waypoint]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: list.map { $0.json() }) else { return "[]" }
        return String(data: data, encoding: .utf8) ?? "[]"
    }
    private func write(_ list: [Waypoint]) { all = list; defaults.set(WaypointStore.encode(list), forKey: "list"); onChange() }
    func save(_ w: Waypoint) { write(all.contains { $0.id == w.id } ? all.map { $0.id == w.id ? w : $0 } : all + [w]) }
    func delete(_ id: String) { write(all.filter { $0.id != id }) }
    func byId(_ id: String) -> Waypoint? { all.first { $0.id == id } }
    /// GPX 1.1 with one <wpt> each (name, kind as symbol and type, note, height).
    static func gpx(_ list: [Waypoint]) -> Data {
        func esc(_ v: String) -> String {
            var out = ""
            for c in v { switch c { case "<": out += "&lt;"; case ">": out += "&gt;"; case "&": out += "&amp;"; case "\"": out += "&quot;"; case "'": out += "&apos;"; default: out.append(c) } }
            return out
        }
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\">"
        for w in list {
            s += "<wpt lat=\"\(w.point.latitude)\" lon=\"\(w.point.longitude)\">"
            if let h = w.height { s += "<ele>\(String(format: "%.1f", h))</ele>" }
            s += "<name>\(esc(w.title))</name>"
            if !w.note.trimmingCharacters(in: .whitespaces).isEmpty { s += "<desc>\(esc(w.note))</desc>" }
            s += "<sym>\(esc(Waypoint.SYMBOLS[w.kind]))</sym><type>\(esc(Waypoint.KINDS[w.kind]))</type></wpt>"
        }
        s += "</gpx>"
        return Data(s.utf8)
    }
}
