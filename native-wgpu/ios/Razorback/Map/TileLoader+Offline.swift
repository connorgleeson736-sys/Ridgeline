import Foundation

/// Offline regions (TileLoader.kt's download half): estimates, saved regions, the
/// download itself (imagery, NZ Topo and overlays, elevation, a walker's extras) and
/// what is stored on this device (CacheCoverage).
extension TileLoader {
    /// Image tiles in one painted download (about 1 GB of aerial imagery).
    static let MAX_PAINTED_TILES = 60_000
    /// DOC walks saved with one download (their details, lines, pages and alerts).
    static let MAX_REGION_WALKS = 200
    /// DOC walks whose files are fetched together.
    static let WALK_BATCH = 8
    /// Whether a DOC walk's line runs through the area: a painted cell (or one beside it) or,
    /// with no painting, the region's bounds; sampled every ~150 m along the line.
    static func walkInArea(_ w: DocTracks.WalkLine, _ b: GeoBounds, _ cells: [Int: Int]?) -> Bool {
        let grid = Double(PaintedArea.GRID)
        func inside(_ lon: Double, _ lat: Double) -> Bool {
            guard let cells = cells else { return lon >= b.west && lon <= b.east && lat >= b.south && lat <= b.north }
            let x = Int(floor((lon + 180) / 360 * grid)), y = Int(floor(CameraMath.mercatorY(lat) * grid))
            for dy in -1...1 { for dx in -1...1 where cells[PaintedArea.key(x + dx, y + dy)] != nil { return true } }
            return false
        }
        for path in w.paths { for i in path.indices {
            let a = path[i], c = i + 1 < path.count ? path[i + 1] : a
            let metres = hypot((c.longitude - a.longitude) * cos(a.latitude * .pi / 180), c.latitude - a.latitude) * 111_320
            let n = max(1, Int(ceil(metres / 150)))
            for k in 0..<n {
                let t = Double(k) / Double(n)
                if inside(a.longitude + (c.longitude - a.longitude) * t, a.latitude + (c.latitude - a.latitude) * t) { return true }
            }
        } }
        return false
    }
    /// Image tiles in one region.
    static let MAX_REGION_TILES = 60_000
    /// The finest tiles a painted area of [bases] takes: NZ Topo alone has no zoom 18.
    static func finestOf(_ bases: [MapSettings.Base]) -> Int { bases.contains { $0 != .TOPO } ? PaintedArea.MAX_DETAIL_ZOOM : TOPO_MAX_ZOOM }
    /// Typical file sizes in KB, from LINZ tiles over five tramping areas (zooms 15 to 18).
    private static let AERIAL_KB = 18.0, ELEVATION_KB = 66.0
    static let KEEP_BATCH = 48
    /// A walker's extras ask for "\(STEP)3/12" to report their progress (nothing is fetched).
    static let STEP = "razorback-step:"
    /// The thread-dictionary key of a region download's batch (its thread only).
    static let REGION = "RazorbackRegion"

    /// Files downloaded on a region's thread, kept in one transaction per [KEEP_BATCH].
    final class RegionBatch {
        let region: String
        private unowned let store: OfflineStore
        private var rows: [(String, Data)] = []
        /// Bodies fetched for this region and not yet written (the prefetch's, for the tile's own steps).
        private var pending: [String: Data] = [:]
        /// Stored files joining this region without being written again.
        private var joined: [String] = []
        private let lock = NSLock()
        private var unwritten = false
        /// Files could not be written: the phone's storage is full.
        var full: Bool { lock.lock(); defer { lock.unlock() }; return unwritten }
        init(_ region: String, _ store: OfflineStore) { self.region = region; self.store = store }
        /// From the download thread and its prefetch thread.
        func add(_ url: String, _ body: Data) {
            lock.lock()
            if pending[url] != nil { lock.unlock(); return }
            rows.append((url, body)); pending[url] = body; let full = rows.count >= TileLoader.KEEP_BATCH
            lock.unlock()
            if full { flush() }
        }
        /// A body this region fetched and has not written yet.
        func fetched(_ url: String) -> Data? { lock.lock(); defer { lock.unlock() }; return pending[url] }
        /// A file the phone already has (an edit, a resume, an area another region holds): it joins this region.
        func join(_ url: String) {
            lock.lock(); joined.append(url); let full = joined.count >= TileLoader.KEEP_BATCH * 8; lock.unlock()
            if full { flush() }
        }
        func flush() {
            lock.lock(); let out = rows, keys = joined; rows.removeAll(); joined.removeAll(); lock.unlock()
            store.join(region, store.keysOf(keys))
            if !store.keepAll(region, out) { lock.lock(); unwritten = true; lock.unlock() }
            // Written: read from the store from now on.
            lock.lock(); for (url, _) in out { pending[url] = nil }; lock.unlock()
        }
    }
    /// Map tiles that could not be had, tried twice.
    struct MissingTiles: Error { let count: Int }
    struct StorageFull: Error {}
    struct DownloadError: Error, CustomStringConvertible { let description: String }
    /// Files and size of a region download (typical tile sizes: an estimate).
    struct RegionEstimate { let images: Int; let files: Int; let mib: Double }

