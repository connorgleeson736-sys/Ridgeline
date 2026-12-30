import UIKit

/// The advisory's regions and forecasts, fetched at most every 30 minutes and kept on the
/// phone for the next start (and to show offline, marked with their issue time). (AvalancheUi.kt)
final class AvalancheFeed {
    final class Data {
        let regions: [Avalanche.Region], forecasts: [Int: Avalanche.Forecast], fetched: Int64
        init(_ regions: [Avalanche.Region], _ forecasts: [Int: Avalanche.Forecast], _ fetched: Int64) { self.regions = regions; self.forecasts = forecasts; self.fetched = fetched }
        func regionAt(_ p: Coordinate) -> Avalanche.Region? { regions.first { $0.contains(p) } }
        func forecast(_ r: Avalanche.Region) -> Avalanche.Forecast? { forecasts[r.id] }
        /// Today's rating for a region (0 when none is current).
        func rating(_ r: Avalanche.Region) -> Int { forecasts[r.id].flatMap { $0.current() ? $0.rating : nil } ?? 0 }
    }
    static let shared = AvalancheFeed()
    private(set) var data: Data?
    private var listeners: [() -> Void] = []
    private var loading = false
    private static let REFRESH_MILLIS: Int64 = 30 * 60 * 1000
    private let queue = DispatchQueue(label: "RazorbackAvalanche", qos: .utility)
    func listen(_ l: @escaping () -> Void) { listeners.append(l) }
    private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    private var folder: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("avalanche", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static func modified(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date).map { Int64($0.timeIntervalSince1970 * 1000) }
    }
    /// Loads the cached copy, then fetches when it is older than 30 minutes (main thread).
    func want() {
        if loading { return }
        let now = AvalancheFeed.now()
        if let d = data, now - d.fetched < AvalancheFeed.REFRESH_MILLIS { return }
        loading = true
        let dir = folder, had = data != nil
        queue.async { [weak self] in
            guard let self = self else { return }
            let regionsFile = dir.appendingPathComponent("regions.json"), forecastsFile = dir.appendingPathComponent("forecasts.json")
            var fetchedAt = had ? 0 : (AvalancheFeed.modified(forecastsFile) ?? 0)
            if !had, let r = try? String(contentsOf: regionsFile, encoding: .utf8), let f = try? String(contentsOf: forecastsFile, encoding: .utf8) {
                self.publish(Data(Avalanche.regions(r), Avalanche.forecasts(f), fetchedAt))
            }
            if had || now - fetchedAt >= AvalancheFeed.REFRESH_MILLIS {
                let fresh = (AvalancheFeed.modified(regionsFile)).map { now - $0 < 7 * 86_400_000 } ?? false
                let regions = fresh ? (try? String(contentsOf: regionsFile, encoding: .utf8)) : nil
                self.fetch(Avalanche.REGIONS_URL, skip: regions) { regionsText in
                    guard let regionsText = regionsText else { self.done(); return }
                    if regions == nil { try? regionsText.write(to: regionsFile, atomically: true, encoding: .utf8) }
                    self.fetch(Avalanche.FORECASTS_URL, skip: nil) { forecastsText in
                        guard let f = forecastsText else { self.done(); return }
                        try? f.write(to: forecastsFile, atomically: true, encoding: .utf8)
                        fetchedAt = AvalancheFeed.now()
                        self.publish(Data(Avalanche.regions(regionsText), Avalanche.forecasts(f), fetchedAt))
                        self.done()
                    }
                }
            } else { self.done() }
        }
    }
    private func done() { DispatchQueue.main.async { self.loading = false } }
    private func publish(_ d: Data) { DispatchQueue.main.async { self.data = d; for l in self.listeners { l() } } }
    private func fetch(_ url: String, skip: String?, _ done: @escaping (String?) -> Void) {
        if let s = skip { done(s); return }
        guard let u = URL(string: url) else { done(nil); return }
        var request = URLRequest(url: u, timeoutInterval: 20); request.setValue("application/json", forHTTPHeaderField: "Accept")
        let queue = self.queue
        URLSession.shared.dataTask(with: request) { body, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let text = ok ? body.flatMap { $0.count < 4 * 1024 * 1024 ? String(data: $0, encoding: .utf8) : nil } : nil
            queue.async { done(text) }
        }.resume()
    }
    static func issued(_ f: Avalanche.Forecast) -> String {
        let format = DateFormatter(); format.dateFormat = "d MMM HH:mm"
        return "Issued " + format.string(from: Date(timeIntervalSince1970: Double(f.edited) / 1000))
    }
    static func open(_ url: String) { if let u = URL(string: url) { UIApplication.shared.open(u) } }
    static func dot(_ rating: Int, _ size: CGFloat) -> UIView {
        let v = UIView(); v.backgroundColor = NativeUi.argb(Avalanche.colour(rating)); v.layer.cornerRadius = size / 2
        v.layer.borderWidth = 1; v.layer.borderColor = UIColor(white: 0, alpha: 0.35).cgColor
        v.widthAnchor.constraint(equalToConstant: size).isActive = true; v.heightAnchor.constraint(equalToConstant: size).isActive = true
        return v
    }
    static func link(_ text: String, _ url: String) -> UIButton {
        let b = ActionButton(type: .custom); b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.font(12.5); b.setTitleColor(NativeUi.link, for: .normal)
        b.contentHorizontalAlignment = .leading; b.action = { AvalancheFeed.open(url) }
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return b
    }
}

