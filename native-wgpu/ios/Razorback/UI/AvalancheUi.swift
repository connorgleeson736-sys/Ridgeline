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

/// Avalanche layer on the map: the regions tinted by today's danger (MapLayers), a chip for
/// the region at the map's centre, and its altitude bands when the chip is tapped.
final class AvalancheUi {
    private unowned let terrain: TerrainView
    private let chip = ActionButton(type: .custom)
    private let chipDot = UIView(), chipLabel = UILabel()
    private let card = NativeUi.column()
    private let cardBox = UIView()
    private let holder = NativeUi.column(spacing: 6)
    private var region: Avalanche.Region?
    private var shownRatings: [Int]?
    /// While another bar is open the chip stays out of the way.
    var suppressed = false { didSet { refresh() } }
    /// One row lower while the recording chip is under Locate.
    var lowered = false { didSet { top?.constant = lowered ? 162 : 112 } }
    private var top: NSLayoutConstraint?
    init(_ mapHost: UIView, _ terrain: TerrainView) {
        self.terrain = terrain
        chip.backgroundColor = NativeUi.glass; chip.layer.cornerRadius = 16; chip.elevate(3)
        chipDot.layer.cornerRadius = 5; chipDot.layer.borderWidth = 1; chipDot.layer.borderColor = UIColor(white: 0, alpha: 0.35).cgColor; chipDot.isUserInteractionEnabled = false
        chipLabel.font = NativeUi.font(12.5, bold: true); chipLabel.textColor = NativeUi.ink; chipLabel.lineBreakMode = .byTruncatingTail; chipLabel.isUserInteractionEnabled = false
        let row = NativeUi.row(spacing: 7); row.isUserInteractionEnabled = false
        chipDot.widthAnchor.constraint(equalToConstant: 10).isActive = true; chipDot.heightAnchor.constraint(equalToConstant: 10).isActive = true
        row.addArrangedSubview(chipDot); row.addArrangedSubview(chipLabel)
        chip.pin(row, top: 6, leading: 10, bottom: 6, trailing: 12)
        chip.isHidden = true
        chip.action = { [weak self] in guard let self = self else { return }; if self.cardBox.isHidden { self.fillCard(); self.cardBox.isHidden = false } else { self.cardBox.isHidden = true } }
        cardBox.backgroundColor = NativeUi.paper; cardBox.layer.cornerRadius = 14; cardBox.layer.borderWidth = 1; cardBox.layer.borderColor = NativeUi.line.cgColor; cardBox.elevate(6)
        cardBox.pin(card, top: 10, leading: 14, bottom: 12, trailing: 14); cardBox.isHidden = true
        holder.alignment = .center
        holder.addArrangedSubview(chip); holder.addArrangedSubview(cardBox)
        cardBox.widthAnchor.constraint(equalTo: holder.widthAnchor).isActive = true
        mapHost.pin(holder, top: 112, leading: 64, trailing: 54)
        top = mapHost.constraints.first { $0.firstItem === holder && $0.firstAttribute == .top }
        AvalancheFeed.shared.listen { [weak self] in self?.refresh() }
        refresh()
    }
    func refresh() {
        let on = terrain.loader.mapSettings.state.avalanche
        if on { AvalancheFeed.shared.want() }
        let data = AvalancheFeed.shared.data
        let ratings = on ? data.map { d in d.regions.map { d.rating($0) } } ?? [] : []
        if ratings != shownRatings {
            shownRatings = ratings
            terrain.layers?.avalancheRegions = on ? data.map { d in d.regions.map { ($0.area, Avalanche.colour(d.rating($0))) } } ?? [] : []
        }
        let centre = Coordinate(terrain.pose.longitude, terrain.pose.latitude)
        guard on, !suppressed, let d = data, let r = d.regionAt(centre) else { chip.isHidden = true; cardBox.isHidden = true; region = nil; return }
        let rating = d.rating(r)
        if region?.id != r.id { cardBox.isHidden = true }
        region = r
        chipDot.backgroundColor = NativeUi.argb(Avalanche.colour(rating))
        let text = "\(r.title) · \(rating > 0 ? Avalanche.name(rating) : "No current forecast")"
        if chipLabel.text != text { chipLabel.text = text; chip.accessibilityLabel = "Avalanche advisory: \(text). Tap for altitude bands." }
        chip.isHidden = false
        if !cardBox.isHidden { fillCard() }
    }
    private func fillCard() {
        guard let r = region else { return }
        let f = AvalancheFeed.shared.data?.forecast(r)
        card.arrangedSubviews.forEach { $0.removeFromSuperview() }
        card.addArrangedSubview(NativeUi.text("AVALANCHE ADVISORY · \(r.title.uppercased())", 10.5, color: NativeUi.muted))
        if let f = f, f.current() {
            for (i, b) in f.bands.enumerated() {
                let row = NativeUi.row(spacing: 6)
                let label = NativeUi.text(b.label(i), 13.5); label.setContentHuggingPriority(.defaultLow, for: .horizontal)
                row.addArrangedSubview(label)
                if b.rating > 0 { row.addArrangedSubview(AvalancheFeed.dot(b.rating, 11)) }
                let value = NativeUi.text(b.rating > 0 ? "\(b.rating) \(Avalanche.name(b.rating))" : b.description.lowercased().contains("snow") ? "No snow" : "No rating", 13.5, color: b.rating > 0 ? NativeUi.ink : NativeUi.muted)
                value.widthAnchor.constraint(equalToConstant: 128).isActive = true
                row.addArrangedSubview(value)
                let wrap = UIView(); wrap.pin(row, top: 5, leading: 0, bottom: 1, trailing: 0); card.addArrangedSubview(wrap)
            }
            if let d = f.dangers.first {
                let l = NativeUi.text(d.components(separatedBy: "\n").first ?? d, 12.5, color: NativeUi.muted); l.numberOfLines = 3
                let wrap = UIView(); wrap.pin(l, top: 6, leading: 0, bottom: 0, trailing: 0); card.addArrangedSubview(wrap)
            }
        } else {
            let l = NativeUi.text("No forecast is current for this region. Forecasts are issued in the snow season.", 13)
            let wrap = UIView(); wrap.pin(l, top: 6, leading: 0, bottom: 2, trailing: 0); card.addArrangedSubview(wrap)
        }
        let link = AvalancheFeed.link((f.map { AvalancheFeed.issued($0) + " · " } ?? "") + "avalanche.net.nz ›", r.page)
        let wrap = UIView(); wrap.pin(link, top: 4, leading: 0, bottom: 0, trailing: 0); card.addArrangedSubview(wrap)
    }
}

