import Foundation
import ImageIO
import CoreGraphics
import QuartzCore
import Network

/// Loads the map's tiles (TileLoader.kt, first stage): plans the view's terrain and
/// imagery with the renderer, downloads LINZ elevation and aerial imagery (HTTP cache
/// on disk), decodes them, builds each terrain tile's 129×129 heights as Android does
/// (DemSampling.terrainMesh, missing pixels from the parent) and hands finished tiles
/// to the map view for upload.
final class TileLoader {
    struct Source: Hashable { let id: TileId; let geometry: Bool }
    /// A finished tile: heights (129×129 f32 + 16 bytes) or RGBA (256×256×4).
    struct Ready { let source: Source; let bytes: Data }

    let assets: AssetSource
    let key: String
    let overviewBase: String
    private lazy var imagery = NativeImagery(assets, fetch: { [unowned self] url in
        let (data, status) = try self.fetch(URL(string: url)!)
        guard (200...299).contains(status) else { throw HttpError(status: status) }
        return data
    }, linz: { [unowned self] z, x, y in self.linz("aerial", TileId(z, x, y), "webp").absoluteString }, settings: { [unowned self] in self.settings }, overviewBase: overviewBase, density: density)
    var density = 3.0 { didSet { imagery.density = density } }
    let session: URLSession
    /// An offline download's connections, the map's own among them: LINZ answers about 30 files a
    /// second on one HTTP/2 connection (one a session) however many are asked for at once.
    private lazy var lanes: [URLSession] = [session] + (1..<4).map { _ in URLSession(configuration: session.configuration) }
    private var turn = 0
    private func lane() -> URLSession { lock.lock(); defer { lock.unlock() }; turn = (turn + 1) % 4; return lanes[turn] }
    private let work = OperationQueue()
    private let lock = NSLock()
    private var jobs: [Source: Operation] = [:]
    private var failures: [Source: Date] = [:], attempts: [Source: Int] = [:]
    /// Wanted tiles that could not load (offline, or finer than a saved region holds): the
    /// coarser tile drawn in their place, with its rank (under the lock). Without them the map
    /// fell back to the coarse backdrop (zoom 10 at most): a region saved at Maximum showed
    /// zoom 10 imagery and terrain once the view wanted zoom 18 or 19.
    private var standIns: [Source: Int] = [:]
    /// How deep the saved regions go where (SavedDetail): read from their metadata off the
    /// planning thread, again whenever regions change (under the lock).
    private var savedDetail = SavedDetail.none
    func refreshSavedDetail() {
        offlineReads.async { [weak self] in
            guard let self = self else { return }
            let next = SavedDetail(areas: self.offline.metadata().compactMap {
                SavedDetail.area(bounds: $0.bounds, zoom: $0.zoom, bases: [$0.basemap] + $0.also, overlays: $0.overlays, topo: $0.topo, cells: $0.cells) })
            self.lock.lock(); self.savedDetail = next; self.lock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onReady() }
        }
    }
    /// Whether the phone holds [id]'s files (a saved region): its photo, or its elevation.
    private func savedLocally(_ id: TileId, _ geometry: Bool) -> Bool {
        let urls: [String]
        if geometry { urls = DemSampling.footprint(id.z, id.x, id.y, DemSampling.terrainSourceZoom(id.z)).map { linz("elevation", $0, "png").absoluteString } }
        else { guard let u = imagery.photoUrl(id.z, id.x, id.y) else { return false }; urls = [u] }
        let keys = Array(Set(offline.keysOf(urls)))
        return !keys.isEmpty && offline.existing(keys).count == keys.count
    }
    /// Finished tiles kept in memory (RamCacheBudget's prepared share): a tile the
    /// renderer dropped, or a view returned to, is ready again with no work.
    private let ramTiles: ByteLRU<Source>
    /// Counts style changes of each kind (terrain, imagery): a tile begun before one is
    /// the old map's, so it is neither kept nor shown (Sources do not name the layer).
    private var generations: [Bool: Int] = [true: 0, false: 0]
    /// Elevation rasters kept decoded (RamCacheBudget's decoded share, 256 KiB each).
    private var decodedLimit = 96
    /// Concurrent downloads (Layers > Advanced): while moving, while still, and out of view.
    private(set) var limits = DownloadLimits.DEFAULT
    /// Imagery fetched ahead of a moving camera (TileLoader.predict), kept in the RAM cache.
    private var predicted = Set<Source>()
    private var predictionAt = 0.0, predictionCount = 0, predictionTimes: [Double] = []
    let httpMetrics = HttpMetrics()
    private var decoded: [TileId: (raster: DemSampling.Raster, until: Int64)] = [:], decodedOrder: [TileId] = []
    private var ready: [Ready] = []
    /// The map's style and overlays, saved on this device (MapSettings).
    let mapSettings = MapSettings()
    var settings: MapSettings.State { mapSettings.state }
    let preferences = UserDefaults(suiteName: "tile-loader") ?? .standard
    /// Saved offline regions (read first, before the HTTP cache and the network).
    let offline = OfflineStore()
    /// Saved-region reads and queries, off the main thread.
    let offlineQueries = DispatchQueue(label: "RazorbackOfflineQueries", qos: .userInitiated)
    /// One region download at a time.
    let downloadQueue = DispatchQueue(label: "RazorbackRegionDownload", qos: .utility)
    let downloadState = DownloadState()
    /// How the last region download ended: "Ready", "cancelled" or "failed" (set before its done runs).
    var lastDownloadOutcome = "Ready"
    /// The saved region the latest download writes to (main thread; set once it has begun).
    /// Regions deleted since the app started: never listed again, even by a list read just before (main thread).
    var goneRegions = Set<String>()
    /// The saved regions as last listed, without deleted ones (nil before the first list; main thread).
    var knownRegions: [OfflineStore.Region]?
    var downloadRegionId: String?
    /// Added to an edit's copy whose download stopped (the original is left as it was).
    static let UNSAVED = " · unsaved changes"
    static func stripUnsaved(_ name: String) -> String { name.hasSuffix(UNSAVED) ? String(name.dropLast(UNSAVED.count)) : name }
    let storedIndex = StoredTileIndex()
    /// Layers > Advanced: tint the terrain by how detailed the stored imagery is.
    lazy var cacheCoverage = preferences.bool(forKey: "cacheCoverage")
    /// While the offline painter owns the terrain tint, the stored-detail view waits.
    var coverageOverride = false { didSet { coverageArea = nil; if !coverageOverride { coverageChanged() } } }
    /// The terrain tint (TerrainView.coverage): a straight-alpha RGBA grid and its
    /// Mercator bounds (west, north, east, south), or nils to clear it. Main thread.
    var onCoverage: ([UInt8]?, [Double]?) -> Void = { _, _ in }
    var coverageSnapshot: (Date, CacheCoverage)?
    var coverageArea: [Double]?
    var coverageBusy = false
    var lastCoveragePose: CameraPose?
    /// Layers > Advanced: only what is stored on this device, no network.
    private(set) lazy var offlineOnly = preferences.bool(forKey: "offlineOnly")
    func offlineOnly(_ value: Bool) {
        offlineOnly = value; preferences.set(value, forKey: "offlineOnly")
        lock.lock(); for (_, op) in jobs { op.cancel() }; jobs.removeAll(); warm.removeAll(); warmFor = nil; ready.removeAll(); failures.removeAll(); decoded.removeAll(); decodedOrder.removeAll(); lock.unlock()
        onReady()
    }
    /// Detail steps (DetailPolicy): terrain and imagery, saved as Android's preferences.
    private(set) lazy var terrainDetail = (preferences.object(forKey: "terrainDetail") as? Int ?? DetailPolicy.DEFAULT).coerceIn(0, DetailPolicy.MAX)
    private(set) lazy var imageryDetail = (preferences.object(forKey: "imageryDetail") as? Int ?? DetailPolicy.DEFAULT).coerceIn(0, DetailPolicy.MAX)
    func detail(_ geometry: Bool, _ value: Int) {
        let step = value.coerceIn(0, DetailPolicy.MAX)
        if geometry { terrainDetail = step } else { imageryDetail = step }
        preferences.set(step, forKey: geometry ? "terrainDetail" : "imageryDetail")
        onReady()
    }
    /// Called (on any thread) when tiles are ready to upload.
    var onReady: () -> Void = {}

    // ---- Prepared tiles (PreparedTerrainCache.kt) ----
    /// Finished terrain heights, and imagery composed from several sources (the gap
    /// atlas's blends), kept on disk: an eighth of the automatic cache, at most 128 MiB.
    let preparedTerrain: PreparedCache, preparedImages: PreparedCache
    private let preparedWrites = DispatchQueue(label: "RazorbackPreparedWrites", qos: .utility)
    private var preparedPending = 0
    /// The freshness of the sources a tile is built from, collected on its thread.
    final class Provenance { var until = Int64.max }
    static let PROVENANCE = "RazorbackProvenance"
    /// The imagery job a thread is working for, so its requests stop with it.
    static let JOB = "RazorbackJob"
    static func millis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
    /// A source read on this thread stays fresh until [until] (epoch ms).
    func note(_ until: Int64) {
        if let p = Thread.current.threadDictionary[TileLoader.PROVENANCE] as? Provenance { p.until = min(p.until, until) }
    }
    /// [body]'s result and when the first of the sources it read goes stale (also noted
    /// for an enclosing collection).
    func collecting<T>(_ body: () throws -> T) rethrows -> (T, Int64) {
        let dictionary = Thread.current.threadDictionary
        let outer = dictionary[TileLoader.PROVENANCE] as? Provenance
        let mine = Provenance()
        dictionary[TileLoader.PROVENANCE] = mine
        defer { dictionary[TileLoader.PROVENANCE] = outer; if let o = outer { o.until = min(o.until, mine.until) } }
        let value = try body()
        return (value, mine.until)
    }
    /// Kept in the background while its sources stay fresh for a minute or more; at most
    /// 24 MiB waiting (writes are dropped beyond: the cache is optional).
    private func keepPrepared(_ cache: PreparedCache, _ id: TileId, _ payload: Data, _ variant: String, _ until: Int64) {
        let now = TileLoader.millis()
        if until == Int64.max || until < now + 60_000 { return }
        lock.lock()
        if preparedPending + payload.count > 24 << 20 { lock.unlock(); return }
        preparedPending += payload.count
        lock.unlock()
        preparedWrites.async { [weak self] in
            cache.put(id, payload, variant, until: until, now: TileLoader.millis())
            guard let self = self else { return }
            self.lock.lock(); self.preparedPending -= payload.count; self.lock.unlock()
        }
    }

    // ---- Idle preparation (TileLoader.prepareIdle) ----
    /// Layers > Advanced: coarser tiles around the view (on by default) and the next
    /// finer ones (off), loaded while the map is still. Main thread.
    // Fixed at their defaults (the choices left Advanced).
    private(set) var parentPreload = true
    private(set) var prepareAhead = false
    func parentPreload(_ value: Bool) { parentPreload = value; preferences.set(value, forKey: "parentPreload"); clearWarm() }
    func prepareAhead(_ value: Bool) { prepareAhead = value; preferences.set(value, forKey: "prepareAhead"); clearWarm() }
    /// Power saving: no idle work.
    var powerSaving = false { didSet { if powerSaving { clearWarm() } } }
    // ---- Saving mobile data (DataSaver) ----
    private let network = NWPathMonitor()
    /// On mobile data or a phone's hotspot. Read from download and tile threads.
    private(set) var metered = false
    private var lowData = false
    /// Map layers' "Save mobile data" (on by itself with the phone's Low Data Mode).
    private(set) var saveData = (UserDefaults(suiteName: "tile-loader") ?? .standard).bool(forKey: "saveData")
    func saveData(_ value: Bool) { saveData = value; preferences.set(value, forKey: "saveData"); readNetwork() }
    /// Saving now: nothing loaded ahead, new detail waits for the map to stop where something
    /// already covers the ground, and tiles kept on the phone are not checked for newer ones.
    private(set) var dataSaving = false
    private(set) var moving = false
    private func readNetwork() {
        let now = DataSaver.saving(on: saveData, system: lowData, metered: metered)
        if now != dataSaving { dataSaving = now; if now { clearWarm() }; onReady() }
    }
    private func watchNetwork() {
        network.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.metered = path.isExpensive; self.lowData = path.isConstrained; self.readNetwork()
        }
        network.start(queue: .main)
    }
    /// Asks whether a download of about this many MB may use mobile data (main thread).
    var onMeteredDownload: ((Int, @escaping (DataSaver.Choice) -> Void) -> Void)?
    /// The last download's answer and when it ended: its next part does not ask again.
    var lastChoice: (at: Date, choice: DataSaver.Choice)?
    /// The idle batch's tiles, and the view (wanted tiles) it was made for.
    private var warm = Set<Source>(), warmFor: Set<Source>?, lastWanted = Set<Source>()
    /// Whether [source] was loaded ahead (not for the view itself).
    func isWarm(_ source: Source) -> Bool { lock.lock(); defer { lock.unlock() }; return warm.contains(source) || !lastWanted.contains(source) }
    private func clearWarm() {
        lock.lock(); defer { lock.unlock() }
        for source in warm { jobs[source]?.cancel(); jobs[source] = nil }
        warm.removeAll(); warmFor = nil
    }

    /// Tiles a view may want at once, as Android's (memoryClass / 2, at most 128, and half
    /// that of terrain): 128 and 64 on every phone with 3 GB or more (an iPhone 8's 2 GB:
    /// 96 and 48). Fewer made a zoomed-in or tilted view plan coarser tiles to fit.
    static let imageLimit = ProcessInfo.processInfo.physicalMemory >= 3 << 30 ? 128 : 96
    static let geometryLimit = imageLimit / 2
    init(_ assets: AssetSource) {
        self.assets = assets
        let defaults = assets.data("map-defaults.json").flatMap { try? JSONObject(String(decoding: $0, as: UTF8.self)) }
        // The LINZ Basemaps key: Info.plist's LINZApiKey, set from the build's LINZ_API_KEY.
        // Only a key's own characters (letters, digits, - and _): a stray newline or quote
        // from where the build took it would make LINZ refuse every tile ("malformed").
        key = String((Bundle.main.object(forInfoDictionaryKey: "LINZApiKey") as? String ?? "").unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }.map(Character.init))
        overviewBase = defaults?.optString("overviewUrl") ?? ""
        let config = URLSessionConfiguration.default
        // Layers > Advanced: the automatic disk cache's size (MiB; applies after a restart).
        let cacheMiB = (UserDefaults(suiteName: "tile-loader")?.object(forKey: "automaticCacheMiB") as? Int ?? AutomaticCacheBudget.DEFAULT_MIB).coerceIn(0, 1000)
        let preparedBytes = min(128 << 20, (cacheMiB << 20) / 8)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        preparedTerrain = PreparedCache(directory: caches.appendingPathComponent("native-terrain-v1"), limit: preparedBytes / 2,
                                        namespace: "terrain-dem-mesh129-profile-v1", payloadBytes: 129 * 129 * 4 + 16)
        preparedImages = PreparedCache(directory: caches.appendingPathComponent("native-compositions-v1"), limit: preparedBytes / 2,
                                       namespace: "rgba-premultiplied-gap-deshaded-v1", payloadBytes: 262_144)
        // At most an eighth of the free space (AutomaticCacheBudget); the RAM cache's
        // encoded share is the HTTP cache's memory (RamCacheBudget).
        let values = try? caches.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let free: Int64 = values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
        let disk = Int(AutomaticCacheBudget.bytes(cacheMiB, free))
        // The RAM tile cache: the most this phone can hold (the slider left Advanced).
        let ram = RamCacheBudget.split(RamCacheBudget.maximumMiB(ProcessInfo.processInfo.physicalMemory))
        config.urlCache = URLCache(memoryCapacity: Int(ram.encoded), diskCapacity: max(0, disk - preparedBytes), diskPath: "native-tiles")
        ramTiles = ByteLRU(limit: Int(ram.prepared))
        decodedLimit = max(16, Int(ram.decoded / 262_144))
        config.requestCachePolicy = .useProtocolCachePolicy
        // Up to Android's largest job setting; the loader's own limits admit the work.
        config.httpMaximumConnectionsPerHost = DownloadLimits.MAX
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        work.qualityOfService = .userInitiated
        // Fixed at the defaults (the sliders left Advanced): 15 moving, 20 still, 2 background.
        limits = DownloadLimits.DEFAULT
        work.maxConcurrentOperationCount = limits.stationary + limits.background
        _ = imagery // Created here, once: planning (main thread) and workers both read it.
        refreshSavedDetail(); sweepRegions()
        watchNetwork()
        CardMapImage.source = { [weak self] z, x, y, local in self?.cardTile(z, x, y, local) }
    }
    func linz(_ kind: String, _ id: TileId, _ ext: String) -> URL {
        URL(string: "https://basemaps.linz.govt.nz/v1/tiles/\(kind)/WebMercatorQuad/\(id.z)/\(id.x)/\(id.y).\(ext)?" + (kind == "elevation" ? "pipeline=terrain-rgb&" : "") + "api=\(key)")!
    }

    // ---- Planning (main thread) ----
    /// One kind's plan for a view (TileLoader.sourcePlan): MapLibre's plane coverage on a
    /// flat map (raster sources round the tile zoom), else the renderer's, its finest
    /// detail at [focus] (the measured terrain under the view's centre) when known.
    private func sourcePlan(_ geometry: Bool, _ key: DemandPlanKey) -> [TileId] {
        let limit = geometry ? TileLoader.geometryLimit : TileLoader.imageLimit
        let budget = max(16, limit * 3 / 4)
        let state = key.settings ?? settings, pose = key.pose
        let topo = !geometry && state.base == .TOPO
        let detail = DetailPolicy.target(geometry, geometry ? key.terrainDetail : key.imageryDetail)
        let maxZoom = geometry ? 22 : (state.base == .LINZ ? 19 : state.base == .TOPO ? TOPO_MAX_ZOOM : 18)
        // NZ Topo at the phone's own pixels when flat; half the detail target when tilted
        // (its small printed letters), as Android.
        if !state.threeD, let flat = FlatSelection.plan(key.width, key.height, pose, topo ? TOPO_TARGET_PX / max(1.0, density) : detail,
                                                       topo ? max(budget, limit) : budget, maxZoom, roundZoom: !geometry, ring: !geometry) { return flat }
        return rendererPlan(pose, key.width, key.height, budget, detail * (topo ? 0.5 : 1), maxZoom, 1.0, focus: key.surfaceFocus)
    }
    private struct PlanRows { let rows: [(Bool, [(TileId, Int)], TileId?)] }
    private let plans = DemandPlanCache<DemandPlanKey, PlanRows>()
    /// The view's wanted tiles, ranked (TileLoader.loadView): each kind bounded to its
    /// limit, a few coarse backdrop ancestors, and, where the view has nothing yet, the
    /// bundled coarse overview tile first so new ground shows at once. [covered]: whether
    /// the renderer already shows a tile (allowing ancestors). Main thread.
    func plan(_ pose: CameraPose, _ width: Int, _ height: Int, focus: SurfaceFocus? = nil, covered: (Source, Bool) -> Bool = { _, _ in false }) -> [(Source, Int)] {
        let state = settings
        let key = DemandPlanKey(width: width, height: height, pose: pose, terrainDetail: terrainDetail, imageryDetail: imageryDetail, surfaceFocus: focus, settings: state)
        let cached = plans.get(key) {
            PlanRows(rows: [true, false].map { geometry in
                let ids = sourcePlan(geometry, key)
                return (geometry, ids.isEmpty ? [] : SourceDemand.bounded(ids, geometry ? TileLoader.geometryLimit : TileLoader.imageLimit), ids.first)
            })
        }
        // The imagery's own focus leaf decides the coarse start, for terrain too.
        let focusLeaf = cached.rows.first { !$0.0 }?.2
        var coarse: TileId? = nil
        if state.base == .LINZ, let leaf = focusLeaf, imagery.ready, !covered(Source(id: leaf, geometry: false), true) { coarse = imagery.bootstrap(leaf.z, leaf.x, leaf.y) }
        var out: [(Source, Int)] = [], seen = Set<Source>()
        for (geometry, original, _) in cached.rows where !original.isEmpty {
            let limit = geometry ? TileLoader.geometryLimit : TileLoader.imageLimit
            var demand = original
            if let c = coarse, let leaf = focusLeaf, !geometry || !covered(Source(id: leaf, geometry: true), true) { demand = SourceDemand.bootstrap(original, c, limit) }
            for (id, rank) in demand { let s = Source(id: id, geometry: geometry); if seen.insert(s).inserted { out.append((s, rank)) } }
            // Coarse backdrop first: new ground never waits on fine terrain to show.
            for id in SourceDemand.backdrop(original) { let s = Source(id: id, geometry: geometry); if seen.insert(s).inserted { out.append((s, 0)) } }
        }
        // Stand-ins for tiles that could not load, while a wanted tile lies under them.
        lock.lock()
        // And for wanted tiles finer than the saved regions hold: their saved ancestor is drawn
        // at once (it reads from the phone), not the coarse backdrop while each fine request
        // waits on the network (with no service, until its 20 s timeout; only then did the
        // failure stand-in appear). Online, the fine tile still loads and is drawn over it.
        if !savedDetail.isEmpty {
            let photo: SavedDetail.Kind? = state.base == .LINZ ? .aerial : state.base == .TOPO ? .topo : nil
            for (s, rank) in out {
                let wantedKind: SavedDetail.Kind? = s.geometry ? (state.needsElevation() ? .elevation : nil) : photo
                guard let kind = wantedKind,
                      let id = savedDetail.standIn(s.id.z, s.id.x, s.id.y, kind), !covered(s, true) else { continue }
                let stand = Source(id: id, geometry: s.geometry)
                standIns[stand] = min(standIns[stand] ?? rank, rank)
            }
        }
        for (s, rank) in standIns {
            let needed = out.contains { w in w.0.geometry == s.geometry && w.0.id.z > s.id.z && s.id.contains(w.0.id) }
            if !needed { standIns[s] = nil } else if seen.insert(s).inserted { out.append((s, rank)) }
        }
        lock.unlock()
        return out
    }
    private func rendererPlan(_ pose: CameraPose, _ width: Int, _ height: Int, _ budget: Int, _ target: Double, _ maxZoom: Int, _ margin: Double, focus: SurfaceFocus? = nil) -> [TileId] {
        var buffer = [UInt8](repeating: 0, count: 512 * 12)
        let count = buffer.withUnsafeMutableBufferPointer { b in
            rl_plan_focused(Int32(width), Int32(height), pose.longitude, pose.latitude, pose.zoom, pose.bearing, pose.pitch, pose.elevation,
                            Int32(budget), target, Int32(maxZoom), margin, focus?.longitude ?? .nan, focus?.latitude ?? .nan, focus?.range ?? .nan, b.baseAddress, b.count)
        }
        let r = ByteReader(buffer)
        return (0..<Int(max(0, count))).map { i in TileId(Int(r.int(at: i * 12)), Int(r.int(at: i * 12 + 4)), Int(r.int(at: i * 12 + 8))) }
    }
    /// The renderer's plan for one kind at its full budget, with a [margin] round the view.
    private func focusedPlan(_ geometry: Bool, _ pose: CameraPose, _ width: Int, _ height: Int, margin: Double) -> [TileId] {
        let state = settings
        let topo = !geometry && state.base == .TOPO
        let target = DetailPolicy.target(geometry, geometry ? terrainDetail : imageryDetail) * (topo ? 0.5 : 1)
        let maxZoom = geometry ? 22 : (state.base == .LINZ ? 19 : state.base == .TOPO ? TOPO_MAX_ZOOM : 18)
        return rendererPlan(pose, width, height, geometry ? TileLoader.geometryLimit : TileLoader.imageLimit, target, maxZoom, margin)
    }
    /// Starts the wanted tiles not resident or loading; cancels the rest.
    // ---- Download jobs, RAM cache, prediction (TileTransport, DownloadLimits, TileLoader.predict) ----
    /// The camera is moving (fewer concurrent downloads, the rest for the view once still).
    /// Everything the view last asked for is loaded or cannot be had now ([held]: on the GPU).
    func settled(_ held: Set<Source>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !lastWanted.isEmpty && lastWanted.allSatisfy { held.contains($0) || failures[$0] != nil }
    }
    func movement(_ moving: Bool) {
        self.moving = moving
        let n = (moving ? limits.moving : limits.stationary) + limits.background
        if work.maxConcurrentOperationCount != n { work.maxConcurrentOperationCount = n }
    }
    func downloadJobs(_ mode: DownloadLimits.Mode) -> Int { limits.value(mode) }
    func downloadJobs(_ mode: DownloadLimits.Mode, _ value: Int) { setLimits(limits.with(mode, value)) }
    func resetDownloadJobs() { setLimits(DownloadLimits.DEFAULT) }
    private func setLimits(_ value: DownloadLimits) {
        limits = value.normalized()
        preferences.set(limits.moving, forKey: "downloadMoving"); preferences.set(limits.stationary, forKey: "downloadStationary"); preferences.set(limits.background, forKey: "downloadBackground")
        movement(false)
    }
    /// Layers > Advanced: memory for tiles (encoded, decoded and finished shares), MiB.
    var ramCacheMiB: Int { maxRamCacheMiB }
    let maxRamCacheMiB = RamCacheBudget.maximumMiB(ProcessInfo.processInfo.physicalMemory)
    func ramCacheMiB(_ value: Int) {
        let mib = value.coerceIn(0, maxRamCacheMiB)
        preferences.set(mib, forKey: "ramCacheMiB")
        let b = RamCacheBudget.split(mib)
        session.configuration.urlCache?.memoryCapacity = Int(b.encoded)
        ramTiles.limit = Int(b.prepared)
        lock.lock(); decodedLimit = max(16, Int(b.decoded / 262_144)); while decodedOrder.count > decodedLimit { decoded[decodedOrder.removeFirst()] = nil }; lock.unlock()
    }
    /// The system is short of memory: the RAM caches let go.
    func memoryPressure() {
        ramTiles.removeAll { _ in true }
        session.configuration.urlCache?.removeAllCachedResponses()
        lock.lock(); decoded.removeAll(); decodedOrder.removeAll(); lock.unlock()
    }
    /// A moving camera: imagery a little ahead of it, fetched at the lowest priority into
    /// the RAM cache (TileLoader.predict). At most every 250 ms, 3 tiles a time, 24 a
    /// gesture and 60 a minute; only while the view's own work is light. Main thread.
    func predict(_ prior: CameraPose?, _ pose: CameraPose, _ width: Int, _ height: Int, gestureStarted: Bool) {
        let now = CACurrentMediaTime()
        if gestureStarted { predictionCount = 0 }
        guard let prior = prior, !offlineOnly, !powerSaving, !dataSaving, now - predictionAt >= 0.25, imagery.ready else { return }
        lock.lock(); let busy = jobs.keys.filter { !warm.contains($0) && !predicted.contains($0) }.count; lock.unlock()
        if busy > 3 { return }
        predictionTimes.removeAll { now - $0 > 60 }
        if predictionTimes.count >= 60 || predictionCount >= 24 { return }
        predictionAt = now
        let dx = (pose.longitude - prior.longitude).coerceIn(-0.01, 0.01), dy = (pose.latitude - prior.latitude).coerceIn(-0.01, 0.01)
        let turn = Float(((Double(pose.bearing - prior.bearing) + 540).truncatingRemainder(dividingBy: 360)) - 180).coerceIn(-15, 15)
        if abs(dx) + abs(dy) < 1e-8 && abs(turn) < 1 && abs(pose.zoom - prior.zoom) < 0.015 { return }
        let future = pose.copy(longitude: (pose.longitude + dx).coerceIn(165, 180), latitude: (pose.latitude + dy).coerceIn(-49, -33),
                               zoom: (pose.zoom + (pose.zoom - prior.zoom).coerceIn(-0.5, 0.5)).coerceIn(4, 19), bearing: pose.bearing + turn)
        let state = settings
        let key = DemandPlanKey(width: width, height: height, pose: pose, terrainDetail: terrainDetail, imageryDetail: imageryDetail, settings: state)
        var candidates: [TileId]
        if pose.zoom < prior.zoom - 0.015 {
            // Zooming out: the focus leaf's next two parents.
            var c: [TileId] = []
            if var id = sourcePlan(false, key).first { while id.z > 5 && c.count < 2 { id = id.parent; c.append(id) } }
            candidates = c
        } else {
            let futureKey = DemandPlanKey(width: width, height: height, pose: future, terrainDetail: terrainDetail, imageryDetail: imageryDetail, settings: state)
            candidates = Array(sourcePlan(false, futureKey).prefix(12))
        }
        lock.lock(); defer { lock.unlock() }
        var added = 0
        for id in candidates where added < 3 && id.z <= 19 {
            let s = Source(id: id, geometry: false)
            if lastWanted.contains(s) || jobs[s] != nil || ramTiles.get(s) != nil { continue }
            predicted.insert(s); schedule(s, .veryLow)
            added += 1; predictionCount += 1; predictionTimes.append(now)
        }
    }

    /// [covered]: whether the renderer already shows a tile, itself or by complete finer
    /// children ([allowAncestors] too, for the ancestors other wanted tiles fall back on).
    func request(_ wanted: [(Source, Int)], resident: (Source) -> Bool, covered: @escaping (Source, Bool) -> Bool = { _, _ in false }) {
        let wantedSet = Set(wanted.map { $0.0 })
        lock.lock(); defer { lock.unlock() }
        // A new view: the idle batch made for the last one is dropped.
        if wantedSet != lastWanted { lastWanted = wantedSet; warm.removeAll(); warmFor = nil }
        ranks = Dictionary(wanted, uniquingKeysWith: { a, _ in a }); coverageProbe = covered
        // Upload order (GpuUploadQueue.updateRankedDemand): the view's rank, which an
        // ancestor inherits from its closest dependent.
        var order = [Source: Int]()
        for (source, rank) in wanted { var id = source.id
            while id.z > 0 { id = id.parent; let a = Source(id: id, geometry: source.geometry); if let old = order[a], old <= rank { break }; order[a] = rank } }
        for (source, rank) in wanted { order[source] = rank }
        uploadRanks = order
        // Finished tiles the view no longer wants (nor their ancestors, nor idle ones) are dropped.
        ready.removeAll { order[$0.source] == nil && !warm.contains($0.source) }
        // Wanted tiles that other wanted tiles fall back on (their ancestors).
        var fallbacks = Set<Source>()
        for (source, _) in wanted { var id = source.id
            while id.z > 0 { id = id.parent; let a = Source(id: id, geometry: source.geometry); if wantedSet.contains(a) { fallbacks.insert(a) } } }
        // Out-of-view work is cancelled, except a few downloads already under way
        // ("returning", Android's parked tasks: a pan back finds them done) and predictions.
        var returning = limits.background
        for (source, op) in jobs where !wantedSet.contains(source) && !warm.contains(source) && !predicted.contains(source) {
            if op.isExecuting && returning > 0 { returning -= 1; continue }
            op.cancel(); jobs[source] = nil
        }
        let now = Date()
        followTopo(wanted)
        for (source, rank) in wanted.sortedBy({ $0.1 }) {
            if jobs[source] != nil || resident(source) && !topoStale(source) { continue }
            // Finished before (the RAM tile cache): ready again with no work.
            if let kept = ramTiles.get(source) {
                if !ready.contains(where: { $0.source == source }) { ready.append(Ready(source: source, bytes: kept)) }
                continue
            }
            // NZ Topo prints different maps per zoom (Topo250 out, Topo50 in): finer
            // resident tiles never stand in for a wanted coarser one.
            // A stand-in is drawn sharp: the coarse backdrop under it does not count.
            if !(!source.geometry && settings.base == .TOPO) && covered(source, fallbacks.contains(source) && standIns[source] == nil) { continue }
            // Saving mobile data: passing over ground already covered fetches nothing finer.
            if dataSaving && moving && covered(source, true) { continue }
            if let retry = failures[source], retry > now { continue }
            schedule(source, rank < 8 ? .veryHigh : rank < 64 ? .high : .normal)
        }
    }
    // ---- NZ Topo's coarse tiles (TopoLayers.layer's low50) ----
    /// For each coarse NZ Topo tile handed to the renderer: whether it came from Topo50 (the
    /// view then at Topo50's zooms) or Topo250. One from the other map than the view's now is
    /// fetched again; it stays on screen until its replacement is uploaded over it.
    private var topoDrawn: [TileId: Bool] = [:]
    private func topoCoarse(_ source: Source) -> Bool {
        !source.geometry && settings.base == .TOPO && source.id.z < TopoLayers.firstTopo50(settings.topoSwitch, density)
    }
    private func topoStale(_ source: Source) -> Bool { topoCoarse(source) && topoDrawn[source.id] != imagery.topoLow50 }
    /// Under the lock. Follows the view across Topo50's first zoom: coarse tiles of the other
    /// map leave the RAM cache and the ready list, their downloads stop, and the request
    /// fetches them from the view's map.
    private func followTopo(_ wanted: [(Source, Int)]) {
        let low = settings.base == .TOPO && (wanted.filter { !$0.0.geometry }.map { $0.0.id.z }.max() ?? 0) >= TopoLayers.firstTopo50(settings.topoSwitch, density)
        if low == imagery.topoLow50 { return }
        imagery.topoLow50 = low
        ramTiles.removeAll { topoCoarse($0) }
        ready.removeAll { topoCoarse($0.source) }
        for (source, op) in jobs where topoCoarse(source) { op.cancel(); jobs[source] = nil }
    }
    /// Under the lock.
    private func schedule(_ source: Source, _ priority: Operation.QueuePriority) {
        let op = BlockOperation()
        op.queuePriority = priority
        op.addExecutionBlock { [weak self, weak op] in
            guard let self = self, let op = op, !op.isCancelled else { return }
            self.load(source, op)
        }
        jobs[source] = op
        work.addOperation(op)
    }
    /// The map is still and everything it shows has loaded: one small batch of tiles
    /// it may want next (TileLoader.prepareIdle), at the lowest priority. Main thread.
    /// [room]: how many more tiles of a kind the renderer holds without dropping any
    /// (Android's checkPreparationRoom): idle work never displaces what the view shows.
    func prepareIdle(_ pose: CameraPose, _ width: Int, _ height: Int, room: (Bool) -> Int, resident: (Source) -> Bool) {
        if !(parentPreload || prepareAhead) || powerSaving || dataSaving || offlineOnly { return }
        lock.lock()
        let wanted = lastWanted
        let busy = wanted.isEmpty || warmFor == wanted || !ready.isEmpty || jobs.keys.contains { !warm.contains($0) }
        lock.unlock()
        if busy { return }
        var extras: [Source] = [], seen = Set<Source>()
        if parentPreload {
            for t in ParentPreload.plan(wanted.map { ParentPreload.Tile(z: $0.id.z, x: $0.id.x, y: $0.id.y, geometry: $0.geometry) }, pose) {
                let s = Source(id: TileId(t.z, t.x, t.y), geometry: t.geometry)
                if !wanted.contains(s) && !resident(s) && seen.insert(s).inserted { extras.append(s) }
            }
        }
        if prepareAhead {
            // The renderer's plan for a view a third wider: its first two tiles not shown.
            for geometry in [true, false] {
                var taken = 0
                for id in focusedPlan(geometry, pose, width, height, margin: 1.3) where taken < 2 {
                    let s = Source(id: id, geometry: geometry)
                    if !wanted.contains(s) && !resident(s) && seen.insert(s).inserted { extras.append(s); taken += 1 }
                }
            }
        }
        // Within the renderer's spare room (less a few for the view's own refinement).
        var spare = [true: max(0, room(true) - 4), false: max(0, room(false) - 8)]
        lock.lock(); defer { lock.unlock() }
        if wanted != lastWanted { return }
        warmFor = wanted
        let now = Date()
        for source in extras where jobs[source] == nil {
            if let retry = failures[source], retry > now { continue }
            guard let left = spare[source.geometry], left > 0 else { continue }
            spare[source.geometry] = left - 1
            warm.insert(source)
            schedule(source, .veryLow)
        }
    }
    private func load(_ source: Source, _ op: Operation) {
        lock.lock(); let generation = generations[source.geometry]!; let low = imagery.topoLow50; lock.unlock()
        do {
            // Imagery only: elevation is shared between the tiles asking for it.
            if !source.geometry { Thread.current.threadDictionary[TileLoader.JOB] = op }
            defer { if !source.geometry { Thread.current.threadDictionary[TileLoader.JOB] = nil } }
            let bytes = source.geometry ? try geometry(source.id, op) : try image(source.id)
            lock.lock()
            if generations[source.geometry]! != generation || topoCoarse(source) && low != imagery.topoLow50 {
                // Made for the map before a style change: dropped.
                if jobs[source] === op { jobs[source] = nil }
                lock.unlock()
                if source.geometry { releaseInterior(source.id, withdraw: true) }
                return
            }
            ramTiles.put(source, bytes)
            if jobs[source] === op { jobs[source] = nil }; failures[source] = nil; attempts[source] = nil
            // A prediction waits in the RAM cache until the view wants it.
            let prediction = predicted.remove(source) != nil
            if !op.isCancelled && !prediction { ready.append(Ready(source: source, bytes: bytes)) }
            lock.unlock()
            // The whole mesh replaces a provisional interior; a dropped one withdraws it.
            if source.geometry { releaseInterior(source.id, withdraw: op.isCancelled) }
            onReady()
        } catch {
            if source.geometry { releaseInterior(source.id, withdraw: true) }
            // Retries back off (TileRetryPolicy): 1, 4, then 15 s; past three attempts only
            // transient failures keep trying, others wait a minute.
            let status: Int? = (error as? HttpError).map { $0.status } ?? (error is URLError ? nil : 0)
            lock.lock()
            // Dropped by the view (its place in [jobs] may be a newer request's by now).
            if error is Cancelled || !source.geometry && op.isCancelled { if jobs[source] === op { jobs[source] = nil }; lock.unlock(); return }
            jobs[source] = nil; warm.remove(source); predicted.remove(source)
            let attempt = (attempts[source] ?? 0) + 1; attempts[source] = attempt
            let wait = TileRetryPolicy.shouldRetry(attempt, status: status) ? Double(TileRetryPolicy.delayMillis(attempt)) / 1000 : 60
            failures[source] = Date().addingTimeInterval(wait)
            let retries = attempt <= 3
            // Each failing tile looks up its own nearest saved ancestor: one coarse stand-in must
            // not stand for tiles under it whose finer parents are saved.
            let rank = ranks[source]
            lock.unlock()
            // Drawn meanwhile: the nearest coarser tile that can be had (a saved region's, offline).
            if let rank = rank, let id = CachedFallback.standIn(source.id, { self.savedLocally($0, source.geometry) }) {
                let s = Source(id: id, geometry: source.geometry)
                lock.lock(); let added = standIns[s] == nil; if added { standIns[s] = rank }; lock.unlock()
                if added { onReady() }
            }
            NSLog("Razorback: tile %@ %@ failed: %@", source.geometry ? "terrain" : "image", source.id.description, "\(error)")
            // A still map plans again only when frames run: wake it for the retry, or the coarse
            // map stays up until it is panned. The first retries, and every retry for a saved tile.
            if retries || savedLocally(source.id, source.geometry) {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.05) { [weak self] in self?.onReady() }
            }
        }
    }
    /// The map's style changed (TileLoader.changeMapStyle): work for the old terrain or
    /// imagery is dropped. Returns whether the terrain and the imagery start again.
    func changeMapStyle(_ before: MapSettings.State, _ after: MapSettings.State) -> (geometry: Bool, images: Bool) {
        let geometry = before.threeD != after.threeD || before.needsElevation() != after.needsElevation()
        let images = before.base != after.base || before.natural != after.natural || (after.base == .TOPO && before.topoSwitch.bitPattern != after.topoSwitch.bitPattern)
        lock.lock()
        for (source, op) in jobs where source.geometry ? geometry : images { op.cancel(); jobs[source] = nil }
        if geometry { generations[true]! += 1 }
        if images { generations[false]! += 1; topoDrawn.removeAll() }
        // The RAM tile cache holds the old map's tiles under the same names.
        if geometry || images { ramTiles.removeAll { $0.geometry ? geometry : images } }
        warm = warm.filter { !($0.geometry ? geometry : images) }; warmFor = nil
        ready.removeAll { $0.source.geometry ? geometry : images }
        failures.removeAll()
        lock.unlock()
        return (geometry, images)
    }
    /// Finished tiles, oldest first.
    /// Finished tiles waiting to upload.
    var readyCount: Int { lock.lock(); defer { lock.unlock() }; return ready.count }
    private var uploadRanks: [Source: Int] = [:]
    /// The finished tile to upload next (GpuUploadQueue.peek): the view's best rank first,
    /// tiles loaded ahead last; oldest first among equals.
    func peekReady() -> Ready? {
        lock.lock(); defer { lock.unlock() }
        var best: Ready?, bestRank = Int.max
        for r in ready { let rank = uploadRanks[r.source] ?? Int.max - 1; if best == nil || rank < bestRank { best = r; bestRank = rank } }
        return best
    }
    /// [source]'s tile went up to the renderer: a coarse NZ Topo one records its map.
    func drawn(_ source: Source) { lock.lock(); if topoCoarse(source) { topoDrawn[source.id] = imagery.topoLow50 }; lock.unlock() }
    /// [source]'s ready tile replaces one of the other NZ Topo map already on screen.
    func replaces(_ source: Source) -> Bool { lock.lock(); defer { lock.unlock() }; return topoStale(source) }
    /// Removes [source]'s finished tile (after its upload, or when it is not wanted).
    func takeReady(_ source: Source) { lock.lock(); ready.removeAll { $0.source == source }; lock.unlock() }
    func take(_ limit: Int) -> [Ready] {
        lock.lock(); defer { lock.unlock() }
        let n = min(limit, ready.count)
        let out = Array(ready.prefix(n)); ready.removeFirst(n)
        return out
    }

    // ---- Downloading ----
    struct HttpError: Error { let status: Int }
    /// A body: from a saved region, else the HTTP cache or the network (the cache only
    /// with [offlineOnly], unless a region is downloading on this thread). On a region
    /// download's thread, 2xx bodies are kept in the region too.
    func fetch(_ url: URL) throws -> (Data, Int) {
        let text = url.absoluteString
        // A saved region's file: kept until the region is deleted; looked at again weekly.
        let region = Thread.current.threadDictionary[TileLoader.REGION] as? RegionBatch
        // On a region download's thread a stored file joins that region (an edit or resume reuses it, nothing fetched).
        if let body = region?.fetched(text) { return (body, 200) }
        if let stored = offline.read(text) { region?.join(text); note(TileLoader.millis() + 7 * 86_400_000); return (stored, 200) }
        var request = EsriImagery.request(url)
        if offlineOnly && region == nil { request.cachePolicy = .returnCacheDataDontLoad }
        else if dataSaving && region == nil && DataSaver.tile(text) { request.cachePolicy = .returnCacheDataElseLoad }
        // An imagery tile no longer wanted gives its place up at once, not when its request
        // times out (20 s on a weak signal, with tiles already on the phone waiting behind it).
        let job = Thread.current.threadDictionary[TileLoader.JOB] as? Operation
        if job?.isCancelled == true { throw Cancelled() }
        let hadCached = session.configuration.urlCache?.cachedResponse(for: request) != nil
        // A region download keeps under the map server's request limit (its network requests:
        // a file already in the HTTP cache does not count, as Android's networkStarts).
        if region != nil && !hadCached { downloadState.pace() }
        let done = DispatchSemaphore(value: 0)
        var result: (Data, Int)?, failure: Error?, headers: [String: String] = [:]
        let fetchStarted = CACurrentMediaTime()
        let keyed = EsriImagery.keyed(text)
        let task = (region == nil ? session : lane()).dataTask(with: request) { data, response, error in
            if let e = error { failure = e } else {
                let http = response as? HTTPURLResponse
                result = (data ?? Data(), http?.statusCode ?? 0)
                for (k, v) in http?.allHeaderFields ?? [:] { if let k = k as? String, let v = v as? String { headers[k] = v } }
            }
            done.signal()
        }
        if region != nil { task.priority = URLSessionTask.lowPriority }
        task.resume()
        if let job = job {
            while done.wait(timeout: .now() + 0.05) == .timedOut { if job.isCancelled { task.cancel(); done.wait(); throw Cancelled() } }
        } else { done.wait() }
        httpMetrics.record(status: failure == nil ? result?.1 : nil, bytes: result?.0.count ?? 0, millis: Int64((CACurrentMediaTime() - fetchStarted) * 1000), fromCache: hadCached)
        if let f = failure { throw f }
        guard let r = result else { throw HttpError(status: 0) }
        // The Esri key refused (expired, revoked or restricted): again with the public address.
        if keyed && EsriImagery.rejection(status: r.1, contentType: headers.first { $0.key.lowercased() == "content-type" }?.value) {
            EsriImagery.refuse(); return try fetch(url)
        }
        let now = TileLoader.millis()
        note(HttpFreshness.deadline(headers, received: now, now: now))
        if r.1 >= 400 && r.1 != 404 { logRefusal(url, r.1, r.0, headers) }
        if let batch = region, (200...299).contains(r.1) { batch.add(text, r.0) }
        if CacheCoverage.parse(text) != nil && (200...299).contains(r.1) { noteStored(text) }
        return r
    }

    /// One NZ Topo tile for the recording's Lock Screen map (CardMapImage), as the map would show
    /// it or else from the other printed map; [local]: only what is on the phone. Blocking.
    func cardTile(_ z: Int, _ x: Int, _ y: Int, _ local: Bool) -> Data? {
        let own = TopoLayers.layer(z, settings.topoSwitch, density)
        if !local {
            if offlineOnly { return nil }
            guard let r = try? fetch(linz(own, TileId(z, x, y), "webp")), (200...299).contains(r.1) else { return nil }
            return r.0
        }
        for layer in [own, own == TopoLayers.TOPO50 ? TopoLayers.TOPO250 : TopoLayers.TOPO50] {
            let url = linz(layer, TileId(z, x, y), "webp")
            if let stored = offline.read(url.absoluteString) { return stored }
            if let kept = session.configuration.urlCache?.cachedResponse(for: EsriImagery.request(url)), (kept.response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) == true { return kept.data }
        }
        return nil
    }
    private var refusals = 0
    /// A server's refusal, logged (the first 30): host and path without the query (it
    /// holds the key), and the start of the answer with any copy of the key masked.
    private func logRefusal(_ url: URL, _ status: Int, _ body: Data, _ headers: [String: String]) {
        lock.lock(); refusals += 1; let n = refusals; lock.unlock()
        if n > 30 { return }
        var text = String(decoding: body.prefix(300), as: UTF8.self).replacingOccurrences(of: "\n", with: " ")
        if !key.isEmpty { text = text.replacingOccurrences(of: key, with: "<key>") }
        let type = headers.first { $0.key.lowercased() == "content-type" }?.value ?? "?"
        NSLog("Razorback: HTTP %d from %@%@ (%@): %@", status, url.host ?? "?", url.path, type, text)
    }
    /// The automatic disk cache's size in MiB (saved regions are separate and kept).
    /// Layers > Advanced: the automatic disk cache, AutomaticCacheBudget.DEFAULT_MIB unless changed.
    var automaticCacheMiB: Int { (preferences.object(forKey: "automaticCacheMiB") as? Int ?? AutomaticCacheBudget.DEFAULT_MIB).coerceIn(0, 1000) }
    func automaticCacheMiB(_ value: Int) { preferences.set(value.coerceIn(0, 1000), forKey: "automaticCacheMiB") }
    /// What the loader is doing now (Layers > Advanced > Loading diagnostics).
    func loadingDiagnostics() -> String {
        lock.lock()
        let terrainJobs = jobs.keys.filter { $0.geometry }.count, imageJobs = jobs.count - terrainJobs
        let waiting = ready.count, failing = failures.values.filter { $0 > Date() }.count, rasters = decoded.count
        lock.unlock()
        let cache = session.configuration.urlCache
        let disk = (cache?.currentDiskUsage ?? 0) / 1_048_576, memory = (cache?.currentMemoryUsage ?? 0) / 1_048_576
        var lines = ["Loading: \(terrainJobs) terrain · \(imageJobs) imagery", "Ready to upload: \(waiting)", "Waiting to retry: \(failing)",
                     "Elevation rasters in memory: \(rasters)", "HTTP cache: \(disk) MB on disk · \(memory) MB in memory",
                     "Imagery: \(settings.base.rawValue) · detail \(imageryDetail) · terrain detail \(terrainDetail)",
                     "Downloaded maps only: \(offlineOnly ? "on" : "off")", "Region download: \(downloadState.running ? "running" : "idle")"]
        lines.append("Stored tiles recorded: \(storedIndex.count)")
        lines.append("Download jobs: moving \(limits.moving) · still \(limits.stationary) · background \(limits.background) · running now \(work.operationCount)")
        lines.append("HTTP: \(httpMetrics.summary)")
        lines.append("RAM tiles: \(ramTiles.count) · \(ramTiles.bytes / 1_048_576) MB of \(ramCacheMiB / 2) MB · decoded elevation \(decodedLimit) at most")
        lines.append("Prepared terrain: \(preparedTerrain.summary)")
        lines.append("Prepared imagery: \(preparedImages.summary)")
        lock.lock(); let idle = warm.count; lock.unlock()
        lines.append("Idle preparation: \(idle) loading · parents \(parentPreload ? "on" : "off") · ahead \(prepareAhead ? "on" : "off")\(powerSaving ? " · paused (power saving)" : "")")
        return lines.joined(separator: "\n")
    }

    // ---- Overlay downloads (TileLoader.layerBody, vectorUrl, warm) ----
    /// LINZ's topographic vector tiles (the map's own tracks, huts, names...).
    func vectorUrl(_ z: Int, _ x: Int, _ y: Int) -> String { "https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/3857/\(z)/\(x)/\(y).pbf?api=\(key)" }
    /// An overlay download through the map's HTTP cache: [done] (on any thread) with the
    /// body of a 2xx answer, else nil. [rank]: lower first (map tiles in view order, then
    /// DOC's pages). Returns its cancel.
    func layerFetch(_ url: String, _ rank: Int, _ done: @escaping (Data?) -> Void) -> () -> Void {
        guard let u = URL(string: url) else { done(nil); return {} }
        let lock = NSLock()
        var cancelled = false, task: URLSessionDataTask?
        // Saved regions first (off the caller's thread: a database read).
        offlineReads.async { [weak self] in
            guard let self = self else { done(nil); return }
            if let stored = self.offline.read(url) { done(stored); return }
            var request = EsriImagery.request(u)
            if self.offlineOnly { request.cachePolicy = .returnCacheDataDontLoad }
            let t = self.session.dataTask(with: request) { data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                done(error == nil && (200...299).contains(status) ? data : nil)
            }
            t.priority = rank < 2 ? URLSessionTask.highPriority : rank < 64 ? URLSessionTask.defaultPriority : URLSessionTask.lowPriority
            lock.lock(); let stop = cancelled; if !stop { task = t }; lock.unlock()
            if stop { done(nil) } else { t.resume() }
        }
        return { lock.lock(); cancelled = true; let t = task; lock.unlock(); t?.cancel() }
    }
    private let offlineReads = DispatchQueue(label: "RazorbackOfflineReads", qos: .userInitiated, attributes: .concurrent)
    /// Opens connections to [origins] ahead of a tap's request (a HEAD each).
    func warm(_ origins: [String]) {
        if offlineOnly { return }
        for o in origins { guard let u = URL(string: o) else { continue }
            var r = URLRequest(url: u); r.httpMethod = "HEAD"; r.timeoutInterval = 10
            session.dataTask(with: r) { _, _, _ in }.resume() }
    }

    // ---- Track and route elevation (TileLoader.trackProfile) ----
    private let trackQueue = DispatchQueue(label: "RazorbackTrackProfile", qos: .userInitiated)
    private let trackLock = NSLock()
    private var trackRevision = 0
    private func sampleProfile(_ route: [Coordinate], _ fine: Bool, _ stale: @escaping () -> Bool, focus: RouteProfile.Bounds? = nil) -> RouteProfile.Result? {
        let plan = RouteProfile.plan(route, fine, fine ? focus : nil)
        var fetched: [TileId: DemSampling.Raster?] = [:]
        let fetchedLock = NSLock()
        let tiles = plan.tiles
        DispatchQueue.concurrentPerform(iterations: tiles.count) { i in
            if stale() { return }
            let r = try? self.raster(tiles[i])
            fetchedLock.lock(); fetched[tiles[i]] = .some(r); fetchedLock.unlock()
        }
        if stale() { return nil }
        let result = RouteProfile.sample(plan, fetched, { id in try? self.raster(id) }, stale)
        return stale() ? nil : result
    }
    /// A track's elevation: a quick pass, then 5 m samples ([callback]'s flag: final).
    /// The callback runs on the main thread; a newer request replaces this one.
    func trackProfile(_ points: [Coordinate], _ callback: @escaping ([NativeGeo.ProfilePoint], Bool) -> Void) {
        trackLock.lock(); trackRevision += 1; let revision = trackRevision; trackLock.unlock()
        let stale: () -> Bool = { [weak self] in guard let self = self else { return true }; self.trackLock.lock(); defer { self.trackLock.unlock() }; return self.trackRevision != revision }
        trackQueue.async { [weak self] in
            for fine in [false, true] {
                guard let self = self, let result = self.sampleProfile(points, fine, stale) else { return }
                DispatchQueue.main.async { if !stale() { callback(result.values, fine) } }
            }
        }
    }
    func cancelTrackProfile() { trackLock.lock(); trackRevision += 1; trackLock.unlock() }
    private let compareQueue = DispatchQueue(label: "RazorbackCompareProfile", qos: .userInitiated)
    /// Compare's profiles: 5 m samples along [points], one line at a time, cancelling neither
    /// the route's nor the track's profile. The callback runs on the main thread (empty: unread).
    func compareProfile(_ points: [Coordinate], _ callback: @escaping ([NativeGeo.ProfilePoint]) -> Void) {
        compareQueue.async { [weak self] in
            let values = self?.sampleProfile(points, true, { false })?.values ?? []
            DispatchQueue.main.async { callback(values) }
        }
    }
    /// A quick elevation pass along [points] for background work (saving a download's weather):
    /// blocking, so off the main thread; neither the route's nor the track's profile is cancelled.
    func profileNow(_ points: [Coordinate]) -> [NativeGeo.ProfilePoint]? { sampleProfile(points, false, { false })?.values }
    /// The route's elevation (TileLoader.profile): a quick preview first ([previewFirst]),
    /// then, with [detail], fine samples (finer still within [focus], the view). The
    /// callback (main thread) says whether the values are final. Neither cancels tracks'.
    private let profileQueue = DispatchQueue(label: "RazorbackRouteProfile", qos: .userInitiated)
    private var profileRevision = 0
    func profile(_ points: [Coordinate], _ detail: Bool, _ focus: RouteProfile.Bounds?, _ previewFirst: Bool = true, _ callback: @escaping ([NativeGeo.ProfilePoint], Bool) -> Void) {
        trackLock.lock(); profileRevision += 1; let revision = profileRevision; trackLock.unlock()
        let stale: () -> Bool = { [weak self] in guard let self = self else { return true }; self.trackLock.lock(); defer { self.trackLock.unlock() }; return self.profileRevision != revision }
        profileQueue.async { [weak self] in
            let stages: [Bool] = detail ? (previewFirst ? [false, true] : [true]) : [false]
            for fine in stages {
                guard let self = self, let result = self.sampleProfile(points, fine, stale, focus: focus) else { return }
                let final = fine || !detail
                DispatchQueue.main.async { if !stale() { callback(result.values, final) } }
            }
        }
    }
    func cancelProfile() { trackLock.lock(); profileRevision += 1; trackLock.unlock() }

    // ---- Terrain ----
    /// LINZ terrain-RGB: height = -10000 + (R·65536 + G·256 + B)·0.1 m; transparent: none.
    func demPixelsOf(_ data: Data) throws -> [Float] {
        let rgba = try ImageDecoder.rgba(data, 256, exact: true)
        var out = [Float](repeating: .nan, count: 65536)
        for i in 0..<65536 {
            let a = rgba[i * 4 + 3]
            if a == 0 { continue }
            let v = Int(rgba[i * 4]) << 16 | Int(rgba[i * 4 + 1]) << 8 | Int(rgba[i * 4 + 2])
            out[i] = Float(-10000 + Double(v) * 0.1)
        }
        return out
    }
    private func raster(_ id: TileId) throws -> DemSampling.Raster {
        lock.lock(); let old = decoded[id]; lock.unlock()
        // Decoded rasters are reused as long as they are held (at most 96, as before):
        // their freshness only decides whether what is built from them is kept on disk.
        // (Refetching stale ones halved the loading rate in CI: LINZ's elevation answers
        // carry short or no lifetimes, so every neighbouring mesh revalidated them.)
        if let o = old { note(o.until); return o.raster }
        // One decode per elevation tile at a time (SharedDecode.kt): a second asker waits for it.
        lock.lock()
        if let cached = decoded[id] { lock.unlock(); note(cached.until); return cached.raster }
        if let flight = rasterFlights[id] {
            lock.unlock()
            flight.done.wait()
            if let r = flight.raster { note(flight.until); return r }
            throw flight.error ?? HttpError(status: 0)
        }
        let flight = RasterFlight(); rasterFlights[id] = flight
        lock.unlock()
        defer { lock.lock(); rasterFlights[id] = nil; lock.unlock(); flight.done.signal(count: Int.max / 2) }
        do {
            let (result, until) = try collecting { try decodeRaster(id) }
            flight.raster = result; flight.until = until
            lock.lock()
            if decoded.updateValue((result, until), forKey: id) == nil { decodedOrder.append(id) }
            while decodedOrder.count > decodedLimit { decoded[decodedOrder.removeFirst()] = nil }
            lock.unlock()
            return result
        } catch { flight.error = error; throw error }
    }
    /// A decode in progress, for those who ask for the same tile meanwhile.
    final class RasterFlight {
        let done = Gate(); var raster: DemSampling.Raster?; var until: Int64 = 0; var error: Error?
    }
    /// Opened once; every waiter, before or after, passes.
    final class Gate {
        private let condition = NSCondition(); private var open = false
        func wait() { condition.lock(); while !open { condition.wait() }; condition.unlock() }
        func signal(count: Int) { condition.lock(); open = true; condition.broadcast(); condition.unlock() }
    }
    private var rasterFlights: [TileId: RasterFlight] = [:]
    private func decodeRaster(_ id: TileId) throws -> DemSampling.Raster {
        let (body, status) = try fetch(linz("elevation", id, "png"))
        if status != 200 && status != 404 { throw HttpError(status: status) }
        if status == 404 && id.z == 0 { throw HttpError(status: 404) }
        let result: DemSampling.Raster
        if status == 404 { result = try raster(TileId(id.z - 1, id.x / 2, id.y / 2)) }
        else {
            var pixels = try demPixelsOf(body)
            if pixels.contains(where: { !$0.isFinite }) {
                precondition(id.z > 0)
                let coarse = try raster(TileId(id.z - 1, id.x / 2, id.y / 2))
                for y in 0..<256 { for x in 0..<256 where !pixels[y * 256 + x].isFinite {
                    pixels[y * 256 + x] = DemSampling.sample(coarse, Double(id.x * 256 + x), Double(id.y * 256 + y), id.z)
                } }
            }
            result = DemSampling.Raster(id, pixels)
        }
        return result
    }
    private func geometry(_ id: TileId, _ op: Operation) throws -> Data {
        if !settings.needsElevation() { return Data(count: 129 * 129 * 4) }
        if let stored = preparedTerrain.get(id, now: TileLoader.millis(), acceptExpired: offlineOnly) { return stored }
        let (data, until) = try collecting { try buildGeometry(id, op) }
        keepPrepared(preparedTerrain, id, data, "", until)
        return data
    }
    private func buildGeometry(_ id: TileId, _ op: Operation) throws -> Data {
        // Every independent input admitted before the CPU work (GeometryInputPipeline.kt):
        // the tile's own elevation first, a provisional interior from it, then the rim
        // tiles together rather than one after another.
        let sz = DemSampling.terrainSourceZoom(id.z), shift = id.z - sz
        let centre = TileId(sz, id.x >> shift, id.y >> shift)
        let main = try raster(centre)
        if op.isCancelled { throw Cancelled() }
        offerInterior(id, main)
        let rim = DemSampling.footprint(id.z, id.x, id.y, sz).filter { $0 != centre }
        if rim.count > 1 { DispatchQueue.concurrentPerform(iterations: rim.count) { i in if !op.isCancelled { _ = try? self.raster(rim[i]) } } }
        if op.isCancelled { throw Cancelled() }
        let heights = try DemSampling.terrainMesh(id.z, id.x, id.y, { if op.isCancelled { throw Cancelled() } }) { try self.raster($0) }
        var data = Data(capacity: 129 * 129 * 4 + 16)
        heights.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        var nan = Double.nan.bitPattern.littleEndian
        withUnsafeBytes(of: &nan) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &nan) { data.append(contentsOf: $0) }
        _ = data.withUnsafeMutableBytes { b in rl_terrain_profile(b.baseAddress!.assumingMemoryBound(to: UInt8.self), b.count) }
        return data
    }

    // ---- Progressive terrain (TileLoader.interiorProgress) ----
    /// A provisional interior for a terrain tile (its token and packet), or its
    /// withdrawal (nil packet): the renderer shows it until the whole mesh arrives. Any thread.
    var onInterior: (TileId, Int64, [UInt8]?) -> Void = { _, _, _ in }
    /// The wanted tiles' ranks and what the renderer shows, as of the last request.
    private var ranks: [Source: Int] = [:]
    private var coverageProbe: (Source, Bool) -> Bool = { _, _ in false }
    private var interiorOwners: [TileId: Int64] = [:], interiorToken: Int64 = 0
    /// Layers > Advanced: rough terrain from a tile's own elevation while its rim loads.
    func progressiveTerrain(_ enabled: Bool) {
        mapSettings.progressiveTerrain(enabled)
        if enabled { return }
        lock.lock(); let owners = interiorOwners; interiorOwners.removeAll(); lock.unlock()
        for (id, token) in owners { onInterior(id, token, nil) }
    }
    /// Any nearby wanted terrain tile whose own elevation has arrived may show its
    /// measured interior while the neighbouring rim elevation is pending; the renderer
    /// keeps the rim with complete parent terrain. Only where something is shown already.
    private func offerInterior(_ id: TileId, _ main: DemSampling.Raster) {
        let state = settings
        guard mapSettings.progressiveTerrain, state.threeD, state.needsElevation(), (1...19).contains(id.z), main.id.z == id.z - 1 else { return }
        lock.lock(); let rank = ranks[Source(id: id, geometry: true)], probe = coverageProbe; lock.unlock()
        guard let r = rank, ProgressiveTerrain.eligibleRank(r),
              probe(Source(id: id, geometry: true), true), probe(Source(id: id, geometry: false), true) else { return }
        lock.lock()
        guard interiorOwners.count < ProgressiveTerrain.MAX_STAGED, interiorOwners[id] == nil else { lock.unlock(); return }
        interiorToken += 1; let token = interiorToken; interiorOwners[id] = token
        lock.unlock()
        guard let patch = MeasuredInterior.sample(id.z, id.x, id.y, main) else { lock.lock(); interiorOwners[id] = nil; lock.unlock(); return }
        onInterior(id, token, patch.packet)
    }
    private func releaseInterior(_ id: TileId, withdraw: Bool) {
        lock.lock(); let token = interiorOwners.removeValue(forKey: id); lock.unlock()
        if withdraw, let t = token { onInterior(id, t, nil) }
    }

    // ---- Imagery ----
    /// Tiles blended from several sources (along the gap atlas's boundaries, and past
    /// zoom 18) are kept prepared; single-source tiles decode faster than a file reads.
    private func image(_ id: TileId) throws -> Data {
        // Stopped part way: a source that fell back to another must not be kept as the tile.
        func whole() throws -> Data {
            let rgba = Data(try imagery.loadRgba(id.z, id.x, id.y))
            if (Thread.current.threadDictionary[TileLoader.JOB] as? Operation)?.isCancelled == true { throw Cancelled() }
            return rgba
        }
        guard imagery.composed(id.z, id.x, id.y) else { return try whole() }
        let variant = settings.natural ? "natural" : "raw"
        if let stored = preparedImages.get(id, variant, now: TileLoader.millis(), acceptExpired: offlineOnly) { return stored }
        let (rgba, until) = try collecting { try whole() }
        if variant == (settings.natural ? "natural" : "raw") && settings.base == .LINZ { keepPrepared(preparedImages, id, rgba, variant, until) }
        return rgba
    }
    /// Reads the imagery catalogues in the background (Android's imageryReady).
    func prepare() { work.addOperation { [weak self] in self?.imagery.initialize() } }
}

/// Image bytes to 256×256 RGBA with premultiplied alpha (PixelPacking.rgbaOwned's layout).
enum ImageDecoder {
    struct Failure: Error { let reason: String }
    /// [exact]: no colour conversion (elevation encoded in the colours): drawn in the
    /// image's own colour space.
    static func rgba(_ data: Data, _ size: Int, exact: Bool = false) throws -> [UInt8] {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { throw Failure(reason: "undecodable image") }
        let space = exact && image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let ok = out.withUnsafeMutableBytes { b -> Bool in
            guard let ctx = CGContext(data: b.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        if !ok { throw Failure(reason: "no drawing context") }
        return out
    }
}