    private func regionTiles(_ b: GeoBounds, _ maxZoom: Int) throws -> [TileId] {
        guard maxZoom >= 8 && maxZoom <= 19 && b.inNewZealand else { throw DownloadError(description: "Choose a valid New Zealand region.") }
        var result: [TileId] = []
        for z in 0...maxZoom {
            let n = 1 << z
            func x(_ v: Double) -> Int { Int(floor((v + 180) / 360 * Double(n))).coerceIn(0, n - 1) }
            func y(_ v: Double) -> Int { Int(floor((1 - asinh(tan(v * .pi / 180)) / .pi) / 2 * Double(n))).coerceIn(0, n - 1) }
            let x0 = x(b.west), x1 = x(b.east), y0 = y(b.north), y1 = y(b.south)
            if result.count + (x1 - x0 + 1) * (y1 - y0 + 1) > TileLoader.MAX_REGION_TILES {
                throw DownloadError(description: "Too large: choose a smaller area or lower detail (60,000 image tiles per region).")
            }
            for yy in y0...y1 { for xx in x0...x1 { result.append(TileId(z, xx, yy)) } }
        }
        return result
    }
    func regionEstimate(_ b: GeoBounds, _ maxZoom: Int, _ base: MapSettings.Base, _ includeTopo: Bool) throws -> RegionEstimate {
        estimate(try regionTiles(b, base == .TOPO ? min(maxZoom, TOPO_MAX_ZOOM) : maxZoom), base, includeTopo)
    }
    /// A region of several maps: [bases] (imagery and/or NZ Topo); [labels]: names, tracks and huts over the imagery.
    func regionEstimate(_ b: GeoBounds, _ maxZoom: Int, _ bases: [MapSettings.Base], _ labels: Bool) throws -> RegionEstimate {
        if !bases.contains(where: { $0 != .TOPO }) { return try regionEstimate(b, maxZoom, .TOPO, false) }
        return estimate(try regionTiles(b, maxZoom), bases, labels)
    }
    /// The estimate of several maps over an explicit tile list (a region's, or a painted area's).
    func estimate(_ tiles: [TileId], _ bases: [MapSettings.Base], _ labels: Bool) -> RegionEstimate {
        let imagery = bases.filter { $0 != .TOPO }
        if imagery.isEmpty { return estimate(tiles, .TOPO, false) }
        let vectors = labels ? tiles.filter { $0.z >= 7 && $0.z <= 15 }.count : 0
        let topo = bases.contains(.TOPO) ? tiles.filter { $0.z <= TOPO_MAX_ZOOM }.count : 0
        let dem = TileLoader.demCount(tiles)
        let kb = imagery.reduce(0.0) { $0 + ($1 == .SATELLITE ? 28 : TileLoader.AERIAL_KB) }
        return RegionEstimate(images: tiles.count * imagery.count, files: tiles.count * imagery.count + vectors + topo + dem,
                              mib: (Double(tiles.count) * kb + Double(vectors) * 18 + Double(topo) * 22 + Double(dem) * TileLoader.ELEVATION_KB) / 1024 * TileLoader.sizeFactor)
    }
    /// The estimate for an explicit tile list, of one map.
    func estimate(_ tiles: [TileId], _ base: MapSettings.Base, _ includeTopo: Bool) -> RegionEstimate {
        let e = rawEstimate(tiles, base, includeTopo)
        return RegionEstimate(images: e.images, files: e.files, mib: e.mib * TileLoader.sizeFactor)
    }
    /// Elevation as the download takes it: the 3 × 3 tiles around each map tile, each once.
    static func demCount(_ tiles: [TileId]) -> Int {
        var seen = Set<TileId>()
        for t in tiles {
            let dz = min(t.z, PaintedArea.ELEVATION_ZOOM), f = 1 << (t.z - dz), n = 1 << dz
            for dy in -1...1 { for dx in -1...1 { seen.insert(TileId(dz, ((t.x / f + dx) % n + n) % n, min(max(t.y / f + dy, 0), n - 1))) } }
        }
        return seen.count
    }
    /// Real downloads against the typical sizes: the user's finished regions (one map each) over
    /// what [rawEstimate] says for them, so estimates match what downloads come to.
    static var sizeFactor = 1.0
    private func calibrate(_ rows: [OfflineStore.Region]) {
        var estimated = 0.0, actual = 0.0
        for r in rows.filter({ $0.status == "Ready" && $0.bytes > 0 }).prefix(12) {
            guard let m = r.metadata, m.also.isEmpty, (m.cells?.count ?? 0) <= 400_000 else { continue }
            let base = MapSettings.Base(rawValue: m.basemap) ?? .LINZ
            let tiles: [TileId]
            if let c = m.cells.flatMap({ PaintedArea.decode($0) }) { tiles = PaintedArea.tilesOf(c, TileLoader.finestOf([base])) }
            else { guard let t = try? regionTiles(m.bounds, base == .TOPO ? min(m.zoom, TOPO_MAX_ZOOM) : m.zoom) else { continue }; tiles = t }
            if tiles.isEmpty || tiles.count > TileLoader.MAX_PAINTED_TILES { continue }
            estimated += rawEstimate(tiles, base, m.topo ?? m.overlays).mib; actual += Double(r.bytes) / 1048576
        }
        if estimated >= 5 { let f = min(max(actual / estimated, 0.5), 8.0); DispatchQueue.main.async { TileLoader.sizeFactor = f } }
    }
    /// The size from typical file sizes, before [sizeFactor].
    private func rawEstimate(_ tiles: [TileId], _ base: MapSettings.Base, _ includeTopo: Bool) -> RegionEstimate {
        let overlays = base != .TOPO && includeTopo
        let vectors = overlays ? tiles.filter { $0.z >= 7 && $0.z <= 15 }.count : 0
        let topo = overlays ? tiles.filter { $0.z <= TOPO_MAX_ZOOM }.count : 0
        let dem = base != .TOPO ? TileLoader.demCount(tiles) : 0
        let imageKb = base == .LINZ ? TileLoader.AERIAL_KB : base == .SATELLITE ? 28.0 : 22.0
        return RegionEstimate(images: tiles.count, files: tiles.count + vectors + topo + dem, mib: (Double(tiles.count) * imageKb + Double(vectors) * 18 + Double(topo) * 22 + Double(dem) * TileLoader.ELEVATION_KB) / 1024)
    }