/// On a track's or route's summary: today's avalanche danger, shown by the track sheet as one
/// folded row of its alerts box (TrackSheet+TeAraroa alerts).
final class AvalancheNotice {
    /// What the row shows: its title and small type, then (opened) the text and the advisory.
    struct Info: Equatable { let title: String, meta: String, body: String, danger: String?, issued: String, page: String }
    /// Metres below a rated band that still count as close to it.
    static let NEAR = 150.0
    private var line: [Coordinate] = [], highest: Double?
    private(set) var info: Info?
    /// Whether a warning is showing; [onChange] when that or its text changes.
    var shown: Bool { info != nil }
    /// Today's danger rating shown (0: none); 3 and up is a major alert (red, as on the website).
    private(set) var rating = 0
    var onChange: () -> Void = {}
    init() { AvalancheFeed.shared.listen { [weak self] in self?.show() } }
    func update(_ points: [Coordinate], _ high: Double?) {
        line = points; highest = high
        if points.count >= 2 { AvalancheFeed.shared.want() }
        show()
    }
    private func set(_ next: Info?, _ r: Int) {
        let changed = next != info
        info = next; rating = r
        if changed { onChange() }
    }
    /// Today's danger where the line enters a rated region and climbs to within NEAR metres
    /// of a rated elevation band (a valley walk under a rated alpine band shows nothing).
    private func show() {
        // The route's height is needed to judge the bands: nothing until its profile is in.
        guard let data = AvalancheFeed.shared.data, line.count >= 2, let high = highest else { set(nil, 0); return }
        let step = max(1, line.count / 400)
        var seen = Set<Int>(), hits: [Avalanche.Region] = []
        for (i, p) in line.enumerated() where i % step == 0 || i == line.count - 1 { if let r = data.regionAt(p), seen.insert(r.id).inserted { hits.append(r) } }
        // Per region: the highest rating among the bands the route comes near (band 0 is the
        // highest; the route is near every band from the one at its top plus NEAR down).
        var best: (Avalanche.Region, Avalanche.Forecast, Int)?
        for r in hits {
            guard let f = data.forecast(r), f.current(), f.rating > 0 else { continue }
            let from = Avalanche.bandAt(f, high + AvalancheNotice.NEAR) ?? 0
            guard let top = f.bands.indices.filter({ $0 >= from && f.bands[$0].rating > 0 }).max(by: { f.bands[$0].rating < f.bands[$1].rating }) else { continue }
            if best == nil || f.bands[top].rating > best!.1.bands[best!.2].rating { best = (r, f, top) }
        }
        guard case let (region, f, band)? = best else { set(nil, 0); return }
        let r = f.bands[band].rating
        let inside = Avalanche.bandAt(f, high).map { $0 <= band } ?? true
        let body = "This route reaches \(FieldGeo.height(high))" + (inside ? ", in the rated band." : ", close to the rated band.")
        set(Info(title: "Avalanche danger: \(r) \(Avalanche.name(r))", meta: "\(region.title) · \(f.bands[band].label(band))", body: body,
                 danger: f.dangers.first.map { $0.components(separatedBy: "\n").first ?? $0 }, issued: AvalancheFeed.issued(f), page: region.page), r)
    }
}
