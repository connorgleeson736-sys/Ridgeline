import Foundation
import ImageIO
import CoreGraphics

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
    var density = 3.0
    let session: URLSession
    private let work = OperationQueue()
    private let lock = NSLock()
    private var jobs: [Source: Operation] = [:]
    private var failures: [Source: Date] = [:]
    private var decoded: [TileId: DemSampling.Raster] = [:], decodedOrder: [TileId] = []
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
        lock.lock(); for (_, op) in jobs { op.cancel() }; jobs.removeAll(); ready.removeAll(); failures.removeAll(); decoded.removeAll(); decodedOrder.removeAll(); lock.unlock()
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

    static let imageLimit = 96, geometryLimit = 48
    init(_ assets: AssetSource) {
        self.assets = assets
        let defaults = assets.data("map-defaults.json").flatMap { try? JSONObject(String(decoding: $0, as: UTF8.self)) }
        // The LINZ Basemaps key: Info.plist's LINZApiKey, set from the build's LINZ_API_KEY.
        key = (Bundle.main.object(forInfoDictionaryKey: "LINZApiKey") as? String ?? "").trimmingCharacters(in: .whitespaces)
        overviewBase = defaults?.optString("overviewUrl") ?? ""
        let config = URLSessionConfiguration.default
        // Layers > Advanced: the automatic disk cache's size (MiB; applies after a restart).
        let cacheMiB = (UserDefaults(suiteName: "tile-loader")?.object(forKey: "automaticCacheMiB") as? Int ?? 1000).coerceIn(0, 1000)
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: cacheMiB << 20, diskPath: "native-tiles")
        config.requestCachePolicy = .useProtocolCachePolicy
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        work.maxConcurrentOperationCount = 4
        work.qualityOfService = .userInitiated
    }
    func linz(_ kind: String, _ id: TileId, _ ext: String) -> URL {
        URL(string: "https://basemaps.linz.govt.nz/v1/tiles/\(kind)/WebMercatorQuad/\(id.z)/\(id.x)/\(id.y).\(ext)?" + (kind == "elevation" ? "pipeline=terrain-rgb&" : "") + "api=\(key)")!
    }

    // ---- Planning (main thread) ----
    /// The view's wanted tiles, ranked, from the renderer's plan.
    func plan(_ pose: CameraPose, _ width: Int, _ height: Int) -> [(Source, Int)] {
        var out: [(Source, Int)] = []
        for geometry in [true, false] {
            let limit = geometry ? TileLoader.geometryLimit : TileLoader.imageLimit
            let budget = max(16, limit * 3 / 4)
            let state = settings
            let topo = !geometry && state.base == .TOPO
            let target = topo ? TOPO_TARGET_PX / max(1.0, density) : DetailPolicy.target(geometry, geometry ? terrainDetail : imageryDetail)
            let maxZoom = geometry ? 22 : (state.base == .LINZ ? 19 : state.base == .TOPO ? TOPO_MAX_ZOOM : 18)
            var ids: [TileId] = []
            // A flat map: MapLibre's plane coverage (raster sources round the tile zoom).
            if !state.threeD, let flat = FlatSelection.plan(width, height, pose, target, topo ? max(budget, limit) : budget, maxZoom, roundZoom: !geometry) { ids = flat }
            else {
                var buffer = [UInt8](repeating: 0, count: 512 * 12)
                let count = buffer.withUnsafeMutableBufferPointer { b in
                    rl_plan_focused(Int32(width), Int32(height), pose.longitude, pose.latitude, pose.zoom, pose.bearing, pose.pitch, pose.elevation,
                                    Int32(budget), target, Int32(maxZoom), 1.0, .nan, .nan, .nan, b.baseAddress, b.count)
                }
                let r = ByteReader(buffer)
                for i in 0..<Int(max(0, count)) { ids.append(TileId(Int(r.int(at: i * 12)), Int(r.int(at: i * 12 + 4)), Int(r.int(at: i * 12 + 8)))) }
            }
            if ids.isEmpty { continue }
            let ranked = SourceDemand.bounded(ids, limit)
            for (id, rank) in ranked { out.append((Source(id: id, geometry: geometry), rank)) }
            for id in SourceDemand.backdrop(ranked) where !out.contains(where: { $0.0 == Source(id: id, geometry: geometry) }) { out.append((Source(id: id, geometry: geometry), 0)) }
        }
        return out
    }
    /// Starts the wanted tiles not resident or loading; cancels the rest.
    func request(_ wanted: [(Source, Int)], resident: (Source) -> Bool) {
        let wantedSet = Set(wanted.map { $0.0 })
        lock.lock(); defer { lock.unlock() }
        for (source, op) in jobs where !wantedSet.contains(source) { op.cancel(); jobs[source] = nil }
        let now = Date()
        for (source, rank) in wanted.sortedBy({ $0.1 }) {
            if jobs[source] != nil || resident(source) { continue }
            if let retry = failures[source], retry > now { continue }
            let op = BlockOperation()
            op.queuePriority = rank < 8 ? .veryHigh : rank < 64 ? .high : .normal
            op.addExecutionBlock { [weak self, weak op] in
                guard let self = self, let op = op, !op.isCancelled else { return }
                self.load(source, op)
            }
            jobs[source] = op
            work.addOperation(op)
        }
    }
    private func load(_ source: Source, _ op: Operation) {
        do {
            let bytes = source.geometry ? try geometry(source.id, op) : try image(source.id)
            lock.lock(); jobs[source] = nil; failures[source] = nil
            if !op.isCancelled { ready.append(Ready(source: source, bytes: bytes)) }
            lock.unlock()
            onReady()
        } catch {
            lock.lock(); jobs[source] = nil; failures[source] = Date().addingTimeInterval(5); lock.unlock()
            NSLog("Razorback: tile %@ %@ failed: %@", source.geometry ? "terrain" : "image", source.id.description, "\(error)")
        }
    }
    /// The map's style changed (TileLoader.changeMapStyle): work for the old terrain or
    /// imagery is dropped. Returns whether the terrain and the imagery start again.
    func changeMapStyle(_ before: MapSettings.State, _ after: MapSettings.State) -> (geometry: Bool, images: Bool) {
        let geometry = before.threeD != after.threeD || before.needsElevation() != after.needsElevation()
        let images = before.base != after.base || before.natural != after.natural || (after.base == .TOPO && before.topoSwitch.bitPattern != after.topoSwitch.bitPattern)
        lock.lock()
        for (source, op) in jobs where source.geometry ? geometry : images { op.cancel(); jobs[source] = nil }
        ready.removeAll { $0.source.geometry ? geometry : images }
        failures.removeAll()
        lock.unlock()
        return (geometry, images)
    }
    /// Finished tiles, oldest first.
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
        if let stored = offline.read(text) { return (stored, 200) }
        let region = Thread.current.threadDictionary[TileLoader.REGION] as? RegionBatch
        var request = URLRequest(url: url)
        if offlineOnly && region == nil { request.cachePolicy = .returnCacheDataDontLoad }
        // A region download keeps under the map server's request limit.
        if region != nil { downloadState.pace() }
        let done = DispatchSemaphore(value: 0)
        var result: (Data, Int)?, failure: Error?
        let task = session.dataTask(with: request) { data, response, error in
            if let e = error { failure = e } else { result = (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0) }
            done.signal()
        }
        if region != nil { task.priority = URLSessionTask.lowPriority }
        task.resume()
        done.wait()
        if let f = failure { throw f }
        guard let r = result else { throw HttpError(status: 0) }
        if let batch = region, (200...299).contains(r.1) { batch.add(text, r.0) }
        if CacheCoverage.parse(text) != nil && (200...299).contains(r.1) { noteStored(text) }
        return r
    }

    /// The automatic disk cache's size in MiB (saved regions are separate and kept).
    var automaticCacheMiB: Int { (preferences.object(forKey: "automaticCacheMiB") as? Int ?? 1000).coerceIn(0, 1000) }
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
            var request = URLRequest(url: u)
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
        if let o = old { return o }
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
        lock.lock(); decoded[id] = result; decodedOrder.append(id)
        while decodedOrder.count > 96 { decoded[decodedOrder.removeFirst()] = nil }
        lock.unlock()
        return result
    }
    private func geometry(_ id: TileId, _ op: Operation) throws -> Data {
        if !settings.needsElevation() { return Data(count: 129 * 129 * 4) }
        let heights = try DemSampling.terrainMesh(id.z, id.x, id.y, { if op.isCancelled { throw Cancelled() } }) { try self.raster($0) }
        var data = Data(capacity: 129 * 129 * 4 + 16)
        heights.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: $0.count * 4)) }
        var nan = Double.nan.bitPattern.littleEndian
        withUnsafeBytes(of: &nan) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &nan) { data.append(contentsOf: $0) }
        _ = data.withUnsafeMutableBytes { b in rl_terrain_profile(b.baseAddress!.assumingMemoryBound(to: UInt8.self), b.count) }
        return data
    }

    // ---- Imagery ----
    private func image(_ id: TileId) throws -> Data { Data(try imagery.loadRgba(id.z, id.x, id.y)) }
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