    // ---- Saved regions (callbacks on the main thread) ----
    func regions(_ callback: @escaping ([OfflineStore.Region]) -> Void) {
        offlineQueries.async { let rows = self.offline.regions(); self.calibrate(rows)
            DispatchQueue.main.async {
                let left = rows.filter { !self.goneRegions.contains($0.id) }
                self.knownRegions = left; callback(left)
            }
        }
    }
    func renameRegion(_ id: String, _ name: String, _ callback: @escaping () -> Void) {
        offlineQueries.async { self.offline.rename(id, name); DispatchQueue.main.async { callback() } }
    }
    /// Deletes a region: gone from [regions] and [knownRegions] at once, whatever is downloading;
    /// its files are erased after, behind any download. Main thread.
    func removeRegion(_ id: String, _ callback: @escaping () -> Void) {
        goneRegions.insert(id); knownRegions?.removeAll { $0.id == id }
        // Not on offlineQueries: that would wait for the list's size sums.
        DispatchQueue.global(qos: .userInitiated).async {
            self.offline.delete(id); self.refreshSavedDetail()
            DispatchQueue.main.async { callback() }
            self.sweepRegions()
        }
    }
    func sweepRegions() { downloadQueue.async { [weak self] in self?.offline.sweep() } }
    func cancelDownload() { downloadState.cancel() }