/// On a track's or route's summary: today's danger where the line enters a rated region,
/// and whether it reaches the band rated. Hidden when no region on the line is rated.
final class AvalancheNotice {
    /// The notice with [top] and [bottom] space around it; hidden (taking no space) when none.
    let view = UIView()
    private let box = UIView()
    private let column = NativeUi.column()
    private var line: [Coordinate] = [], highest: Double?
    /// Whether a warning is showing; [onChange] when that or its text changes.
    private(set) var shown = false
    var onChange: () -> Void = {}
    private func hideNotice() { view.isHidden = true; if shown { shown = false; onChange() } }
    init(top: CGFloat = 6, bottom: CGFloat = 0) {
        box.layer.cornerRadius = 12; view.isHidden = true
        view.pin(box, top: top, leading: 0, bottom: bottom, trailing: 0)
        box.pin(column, top: 10, leading: 12, bottom: 10, trailing: 12)
        AvalancheFeed.shared.listen { [weak self] in self?.show() }
    }
    func update(_ points: [Coordinate], _ high: Double?) {
        line = points; highest = high
        if points.count >= 2 { AvalancheFeed.shared.want() }
        show()
    }
    private func show() {
        guard let data = AvalancheFeed.shared.data, !line.isEmpty else { hideNotice(); return }
        let step = max(1, line.count / 400)
        var seen = Set<Int>(), hits: [Avalanche.Region] = []
        for (i, p) in line.enumerated() where i % step == 0 || i == line.count - 1 { if let r = data.regionAt(p), seen.insert(r.id).inserted { hits.append(r) } }
        let rated = hits.compactMap { r -> (Avalanche.Region, Avalanche.Forecast)? in data.forecast(r).flatMap { $0.current() && $0.rating > 0 ? (r, $0) : nil } }.max { $0.1.rating < $1.1.rating }
        guard let pair = rated else { hideNotice(); return }
        let (region, f) = pair
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let tint = NativeUi.argb(Avalanche.colour(f.rating))
        box.backgroundColor = tint.withAlphaComponent(0.15)
        let head = NativeUi.row(spacing: 8)
        head.addArrangedSubview(AvalancheFeed.dot(f.rating, 12))
        head.addArrangedSubview(NativeUi.text("Avalanche danger: \(f.rating) \(Avalanche.name(f.rating))", 14, bold: true))
        column.addArrangedSubview(head)
        let top = f.bands.firstIndex { $0.rating == f.rating }
        let whereText = top.map { " · " + f.bands[$0].label($0) } ?? ""
        let reach = highest.map { " This route reaches \(FieldGeo.height($0))." } ?? ""
        let band = highest.flatMap { Avalanche.bandAt(f, $0) }
        let within = band != nil && top != nil && band! <= top! ? " It enters the rated band." : ""
        let body = NativeUi.text("\(region.title)\(whereText).\(reach)\(within)", 13)
        let bodyWrap = UIView(); bodyWrap.pin(body, top: 6, leading: 0, bottom: 0, trailing: 0); column.addArrangedSubview(bodyWrap)
        if let d = f.dangers.first {
            let l = NativeUi.text(d.components(separatedBy: "\n").first ?? d, 12.5, color: NativeUi.muted); l.numberOfLines = 2
            let wrap = UIView(); wrap.pin(l, top: 3, leading: 0, bottom: 0, trailing: 0); column.addArrangedSubview(wrap)
        }
        let link = AvalancheFeed.link("\(AvalancheFeed.issued(f)) · Full advisory ›", region.page)
        let wrap = UIView(); wrap.pin(link, top: 4, leading: 0, bottom: 0, trailing: 0); column.addArrangedSubview(wrap)
        view.isHidden = false; shown = true; onChange()
    }
}
