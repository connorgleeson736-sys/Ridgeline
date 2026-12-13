import Foundation

/// Weather kept for offline use (as the Android app's Weather.kt): the forecast for each DOC
/// walk inside a download, saved when it finishes and brought up to date while there is
/// signal; and the wording that says how old a forecast is.
extension Weather {
    /// "Issued Sat 2 pm · checked 5 min ago", or with no signal "Offline copy · issued Sat 2 pm (yesterday)".
    static func issuedNote(_ f: Forecast?) -> String {
        guard let f = f else { return "" }
        let issued = f.issued > 0 ? "issued \(clock(f.issued))" : "saved \(clock(f.checked))"
        if f.offline { return "Offline copy · \(issued) (\(NativeUi.ago(Int64(f.issued > 0 ? f.issued : f.checked))))" }
        return issued.prefix(1).uppercased() + issued.dropFirst() + " · checked \(NativeUi.ago(Int64(f.checked)))"
    }
    /// A download's saved weather: how many walks, and when it was last brought up to date (ms).
    struct RegionWeather { let walks: Int; let updated: Int64 }
    private static var regionInfo: [String: RegionWeather?] = [:]
    private static let regionQueue = DispatchQueue(label: "RazorbackWeatherRegions", qos: .utility)
    private static func regionFile(_ id: String) -> URL? {
        dir?.appendingPathComponent("regions/\(id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)).json")
    }
    private static func readRecord(_ u: URL) -> [String: Any]? {
        (try? Data(contentsOf: u)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
    /// The saved weather for the download [id], or nil (none saved yet).
    static func region(_ id: String) -> RegionWeather? {
        if let hit = regionInfo[id] { return hit }
        let info = regionFile(id).flatMap(readRecord).map { RegionWeather(walks: ($0["walks"] as? NSNumber)?.intValue ?? 0, updated: ($0["updated"] as? NSNumber)?.int64Value ?? 0) }
        regionInfo[id] = .some(info)
        return info
    }
    /// "Weather for 38 walks · updated 2 h ago", or nil.
    static func regionLine(_ id: String) -> String? {
        guard let r = region(id), r.walks > 0 else { return nil }
        return "Weather for \(r.walks) walk\(r.walks == 1 ? "" : "s") · updated \(NativeUi.ago(r.updated))"
    }
    /// The DOC walks inside a download (painted cells, else its rectangle). Blocking.
    private static func walksIn(_ loader: TileLoader, _ meta: OfflineStore.Metadata) -> [[Coordinate]] {
        let b = meta.bounds, cells = meta.cells.flatMap { PaintedArea.decode($0) }
        func inside(_ c: Coordinate) -> Bool {
            if c.longitude < b.west || c.longitude > b.east || c.latitude < b.south || c.latitude > b.north { return false }
            guard let cells = cells else { return true }
            let x = Int((c.longitude + 180) / 360 * Double(PaintedArea.GRID)), y = Int(CameraMath.mercatorY(c.latitude) * Double(PaintedArea.GRID))
            return cells[PaintedArea.key(x, y)] != nil
        }
        return WalkLines.crossing(loader.assets, [b.west, b.south, b.east, b.north], []).compactMap { w in
            let pieces = w.paths.map { $0.filter(inside) }.filter { $0.count >= 2 }
            guard let longest = pieces.max(by: { $0.count < $1.count }) else { return nil }
            return DocTracks.chain(pieces, longest[0])
        }
    }
    private static func record(_ id: String, _ walks: Int, _ points: [[Double]], _ updated: Int64) {
        guard let f = regionFile(id), let d = try? JSONSerialization.data(withJSONObject: ["walks": walks, "updated": updated, "points": points]) else { return }
        write(f, d)
    }
    /// Saves the forecast for each DOC walk inside the download [id], at the heights its
    /// Weather section offers (worked out from the downloaded terrain); the points are kept,
    /// so later updates need no terrain. In the background; [done] on the main thread.
    static func saveRegion(_ loader: TileLoader, _ id: String, _ meta: OfflineStore.Metadata, _ done: @escaping () -> Void = {}) {
        guard regionFile(id) != nil else { return }
        regionQueue.async {
            var points: [[Double]] = [], walks = 0, fetched = 0, failed = 0
            for line in walksIn(loader, meta) {
                if failed >= 3 && fetched == 0 { break } // no signal: try again later
                guard let samples = loader.profileNow(line) else { continue }
                let at = heights(samples); if at.isEmpty { continue }
                walks += 1
                for h in at {
                    points.append([h.p.latitude, h.p.longitude, h.h])
                    if fetchNow(h.p.latitude, h.p.longitude, h.h) != nil { fetched += 1 } else { failed += 1 }
                }
            }
            if fetched == 0 && walks > 0 { return }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            record(id, walks, points, now)
            DispatchQueue.main.async { regionInfo[id] = .some(RegionWeather(walks: walks, updated: now)); done() }
        }
    }
    /// Brings each finished download's weather up to date (older than 3 hours), and saves it
    /// for downloads that have none yet. Needs signal; quietly does nothing without.
    static func refreshRegions(_ loader: TileLoader, _ done: @escaping () -> Void = {}) {
        loader.regions { rows in
            let ready = rows.filter { $0.status == "Ready" && $0.metadata != nil }
            let names = Set(rows.compactMap { regionFile($0.id)?.lastPathComponent })
            regionQueue.async {
                let now = Date().timeIntervalSince1970 * 1000
                for r in ready {
                    guard let f = regionFile(r.id) else { continue }
                    guard let o = readRecord(f) else { DispatchQueue.main.async { saveRegion(loader, r.id, r.metadata!, done) }; continue }
                    if now - ((o["updated"] as? NSNumber)?.doubleValue ?? 0) < 3 * 3_600_000 { continue }
                    let pts = (o["points"] as? [[NSNumber]])?.map { $0.map { $0.doubleValue } }.filter { $0.count == 3 } ?? []
                    var ok = 0
                    for (i, p) in pts.enumerated() {
                        if fetchNow(p[0], p[1], p[2]) != nil { ok += 1 } else if ok == 0 && i >= 2 { break }
                    }
                    if ok == 0 { return }
                    let walks = (o["walks"] as? NSNumber)?.intValue ?? 0, updated = Int64(Date().timeIntervalSince1970 * 1000)
                    record(r.id, walks, pts, updated)
                    DispatchQueue.main.async { regionInfo[r.id] = .some(RegionWeather(walks: walks, updated: updated)); done() }
                }
                // Deleted downloads' records go.
                if let d = dir?.appendingPathComponent("regions") {
                    for name in (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] where !names.contains(name) {
                        try? FileManager.default.removeItem(at: d.appendingPathComponent(name))
                    }
                }
            }
        }
    }
}