    /// Downloads a region ([painted]: exactly its cells, each to its own detail).
    /// [base]: the imagery; [includeTopo]: NZ Topo and the mapped overlays too; [resume]:
    /// continue that region in place; [extra]: first, with a fetch that keeps what it
    /// gets (nil when not to be had), a walker's huts and pages; [profiles]: lines whose
    /// elevation profiles must work offline. [progress] and [done] run on the main thread.
    func downloadRegion(_ name: String, _ bounds: GeoBounds, _ maxZoom: Int, base: MapSettings.Base, includeTopo: Bool = true, resume: String? = nil,
                        painted: [Int: Int]? = nil, extra: (((String) -> Data?) -> Void)? = nil, profiles: [[Coordinate]] = [],
                        replaces: String? = nil,
                        also: [MapSettings.Base] = [], labels: Bool? = nil, line: Set<Int>? = nil,
                        progress: @escaping (String) -> Void, done: @escaping () -> Void) throws {
        var display = settings; display.base = base
        let detail = base == .TOPO ? min(maxZoom, TOPO_MAX_ZOOM) : maxZoom
        let tiles: [TileId]
        if let p = painted {
            tiles = PaintedArea.tilesOf(p, TileLoader.finestOf([base] + also))
            if tiles.count > TileLoader.MAX_PAINTED_TILES { throw DownloadError(description: "Too large: paint a smaller area or lower the detail.") }
        } else { tiles = try regionTiles(bounds, detail) }
        let encoded = painted.map { PaintedArea.encode($0) }
        let overlays = base != .TOPO && (labels ?? includeTopo)
        let topoRaster = base != .TOPO && includeTopo
        let alsoBases = also.filter { $0 != base && $0 != .TOPO }
        let shown = display, scale = density
        func topoUrl(_ id: TileId) -> String { linz(TopoLayers.layer(id.z, shown.topoSwitch, scale), id, "webp").absoluteString }
        let downloadImagery = NativeImagery(assets, fetch: { [unowned self] url in
            let (data, status) = try self.fetch(URL(string: url)!)
            guard (200...299).contains(status) else { throw HttpError(status: status) }
            return data
        }, linz: { [unowned self] z, x, y in self.linz("aerial", TileId(z, x, y), "webp").absoluteString }, settings: { shown }, overviewBase: overviewBase, density: density)
        let extras = alsoBases.map { b -> NativeImagery in
            var more = display; more.base = b; let s = more
            return NativeImagery(assets, fetch: { [unowned self] url in
                let (data, status) = try self.fetch(URL(string: url)!)
                guard (200...299).contains(status) else { throw HttpError(status: status) }
                return data
            }, linz: { [unowned self] z, x, y in self.linz("aerial", TileId(z, x, y), "webp").absoluteString }, settings: { s }, overviewBase: overviewBase, density: density)
        }
        let state = downloadState
        // Mobile data: a large download asks first, and may wait for Wi-Fi (also when Wi-Fi drops part way).
        let answer = MeteredAnswer(lastChoice.flatMap { Date().timeIntervalSince($0.at) < 60 ? $0.choice : nil })
        let whole = estimate(tiles, base, includeTopo).mib * Double(1 + extras.count)
        // Resuming: about what is still to come, from how far it got ("Partial · 41%").
        let before = resume.flatMap { id in offline.regions().first { $0.id == id }?.status }
        let had = before.flatMap { s in s.range(of: "\\d+(?=%)", options: .regularExpression).flatMap { Double(s[$0]) } } ?? 0
        state.start()
        downloadRegionId = resume
        // Kept going, with its progress on the Lock Screen, when the phone is locked or the app left.
        DownloadKeeper.begin(TileLoader.stripUnsaved(name))
        downloadQueue.async { [weak self] in
            guard let self = self else { return }
            let region = resume.map { self.offline.reopen($0) } ?? self.offline.begin(name, OfflineStore.Metadata(bounds: bounds, zoom: detail, basemap: base.rawValue, overlays: labels != nil ? overlays : includeTopo, cells: encoded,
                                                                                                                                   also: alsoBases.map { $0.rawValue }, topo: labels != nil ? topoRaster : nil, saved: TileLoader.millis(),
                                                                                                                                   line: line.flatMap { l in l.isEmpty ? nil : PaintedArea.encode(Dictionary(uniqueKeysWithValues: l.map { ($0, 0) })) }, replaces: replaces))
            DispatchQueue.main.async { self.downloadRegionId = region }
            self.refreshSavedDetail()
            let batch = RegionBatch(region, self.offline)
            Thread.current.threadDictionary[TileLoader.REGION] = batch
            var demDone = Set<TileId>()
            func active() throws {
                if state.cancelled { throw DownloadError(description: "Download cancelled") }
                if batch.full { throw StorageFull() }
            }
            func get(_ url: String) throws -> Data {
                try active()
                let (data, status) = try self.fetch(URL(string: url)!)
                guard (200...299).contains(status) else { throw HttpError(status: status) }
                return data
            }
            func dem(_ id: TileId) throws {
                if !demDone.insert(id).inserted { return }
                try active()
                var pixels: [Float]?
                do { pixels = try self.demPixelsOf(try get(self.linz("elevation", id, "png").absoluteString)) }
                catch let e as HttpError where e.status == 404 && id.z > 0 { pixels = nil }
                catch { demDone.remove(id); throw error }
                if (pixels == nil || pixels!.contains { !$0.isFinite }) && id.z > 0 { try dem(TileId(id.z - 1, id.x / 2, id.y / 2)) }
            }
            var stageText = ""
            func say(_ text: String, _ note: String, _ fraction: Double?) { DispatchQueue.main.async { progress(text); DownloadKeeper.progress(note, fraction) } }
            // Each stage counts up in the bar: "Huts and pages · 3 / 12", "DOC tracks · 40 / 140", "Map · 1,240 / 5,600".
            func stage(_ name: String, _ done: Int, _ total: Int) {
                stageText = "\(name) · \(TileLoader.grouped(done)) / \(TileLoader.grouped(max(total, 1)))"
                let f = name == "Map" ? Double(done) / Double(max(total, 1)) : nil
                say(stageText, f.map { "\(Int($0 * 100))%" } ?? name, f)
            }
            func gate(_ left: Double) throws {
                if !DataSaver.holds(metered: self.metered, choice: answer.choice, leftMib: left) { return }
                if answer.ask() {
                    DispatchQueue.main.async { if let ask = self.onMeteredDownload { ask(Int(left.rounded())) { answer.choice = $0 } } else { answer.choice = .wifi } }
                }
                say(stageText.isEmpty ? "Waiting for Wi-Fi" : "\(stageText) · Waiting for Wi-Fi", "Waiting for Wi-Fi", nil)
                while DataSaver.holds(metered: self.metered, choice: answer.choice, leftMib: left) { try active(); Thread.sleep(forTimeInterval: 0.3) }
            }
            /// [work], tried again while its failure may pass (no signal, a busy server): the
            /// download waits rather than ends. [again] runs before each new try.
            func patient<T>(_ most: Int = 100, again: () -> Void = {}, _ work: () throws -> T) throws -> T {
                var tries = 0
                while true {
                    do { return try work() } catch {
                        try active()
                        let status = (error as? HttpError)?.status
                        guard tries < most, let wait = DownloadRetry.wait(status: status, network: (error as NSError).domain == NSURLErrorDomain, tries) else { throw error }
                        tries += 1
                        let why = status != nil ? "Map server busy, trying again" : "Waiting for a connection"
                        if tries > 1 || wait > 4 { say(stageText.isEmpty ? why : "\(stageText) · \(why)", why, nil) }
                        let until = Date().addingTimeInterval(wait)
                        while Date() < until { try active(); Thread.sleep(forTimeInterval: 0.25) }
                        again()
                    }
                }
            }
            var savedPercent = -1
            var status = "Ready", full = false
            let prefetchQueue = OperationQueue(); prefetchQueue.name = "RazorbackRegionPrefetch"; prefetchQueue.qualityOfService = .utility
            prefetchQueue.maxConcurrentOperationCount = DownloadLimits.REGION_DOC
            let prefetching = DispatchGroup()
            /// [job] beside the others, its files kept in this region; [group] left once it is done or dropped.
            func aside(_ group: DispatchGroup, _ job: @escaping () -> Void) {
                group.enter(); prefetching.enter()
                let op = BlockOperation {
                    Thread.current.threadDictionary[TileLoader.REGION] = batch
                    job()
                    Thread.current.threadDictionary[TileLoader.REGION] = nil
                }
                op.completionBlock = { group.leave(); prefetching.leave() }
                prefetchQueue.addOperation(op)
            }
            do {
                if resume == nil { try gate(whole) }
                // The walker's extras first (small): usable offline even if the map stops part way.
                if let extra = extra {
                    stage("Huts and pages", 0, 1)
                    var stop: Error?
                    extra { url in
                        if stop != nil { return nil }
                        // The walker's extras report each step by asking for STEP (nothing is fetched): "step:3/12".
                        if url.hasPrefix(TileLoader.STEP) {
                            let parts = url.dropFirst(TileLoader.STEP.count).split(separator: "/").map { Int($0) ?? 0 }
                            if parts.count == 2 { stage("Huts and pages", parts[0], parts[1]) }
                            return nil
                        }
                        do { return try patient(3) { try get(url) } } catch { if state.cancelled || error is StorageFull { stop = error }; return nil }
                    }
                    if let s = stop { throw s }
                }
                // DOC's walks in the area: their lines, the walk list, and each walk's details,
                // line, page and alerts, so a tapped track opens with its profile offline.
                // Only walks whose line runs through the area itself (DOC's data squares are about
                // 30 x 40 km, so every walk touching them was saved before, up to 200, often most
                // of them outside the area); their files are fetched eight walks at a time.
                stage("DOC tracks", 0, 1)
                func keep(_ url: String) throws -> Data? { do { return try patient(3) { try get(url) } } catch { try active(); return nil } }
                let infos = try keep(DocWalks.listUrl()).map { DocWalks.parseList(String(decoding: $0, as: UTF8.self)) } ?? [:]
                var guids: [String] = [], seenGuid = Set<String>()
                let dataTiles = DocWalks.dataTiles(bounds.west, bounds.south, bounds.east, bounds.north, painted)
                for (i, (x, y)) in dataTiles.enumerated() {
                    try active(); stage("Finding DOC tracks", i, dataTiles.count)
                    if let body = try keep(DocWalks.linesUrl(DocWalks.DATA_ZOOM, x, y)) {
                        for w in DocTracks.parseWalkLines(String(decoding: body, as: UTF8.self)) where !seenGuid.contains(w.guid) && TileLoader.walkInArea(w, bounds, painted) {
                            seenGuid.insert(w.guid); guids.append(w.guid)
                        }
                    }
                }
                let walks = Array(guids.prefix(TileLoader.MAX_REGION_WALKS))
                func files(_ g: String) -> [String] {
                    let page = infos[g].map { $0.page }.flatMap { $0.hasPrefix("https://") ? $0 : nil } ?? "https://www.doc.govt.nz/link/\(g.replacingOccurrences(of: "-", with: "")).aspx"
                    return [DocTracks.walkByGuidUrl(g), DocTracks.lineUrl(g), page, "https://www.doc.govt.nz/api/alerts/guid/\(g.lowercased())"]
                }
                for start in stride(from: 0, to: walks.count, by: TileLoader.WALK_BATCH) {
                    try active(); stage("DOC tracks", start, walks.count)
                    // Side by side, each on its own thread within the same pace (as the map's files).
                    let group = DispatchGroup()
                    for url in walks[start..<min(walks.count, start + TileLoader.WALK_BATCH)].flatMap(files) {
                        aside(group) { _ = try? get(url) }
                    }
                    group.wait()
                }
                try active()
                for line in profiles { for fine in [false, true] {
                    let tiles = RouteProfile.plan(line, fine, nil).tiles.filter { !fine || $0.z <= detail }
                    for start in stride(from: 0, to: tiles.count, by: DownloadLimits.REGION_AHEAD_FILES) {
                        try active()
                        let group = DispatchGroup()
                        for t in tiles[start..<min(tiles.count, start + DownloadLimits.REGION_AHEAD_FILES)] {
                            let u = self.linz("elevation", t, "png").absoluteString; aside(group) { _ = try? get(u) }
                        }
                        group.wait()
                    }
                } }
                var missed: [TileId] = [], inRow = 0
                // The files of this tile and those after it are fetched side by side (OfflinePrefetch.kt):
                // imagery of each map, labels, NZ Topo and the elevation around it, each on its own
                // thread within the same pace, so one slow answer holds nothing up. The tile's own steps below then find them stored or
                // cached, rather than waiting for one request after another (a dozen round trips
                // a tile). A tile's files are waited for before its steps; none is fetched twice.
                var warmed: [Int: (group: DispatchGroup, files: Int)] = [:]
                var warmedDem = Set<TileId>()
                func warm(_ tiles: [TileId], _ i: Int) {
                    if warmed[i] != nil || i >= tiles.count || state.cancelled { return }
                    let t = tiles[i], group = DispatchGroup()
                    var jobs: [() -> Void] = [{ try? downloadImagery.save(t.z, t.x, t.y) }]
                    for more in extras { jobs.append { try? more.save(t.z, t.x, t.y) } }
                    if overlays && t.z >= 7 && t.z <= 15 { let u = self.vectorUrl(t.z, t.x, t.y); jobs.append { _ = try? get(u) } }
                    if topoRaster && t.z <= TOPO_MAX_ZOOM { let u = topoUrl(t); jobs.append { _ = try? get(u) } }
                    let dz = min(t.z, PaintedArea.ELEVATION_ZOOM), f = 1 << (t.z - dz), n = 1 << dz
                    if base != .TOPO { for dy in -1...1 { for dx in -1...1 {
                        let d = TileId(dz, ((t.x / f + dx) % n + n) % n, (t.y / f + dy).coerceIn(0, n - 1))
                        if demDone.contains(d) || !warmedDem.insert(d).inserted { continue }
                        let u = self.linz("elevation", d, "png").absoluteString; jobs.append { _ = try? get(u) }
                    } } }
                    warmed[i] = (group, jobs.count)
                    for job in jobs { aside(group, job) }
                }
                func forget() { prefetchQueue.cancelAllOperations(); prefetching.wait(); warmed.removeAll(); warmedDem.removeAll() }
                func save(_ tiles: [TileId], _ index: Int) throws {
                    let id = tiles[index]
                    try active()
                    let most = self.moving ? DownloadLimits.REGION_MOVING : DownloadLimits.REGION
                    if prefetchQueue.maxConcurrentOperationCount != most { prefetchQueue.maxConcurrentOperationCount = most }
                    var at = index, asked = 0
                    while at < tiles.count && at < index + DownloadLimits.REGION_AHEAD_TILES && (at == index || asked < DownloadLimits.REGION_AHEAD_FILES) {
                        warm(tiles, at); asked += warmed[at]?.files ?? 0; at += 1
                    }
                    warmed[index]?.group.wait()
                    warmed[index - 1] = nil
                    try downloadImagery.save(id.z, id.x, id.y)
                    for more in extras { try more.save(id.z, id.x, id.y) }
                    if overlays && id.z >= 7 && id.z <= 15 { do { _ = try get(self.vectorUrl(id.z, id.x, id.y)) } catch let e as HttpError where e.status == 404 {} }
                    if topoRaster && id.z <= TOPO_MAX_ZOOM { do { _ = try get(topoUrl(id)) } catch let e as HttpError where e.status == 404 {} }
                    let dz = min(id.z, PaintedArea.ELEVATION_ZOOM), f = 1 << (id.z - dz), n = 1 << dz
                    if base != .TOPO { for dy in -1...1 { for dx in -1...1 {
                        try dem(TileId(dz, ((id.x / f + dx) % n + n) % n, (id.y / f + dy).coerceIn(0, n - 1)))
                    } } }
                }
                for index in tiles.indices {
                    try gate(whole * min(1 - had / 100, Double(tiles.count - index) / Double(tiles.count)))
                    // One tile that cannot be had does not end the download: it is tried once more at
                    // the end. A dozen in a row is the source itself gone.
                    do { try patient(again: forget) { try save(tiles, index) }; inRow = 0 }
                    catch { try active(); inRow += 1; if inRow >= 12 { throw error }; missed.append(tiles[index]) }
                    if index % 5 == 0 || index == tiles.count - 1 { stage("Map", index + 1, tiles.count) }
                    // How far it got, kept with the region (a stopped or interrupted download shows it).
                    let percent = (index + 1) * 100 / tiles.count
                    if percent > savedPercent && percent < 100 { savedPercent = percent; self.offline.status(region, "Downloading · \(percent)%") }
                }
                if !missed.isEmpty {
                    forget()
                    var lost = 0
                    for i in missed.indices {
                        // A tile the source does not have (404) is as complete as it will be.
                        do { try patient(3, again: forget) { try save(missed, i) } } catch { try active(); if (error as? HttpError)?.status != 404 { lost += 1 } }
                    }
                    if lost > 0 { throw MissingTiles(count: lost) }
                }
                prefetching.wait(); batch.flush(); try active()
            } catch {
                full = batch.full && !state.cancelled
                status = (state.cancelled ? "Partial · cancelled" : full ? "Partial · storage full" : (error as? MissingTiles).map { "Partial · \($0.count) tiles missing" } ?? "Partial · source unavailable") + (savedPercent >= 0 ? " · \(savedPercent)%" : "")
                prefetchQueue.cancelAllOperations()
                NSLog("Razorback: region download stopped: %@", "\(error)")
            }
            prefetching.wait()
            batch.flush()
            self.offline.status(region, status)
            // An edited region: complete, it takes the old one's place (OfflineStore.replace).
            // It takes the original's name (an edit of a stopped edit's copy replaces the copy and
            // the region that was of).
            if status == "Ready", let old = replaces, old != region {
                let older = self.offline.metadataOf(old)?.replaces
                self.offline.replace(old, region)
                if let o = older, o != region { self.offline.replace(o, region) }
                self.offline.rename(region, TileLoader.stripUnsaved(name)); self.offline.updateMetadata(region) { var m = $0; m.replaces = nil; return m }
            }
            // An edit that did not finish: the region it was to replace stays as it was; this
            // copy says what it is (Resume finishes it).
            else if status != "Ready", let old = replaces, old != region { self.offline.rename(region, TileLoader.stripUnsaved(name) + TileLoader.UNSAVED) }
            Thread.current.threadDictionary[TileLoader.REGION] = nil
            let outcome = status == "Ready" ? "Ready" : state.cancelled ? "cancelled" : full ? "full" : "failed"
            state.finish()
            self.refreshSavedDetail()
            DispatchQueue.main.async { self.lastChoice = answer.choice.map { (Date(), $0) }; self.lastDownloadOutcome = outcome; DownloadKeeper.end(outcome == "Ready"); done() }
        }
    }
    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US_POSIX"); f.groupingSeparator = ","; f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    // ---- Printing (PrintMap and the regions' thumbnails) ----
    /// Finest tiles worth printing for [base].
    func printMaxZoom(_ base: MapSettings.Base) -> Int { base == .TOPO ? TOPO_MAX_ZOOM : base == .SATELLITE ? 18 : 19 }
    /// One map tile's bytes for a printed map (saved regions, the HTTP cache or the
    /// network), or nil. Blocking: call off the main thread.
    func printTile(_ base: MapSettings.Base, _ z: Int, _ x: Int, _ y: Int, lossless: Bool = false) -> Data? {
        // A PDF's NZ Topo: LINZ's lossless PNG when it can be had (else the map's own WebP, as saved offline).
        if lossless && base == .TOPO, let (data, status) = try? fetch(linz("topo-raster", TileId(z, x, y), "png")), (200...299).contains(status) { return data }
        // NZ Topo as a download saves it (Topo250 or Topo50 by the map's switch), so saved regions'
        // previews and PDFs work offline; else LINZ's combined map.
        if base == .TOPO, let (data, status) = try? fetch(linz(TopoLayers.layer(z, settings.topoSwitch, density), TileId(z, x, y), "webp")), (200...299).contains(status) { return data }
        let url: URL
        switch base {
        case .TOPO: url = linz("topo-raster", TileId(z, x, y), "webp")
        case .SATELLITE: url = URL(string: "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/\(z)/\(y)/\(x)")!
        case .LINZ: url = linz("aerial", TileId(z, x, y), "webp")
        }
        guard let (data, status) = try? fetch(url), (200...299).contains(status) else { return nil }
        return data
    }

