import Foundation

/// The NZ Avalanche Advisory's regions and today's forecasts (avalanche.net.nz, © NZ
/// Mountain Safety Council; the same JSON its own website reads). Parsing only: the app
/// fetches, caches and shows them (AvalancheUi). (Avalanche.kt)
enum Avalanche {
    static let REGIONS_URL = "https://www.avalanche.net.nz/api/region"
    static let FORECASTS_URL = "https://www.avalanche.net.nz/api/forecast"
    static let SITE = "https://www.avalanche.net.nz"
    /// A forecast older than this is not today's: the region shows no rating.
    static let CURRENT_MILLIS: Int64 = 36 * 60 * 60 * 1000
    final class Region {
        let id: Int, title: String, slug: String, area: HuntingAreas.Area
        init(_ id: Int, _ title: String, _ slug: String, _ area: HuntingAreas.Area) { self.id = id; self.title = title; self.slug = slug; self.area = area }
        func contains(_ p: Coordinate) -> Bool { area.contains((p.longitude + 180) / 360, CameraMath.mercatorY(p.latitude)) }
        var page: String { "\(SITE)/region/\(slug)" }
    }
    /// One altitude band: its rating (1 Low to 5 Extreme; 0 none), and where it applies.
    struct Band {
        let rating: Int, from: Int?, to: Int?, description: String
        /// "Above 2,000 m", "1,500–2,000 m", "Below 1,500 m".
        func label(_ index: Int) -> String {
            func m(_ v: Int) -> String { FieldGeo.height(Double(v)) }
            func n(_ v: Int) -> String { String(m(v).dropLast(2)) }
            if index == 0, let f = from { return "Above \(m(f))" }
            if let f = from, let t = to { return "\(n(f))–\(n(t)) m" }
            if let f = from { return "Below \(m(f))" }
            return "All heights"
        }
    }
    struct Forecast {
        let regionId: Int, edited: Int64, bands: [Band], dangers: [String], note: String
        func current(_ now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool { edited > 0 && now - edited < CURRENT_MILLIS }
        /// The highest band rating (0: none).
        var rating: Int { bands.map { $0.rating }.max() ?? 0 }
    }
    static let NAMES = ["No rating", "Low", "Moderate", "Considerable", "High", "Extreme"]
    /// The international danger scale's colours (ARGB): green, yellow, orange, red, black.
    static let COLOURS: [Int32] = [Int32(bitPattern: 0xff9aa0a8), Int32(bitPattern: 0xff50b848), Int32(bitPattern: 0xfffff200), Int32(bitPattern: 0xfff7941e), Int32(bitPattern: 0xffed1c24), Int32(bitPattern: 0xff231f20)]
    static func name(_ rating: Int) -> String { NAMES[min(max(rating, 0), 5)] }
    static func colour(_ rating: Int) -> Int32 { COLOURS[min(max(rating, 0), 5)] }

    private static func object(_ text: String) -> [String: Any]? {
        guard let d = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }
    static func regions(_ json: String) -> [Region] {
        guard let list = object(json)?["regions"] as? [[String: Any]] else { return [] }
        var out: [Region] = []
        for r in list {
            guard let id = int(r["id"]), let geometry = r["geometry"] as? String, !geometry.isEmpty, geometry != "null" else { continue }
            var rings: [[VectorTile.Point]] = []
            for layer in object(geometry)?["layers"] as? [[String: Any]] ?? [] {
                guard let g = layer["geometry"] as? [String: Any], let coords = g["coordinates"] as? [Any] else { continue }
                switch g["type"] as? String {
                case "Polygon": for ring in coords { rings.append(points(ring)) }
                case "MultiPolygon": for poly in coords { for ring in poly as? [Any] ?? [] { rings.append(points(ring)) } }
                default: break
                }
            }
            rings = rings.filter { $0.count >= 3 }
            if rings.isEmpty { continue }
            let title = r["title"] as? String ?? ""
            out.append(Region(id, title, r["urlSegment"] as? String ?? "", HuntingAreas.Area(Int64(id), title, "", "", "", 0, rings)))
        }
        return out
    }
    private static func points(_ ring: Any) -> [VectorTile.Point] {
        (ring as? [Any] ?? []).compactMap { p in
            guard let a = p as? [Any], a.count >= 2, let lon = (a[0] as? NSNumber)?.doubleValue, let lat = (a[1] as? NSNumber)?.doubleValue else { return nil }
            return VectorTile.Point((lon + 180) / 360, CameraMath.mercatorY(lat))
        }
    }
    /// The latest forecast for each region.
    static func forecasts(_ json: String) -> [Int: Forecast] {
        guard let list = object(json)?["forecasts"] as? [[String: Any]] else { return [:] }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd HH:mm:ss"; format.timeZone = TimeZone(identifier: "Pacific/Auckland")
        var out: [Int: Forecast] = [:]
        for f in list {
            guard let region = int(f["regionId"]), region >= 0 else { continue }
            let edited = (f["lastEdited"] as? String).flatMap { format.date(from: $0) }.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
            if (out[region]?.edited ?? -1) >= edited { continue }
            let bands = (f["altitudeDanger"] as? [[String: Any]] ?? []).map { b -> Band in
                let r = int(b["rating"]) ?? 0
                return Band(rating: (1...5).contains(r) ? r : 0, from: int(b["altitudeFrom"]), to: int(b["altitudeTo"]), description: b["description"] as? String ?? "")
            }
            let dangers = (f["avalancheDangers"] as? [[String: Any]] ?? []).map { plain($0["description"] as? String ?? "") }.filter { !$0.isEmpty }
            out[region] = Forecast(regionId: region, edited: edited, bands: bands, dangers: dangers, note: plain(f["importantInformation"] as? String ?? ""))
        }
        return out
    }
    /// HTML from the advisory as plain text.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<br\\s*/?>|</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&rsquo;", "’")] { s = s.replacingOccurrences(of: a, with: b) }
        return s.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    /// The band a height falls in (index into Forecast.bands: 0 top, 1 middle, 2 bottom).
    static func bandAt(_ f: Forecast, _ height: Double) -> Int? {
        guard f.bands.count >= 3, let top = f.bands[0].from, let bottom = f.bands[2].from else { return nil }
        return height >= Double(top) ? 0 : height >= Double(bottom) ? 1 : 2
    }
}