    // ---- What is stored on this device ----
    /// Saved regions and the imagery tiles fetched (the HTTP cache's), off the main
    /// thread; [callback] on the main thread.
    func storedCoverage(_ callback: @escaping (CacheCoverage) -> Void) {
        offlineQueries.async { let c = self.buildCoverage(); DispatchQueue.main.async { callback(c) } }
    }
    func buildCoverage() -> CacheCoverage {
        let c = CacheCoverage()
        storedIndex.copy(into: c)
        for meta in offline.metadata() {
            if let cells = meta.cells.flatMap({ PaintedArea.decode($0) }) { c.addCells(cells) } else { c.addRegion(meta.bounds, meta.zoom) }
        }
        return c
    }
    /// Layers > Advanced: show how detailed the stored imagery is (off: no work at all).
    func cacheCoverage(_ value: Bool) {
        cacheCoverage = value; preferences.set(value, forKey: "cacheCoverage")
        coverageSnapshot = nil; coverageArea = nil
        if !coverageOverride { coverageChanged() }
    }
    func coverageChanged() { if cacheCoverage { coverageArea = nil; lastCoveragePose.map { updateCoverage($0) } } else { onCoverage(nil, nil) } }
    /// Recomputes the coverage grid when the camera has moved a quarter of it or changed
    /// zoom by a level; the stored tiles are read again every 30 s. Main thread.
    func updateCoverage(_ pose: CameraPose) {
        lastCoveragePose = pose
        if !cacheCoverage || coverageOverride { return }
        let cx = (pose.longitude + 180) / 360, cy = CameraMath.mercatorY(pose.latitude), half = 8.0 / pow(2.0, pose.zoom)
        let stale = coverageSnapshot.map { Date().timeIntervalSince($0.0) > 30 } ?? true
        if !stale, let a = coverageArea, abs(a[0] - cx) < a[2] / 4, abs(a[1] - cy) < a[2] / 4, abs(log2(a[2] / half)) < 1 { return }
        if coverageBusy { return }
        coverageBusy = true
        let snapshot = stale ? nil : coverageSnapshot?.1
        offlineQueries.async {
            let c = snapshot ?? self.buildCoverage()
            let grid = c.grid(cx, cy, half)
            DispatchQueue.main.async {
                self.coverageBusy = false
                if snapshot == nil { self.coverageSnapshot = (Date(), c) }
                if self.cacheCoverage && !self.coverageOverride {
                    self.coverageArea = [cx, cy, half]
                    self.onCoverage(grid, [cx - half, cy - half, cx + half, cy + half])
                }
            }
        }
    }
    /// An imagery tile arrived from the cache or the network: it is stored now.
    func noteStored(_ url: String) { storedIndex.add(url) }
}

/// A region download's cancel flag and request pacing (shared by its thread and the UI).
/// The answer to a download's "Use mobile data?" (given on the main thread, read by the download).
final class MeteredAnswer {
    private let lock = NSLock()
    private var value: DataSaver.Choice?, asked = false
    init(_ value: DataSaver.Choice?) { self.value = value }
    var choice: DataSaver.Choice? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
    /// True the first time only, while there is no answer.
    func ask() -> Bool { lock.lock(); defer { lock.unlock() }; if asked || value != nil { return false }; asked = true; return true }
}
final class DownloadState {
    private let lock = NSLock()
    private var stopped = false
    private var starts: [Date] = []
    private(set) var running = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func start() { lock.lock(); stopped = false; running = true; starts.removeAll(); lock.unlock() }
    func finish() { lock.lock(); running = false; lock.unlock() }
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    /// Waits while the last minute already holds the per-minute limit of requests.
    func pace() {
        while true {
            lock.lock()
            let now = Date()
            // In order: only the oldest can have passed out of the minute.
            if let keep = starts.firstIndex(where: { now.timeIntervalSince($0) <= 60 }) { if keep > 0 { starts.removeFirst(keep) } } else { starts.removeAll() }
            if stopped || DownloadPace.allows(starts.count, starts.first.map { now.timeIntervalSince($0) } ?? 0) { starts.append(now); lock.unlock(); return }
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

/// The imagery tiles this device holds in its HTTP cache (recorded as they arrive and
/// saved, so the stored-detail view survives a restart), by zoom.
final class StoredTileIndex {
    private let lock = NSLock()
    private var tiles: [Set<Int64>] = Array(repeating: [], count: CacheCoverage.MAX_ZOOM + 1)
    private var dirty = false
    private let file: URL
    private let saver = DispatchQueue(label: "RazorbackStoredIndex", qos: .utility)
    init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        file = dir.appendingPathComponent("stored-tiles-v1.bin")
        if let data = try? Data(contentsOf: file), data.count % 12 == 0 {
            let r = ByteReader([UInt8](data))
            for i in 0..<(data.count / 12) {
                let z = Int(r.int(at: i * 12)), x = Int(r.int(at: i * 12 + 4)), y = Int(r.int(at: i * 12 + 8))
                if z >= 0 && z <= CacheCoverage.MAX_ZOOM { tiles[z].insert(Int64(x) << 32 | (Int64(y) & 0xffffffff)) }
            }
        }
    }
    func add(_ url: String) {
        guard let (z, x, y) = CacheCoverage.parse(url), z >= 0 && z <= CacheCoverage.MAX_ZOOM else { return }
        lock.lock()
        let added = tiles[z].insert(Int64(x) << 32 | (Int64(y) & 0xffffffff)).inserted
        let schedule = added && !dirty
        if added { dirty = true }
        lock.unlock()
        if schedule { saver.asyncAfter(deadline: .now() + 10) { [weak self] in self?.save() } }
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return tiles.reduce(0) { $0 + $1.count } }
    func copy(into c: CacheCoverage) {
        lock.lock(); defer { lock.unlock() }
        for (z, set) in tiles.enumerated() { for v in set { c.addTile(z, Int(v >> 32), Int(Int32(truncatingIfNeeded: v))) } }
    }
    private func save() {
        lock.lock(); dirty = false
        var out = ByteWriter()
        for (z, set) in tiles.enumerated() { for v in set { out.int(Int32(z)); out.int(Int32(truncatingIfNeeded: v >> 32)); out.int(Int32(truncatingIfNeeded: v)) } }
        lock.unlock()
        try? Data(out.bytes).write(to: file, options: .atomic)
    }
}
