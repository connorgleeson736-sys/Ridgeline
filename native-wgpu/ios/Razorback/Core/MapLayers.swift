import Foundation

/// The map's overlays (MapLayers.kt): LINZ topographic vector tiles in view (tracks,
/// huts, names, contours...), styled as the Capacitor app's style and packed as line
/// groups and labels for the renderer; DOC's walks naming tracks, hunting permit areas,
/// the imagery boundary, Te Araroa (its line, stops, places and painted name), and the
/// queries taps and the planner make (tracks, huts, walk routes, track following).
///
/// All state lives on one serial queue ([worker]); the platform parts are injected
/// (downloads, the renderer's tile plan, the label atlas and the name's font), so this
/// runs and is tested on Linux as well.
final class MapLayers {
    /// The map view as last drawn (set on the main thread).
    struct ViewState: Equatable {
        var pose = CameraPose()
        /// The view in pixels and pixels per point.
        var width = 0, height = 0
        var scale = 1.0
        var gesture = false
        var powerSaving = false
    }
    /// What the renderer draws: line groups and the label atlas.
    final class Batch { let lines: [LineGroup]; let atlas: LabelAtlas
        init(_ lines: [LineGroup], _ atlas: LabelAtlas) { self.lines = lines; self.atlas = atlas }
    }
    struct Dependencies {
        /// Starts a download (rank: lower first); [done] with the body of a 2xx answer, else nil. Returns a cancel.
        var fetch: (_ url: String, _ rank: Int, _ done: @escaping (Data?) -> Void) -> () -> Void
        var vectorUrl: (Int, Int, Int) -> String
        /// Opens connections to these origins ahead of use.
        var warm: ([String]) -> Void = { _ in }
        var settings: () -> MapSettings.State
        /// The renderer's tiles for a tilted 3D view (rl_plan_focused), in points.
        var plan: (ViewState, Int, Double, Int) -> [TileId]
        var atlas: ([TopographyStyle.Label]) -> LabelAtlas
        var nameFont: () -> PaintedName.Font?
        var assets: AssetSource
        /// Runs on the main thread.
        var post: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    }
    typealias R = MapLayerRules

    private final class Lru<K: Hashable, V> {
        private(set) var map: [K: V] = [:]; private(set) var order: [K] = []
        let capacity: Int
        init(_ capacity: Int) { self.capacity = capacity }
        subscript(_ k: K) -> V? {
            get { if let v = map[k] { touch(k); return v }; return nil }
            set { if let v = newValue { map[k] = v; touch(k); while order.count > capacity { map[order.removeFirst()] = nil } } else { map[k] = nil; order.removeAll { $0 == k } } }
        }
        func peek(_ k: K) -> V? { map[k] }
        func contains(_ k: K) -> Bool { map[k] != nil }
        private func touch(_ k: K) { if let i = order.firstIndex(of: k) { order.remove(at: i) }; order.append(k) }
        func removeAll() { map = [:]; order = [] }
        var values: [V] { order.compactMap { map[$0] } }
        var count: Int { map.count }
    }
    private struct StyleKey: Hashable { let state: MapSettings.State; let zoom: Double; let tileZoom: Int; let doc: Int64 }
    private final class Styled { let output: TopographyStyle.Output; var groups: [[Double]: LineGroup] = [:]; init(_ o: TopographyStyle.Output) { output = o } }
    /// [mask]: source layers decoded so far. A zoom that enables another layer decodes only that layer.
    private final class Tile {
        let body: [UInt8]; let stamp: Int; var mask: Set<String>; var features: [VectorTile.Feature]
        let walkLabels = Lru<StyleKey, [TopographyStyle.Label]>(R.STYLES_PER_TILE)
        var marked: [VectorTile.Feature]?; var markedRevision: Int64 = -1
        let styles = Lru<StyleKey, Styled>(R.STYLES_PER_TILE)
        init(_ body: [UInt8], _ stamp: Int, _ mask: Set<String>, _ features: [VectorTile.Feature]) { self.body = body; self.stamp = stamp; self.mask = mask; self.features = features }
    }

    let worker = DispatchQueue(label: "RazorbackCartography", qos: .userInitiated)
    private let routeJobs = DispatchQueue(label: "RazorbackWalkRoutes", qos: .utility)
    private let deps: Dependencies
    private let style: TopographyStyle
    let placement = LabelPlacement()
    /// Results for the map view (main thread).
    var onBatch: (Batch) -> Void = { _ in }
    var onPlacement: (LabelAtlas, [UInt8]) -> Void = { _, _ in }

    private let stateLock = NSLock()
    private var viewState = ViewState()
    func update(_ state: ViewState) { stateLock.lock(); viewState = state; stateLock.unlock() }
    private var view: ViewState { stateLock.lock(); defer { stateLock.unlock() }; return viewState }

    private var tiles: [TileId: Tile] = [:], tileOrder: [TileId] = []
    /// Prepared tiles kept after they leave the view (decoded, styled, packed).
    private let cachedTiles: Int
    private var stamps = 0
    private var retry: [TileId: Double] = [:]
    private var current: [TileId] = []
    private var leases: [TileId: () -> Void] = [:]
    private var leaseStarted: [TileId: Int64] = [:]
    private var staleReleases = 0, refused = 0
    private var leaseWatch = false
    private var lastPublishAt = 0.0, lastSelectionAt = 0.0
    private var timerPending = false, publicationPending = false, retryWakePending = false
    private var closed = false, active = true
    private var lastKey: PublishKey?
    private var lastLabels: [TopographyStyle.Label] = []
    private var atlas = LabelAtlas.empty()
    private var lastGroups: [LineGroup] = []
    private var borderGroups: [TileId: LineGroup] = [:]
    private var boundary: BoundaryIndex?
    private(set) var diagnostics = "Map layers: waiting for view"
    private var decoded = 0
    private var displayState: MapSettings.State

    init(_ deps: Dependencies, memoryGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)) throws {
        self.deps = deps
        guard let json = deps.assets.data("topography-style.json") else { throw CocoaError(.fileNoSuchFile) }
        style = try TopographyStyle(String(decoding: json, as: UTF8.self))
        cachedTiles = memoryGB <= 2.2 ? 8 : memoryGB <= 3.2 ? 24 : memoryGB <= 4.2 ? 40 : 64
        displayState = deps.settings()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let data = deps.assets.data("search/printed-names.txt") else { return }
            let names = PrintedNames(String(decoding: data, as: UTF8.self))
            guard let self = self else { return }
            self.placedLock.lock(); self.printedNames = names; self.placedLock.unlock()
        }
    }
    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    private static func millis() -> Int64 { Int64(now() * 1000) }
    private func later(_ seconds: Double, _ body: @escaping () -> Void) { worker.asyncAfter(deadline: .now() + max(0.001, seconds), execute: body) }

    // ---- The tile cache ----
    private func setTile(_ id: TileId, _ tile: Tile) { if tiles[id] == nil { tileOrder.append(id) }; tiles[id] = tile }
    /// Marks [keep] most recently used and drops the least recently used others beyond the cache size.
    private func trimTiles(_ keep: Set<TileId>) {
        let kept = tileOrder.filter { keep.contains($0) }
        tileOrder = tileOrder.filter { !keep.contains($0) } + kept
        var excess = tiles.count - tiles.keys.filter { keep.contains($0) }.count - cachedTiles
        var i = 0
        while excess > 0 && i < tileOrder.count {
            let id = tileOrder[i]
            if !keep.contains(id) { tileOrder.remove(at: i); tiles[id] = nil; excess -= 1 } else { i += 1 }
        }
    }

    // ---- Downloads ----
    private func releaseAll() {
        for (_, cancel) in leases { cancel() }
        leases.removeAll(); leaseStarted.removeAll(); releaseHunting(); releaseDoc()
    }
    /// Releases overlay downloads outstanding too long, then refills the slots.
    private func releaseStale() {
        leaseStarted = leaseStarted.filter { leases[$0.key] != nil }
        for id in R.staleLeases(leaseStarted, MapLayers.millis()) {
            guard let cancel = leases.removeValue(forKey: id) else { continue }
            cancel(); leaseStarted[id] = nil; retry[id] = nil; staleReleases += 1
        }
    }
    private func watchLeases() {
        if closed || leases.isEmpty || leaseWatch { return }
        leaseWatch = true
        later(5) { [weak self] in guard let self = self else { return }; self.leaseWatch = false; self.releaseStale(); self.pump(); self.watchLeases() }
    }
    /// A download whose result comes back on the worker queue.
    private func get(_ url: String, _ rank: Int, _ done: @escaping (Data?) -> Void) -> () -> Void {
        deps.fetch(url, rank) { [weak self] data in self?.worker.async { done(data) } }
    }

    // ---- Label placement ----
    private struct Projection { let revision: Int64; let atlas: LabelAtlas; let positions: [Float]; let width: Int; let height: Int; let scale: Float }
    private let projectionLock = NSLock()
    private var projectionRevision: Int64 = 0
    private var pendingProjection: Projection?
    private var placementQueued = false
    private var lastPlacementAt = 0.0
    /// The map view projected the atlas' names (main thread): placed in the background.
    func projected(_ atlas: LabelAtlas, _ positions: [Float], _ width: Int, _ height: Int, _ scale: Float) {
        projectionLock.lock()
        projectionRevision += 1
        pendingProjection = Projection(revision: projectionRevision, atlas: atlas, positions: positions, width: width, height: height, scale: scale)
        let start = !placementQueued; placementQueued = true
        projectionLock.unlock()
        if start { schedulePlacement() }
    }
    private func schedulePlacement() {
        let wait = view.powerSaving ? (R.POWER_PLACEMENT - (MapLayers.now() - lastPlacementAt)).coerceIn(0, R.POWER_PLACEMENT) : 0
        later(wait) { [weak self] in
            guard let self = self else { return }
            self.lastPlacementAt = MapLayers.now()
            self.projectionLock.lock(); let next = self.pendingProjection; self.pendingProjection = nil; self.projectionLock.unlock()
            if let p = next, !self.closed && self.active {
                let selection = self.placement.place(p.atlas, p.positions, p.width, p.height, p.scale)
                let tracks = self.trackRects(p, selection), huts = self.hutRects(p, selection)
                self.placedLock.lock(); self.placedTracks = tracks; self.placedHuts = huts; self.placedLock.unlock()
                self.deps.post { [weak self] in
                    guard let self = self else { return }
                    self.projectionLock.lock(); let latest = self.projectionRevision; self.projectionLock.unlock()
                    if !self.closed && self.active && latest == p.revision { self.onPlacement(p.atlas, selection) }
                }
            }
            self.projectionLock.lock()
            let again = self.pendingProjection != nil
            if !again { self.placementQueued = false }
            self.projectionLock.unlock()
            if again { self.schedulePlacement() }
        }
    }
    private struct Placed { let box: [Float]; let label: TopographyStyle.Label }
    private struct PlacedHut { let x: Float, y: Float; let box: [Float]; let name: String; let point: VectorTile.Point }
    private let placedLock = NSLock()
    private var placedTracks: [Placed] = []
    private var placedHuts: [PlacedHut] = []
    private func trackRects(_ p: Projection, _ selection: [UInt8]) -> [Placed] {
        var out: [Placed] = []
        for e in LabelPlacement.decode(selection) {
            guard let row = p.atlas.labels.getOrNull(e.index) else { continue }
            let key = row.label.key
            if !(key.hasPrefix(TopographyStyle.TRACK_LABELS + ":") || key.hasPrefix(TopographyStyle.HUT_LABELS + ":") || key.hasPrefix("te-araroa")) || e.index * 3 + 1 >= p.positions.count { continue }
            let x = p.positions[e.index * 3] + e.x * p.scale, y = p.positions[e.index * 3 + 1] + e.y * p.scale
            out.append(Placed(box: [x, y, x + row.width * p.scale, y + row.height * p.scale], label: row.label))
        }
        return out
    }
    private func hutRects(_ p: Projection, _ selection: [UInt8]) -> [PlacedHut] {
        func at(_ q: VectorTile.Point) -> Int64 { (Int64(floor(q.x * TopographyStyle.LABEL_GRID)) << 24) ^ Int64(floor(q.y * TopographyStyle.LABEL_GRID)) }
        var names: [Int64: String] = [:]
        for row in p.atlas.labels where row.label.key.hasPrefix(TopographyStyle.HUT_LABELS + ":") { names[at(row.label.point)] = row.label.text }
        var out: [PlacedHut] = []
        for e in LabelPlacement.decode(selection) {
            guard let row = p.atlas.labels.getOrNull(e.index) else { continue }
            let dot = row.label.key.hasPrefix(TopographyStyle.HUT_DOTS + ":")
            if !(dot || row.label.key.hasPrefix(TopographyStyle.HUT_LABELS + ":")) || e.index * 3 + 1 >= p.positions.count { continue }
            let named: String? = dot ? names[at(row.label.point)] : row.label.text
            guard let name = named else { continue }
            let px = p.positions[e.index * 3], py = p.positions[e.index * 3 + 1], x = px + e.x * p.scale, y = py + e.y * p.scale
            out.append(PlacedHut(x: px, y: py, box: [x, y, x + row.width * p.scale, y + row.height * p.scale], name: name, point: row.label.point))
        }
        return out
    }
    /// The huts of the tiles in view on NZ Topo, whose own map draws them.
    private var printedHuts: [PlacedHut] = []
    private func hutsPrinted(_ zoom: Double) -> [PlacedHut] {
        var out: [PlacedHut] = []
        for t in tiles.values { for f in t.features where f.layer == "pois" {
            let bivouac = (f.properties["amenity"] as? String) == "bivouac"
            guard bivouac || (f.properties["building"] as? String) == "hut", let at = f.paths.first?.first else { continue }
            let name = ((f.properties["name"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            if name.isEmpty && zoom < 13 { continue }
            out.append(PlacedHut(x: 0, y: 0, box: [], name: name.isEmpty ? (bivouac ? "Bivouac" : "Hut") : name, point: at))
        } }
        return out
    }
    /// The printed hut under a tap: the map lies flat, so the tap's place is its place on the ground.
    private func printedHutAt(_ x: Double, _ y: Double) -> (String, Coordinate)? {
        let v = view
        guard let at = CameraMath.anchor(v.pose, v.width, v.height, v.scale, x, y) else { return nil }
        placedLock.lock(); let huts = printedHuts; placedLock.unlock()
        func away(_ h: PlacedHut) -> Double { hypot(h.point.x - at.mx, h.point.y - at.my) }
        guard let h = huts.minByOrNull(away), away(h) <= R.PRINTED_HUT_TAP_DP / (512.0 * pow(2.0, v.pose.zoom)) else { return nil }
        return (h.name, R.lonLat(h.point))
    }
    /// The names NZ Topo prints, once read.
    private var printedNames: PrintedNames?
    /// The hut or track name of NZ Topo's picture under a tap, while its Topo50 is the map shown.
    func printedNameAt(_ x: Double, _ y: Double) -> PrintedNames.Name? {
        let state = deps.settings(), v = view
        guard state.base == .TOPO else { return nil }
        let from = state.topoSwitch.isFinite ? state.topoSwitch : TopoLayers.defaultSwitch(v.scale)
        guard v.pose.zoom >= max(PrintedNames.MIN_ZOOM, Double(from)), let at = CameraMath.anchor(v.pose, v.width, v.height, v.scale, x, y) else { return nil }
        placedLock.lock(); let names = printedNames; placedLock.unlock()
        return names?.at(at.mx, at.my, v.pose.zoom, PrintedNames.TAP_DP)
    }
    /// The hut whose dot or name is under a tap (pixels), nearest dot first: its name and place.
    func hutAt(_ x: Double, _ y: Double) -> (String, Coordinate)? {
        if deps.settings().base == .TOPO { return printedHutAt(x, y) }
        let margin = R.HUT_TAP_DP * view.scale
        placedLock.lock(); let huts = placedHuts; placedLock.unlock()
        let hit = huts.filter { h in let r = h.box.map(Double.init)
            return hypot(Double(h.x) - x, Double(h.y) - y) <= margin || x >= r[0] - margin / 2 && x <= r[2] + margin / 2 && y >= r[1] - margin / 2 && y <= r[3] + margin / 2
        }.minByOrNull { hypot(Double($0.x) - x, Double($0.y) - y) }
        guard let h = hit else { return nil }
        return (h.name, R.lonLat(h.point))
    }
    /// The track, hut or trail name under a tap (pixels, with a finger's margin), nearest first.
    func labelAt(_ x: Double, _ y: Double) -> TopographyStyle.Label? {
        let margin = 10 * view.scale
        placedLock.lock(); let tracks = placedTracks; placedLock.unlock()
        return tracks.filter { t in let r = t.box.map(Double.init); return x >= r[0] - margin && x <= r[2] + margin && y >= r[1] - margin && y <= r[3] + margin }
            .minByOrNull { t in let r = t.box.map(Double.init); return hypot((r[0] + r[2]) / 2 - x, (r[1] + r[3]) / 2 - y) }?.label
    }

    // ---- Following the map's tracks ----
    /// Zoom-14 map tiles visited from [start] (loaded tiles reused, others fetched six at
    /// a time); [take] reads a tile and names more to visit. [done] runs on the worker
    /// once nothing is left, or after 15 s.
    private func visitTiles(_ start: [TileId], _ limit: Int, _ layers: Set<String> = ["streets"], _ take: @escaping (TileId, [VectorTile.Feature]) -> [TileId], _ done: @escaping () -> Void) {
        var queued = Set<TileId>(), pending: [TileId] = []
        for id in start.prefix(limit) where queued.insert(id).inserted { pending.append(id) }
        var inFlight = 0, finished = false
        func finish() { if !finished { finished = true; done() } }
        func visit() {
            if finished { return }
            while inFlight < 6 && !pending.isEmpty {
                let id = pending.removeFirst()
                if let cached = tiles[id], cached.mask.isSuperset(of: layers) {
                    for t in take(id, cached.features) where queued.count < limit && queued.insert(t).inserted { pending.append(t) }
                    continue
                }
                inFlight += 1
                _ = get(deps.vectorUrl(id.z, id.x, id.y), 1) { data in
                    inFlight -= 1
                    if !finished, let d = data, let features = try? VectorTile.decode([UInt8](d), id.z, id.x, id.y, layers) {
                        for t in take(id, features) where queued.count < limit && queued.insert(t).inserted { pending.append(t) }
                    }
                    visit()
                }
            }
            if inFlight == 0 && pending.isEmpty { finish() }
        }
        visit()
        // A request that never answers must not hold the summary back.
        later(15) { finish() }
    }
    private func lonLat(_ pieces: [[VectorTile.Point]]) -> [[Coordinate]] { pieces.map { $0.map(R.lonLat) } }
    /// The map's own line for the track named [name] through [at], followed from the
    /// tapped tile into each neighbour the track leaves through (at most TRACK_TILES).
    func trackLine(_ name: String, _ at: Coordinate, _ callback: @escaping ([[Coordinate]]) -> Void) {
        worker.async { [self] in
            let z = R.VECTOR_MAX_ZOOM, n = 1 << z
            let start = TileId(z, jint(floor((at.longitude + 180) / 360 * Double(n))).coerceIn(0, n - 1), jint(floor(CameraMath.mercatorY(at.latitude) * Double(n))).coerceIn(0, n - 1))
            var pieces: [[VectorTile.Point]] = []
            visitTiles([start], R.TRACK_TILES, ["streets"], { id, features in let (parts, next) = R.trackPieces(id, features, name); pieces += parts; return next }) {
                let out = self.lonLat(pieces); self.deps.post { if !self.closed { callback(out) } }
            }
        }
    }
    /// The map's own track pieces (with their names) along [corridor]: every zoom-14 tile
    /// it crosses, each piece mostly within 40 m of it.
    func alongLine(_ corridor: [[Coordinate]], _ callback: @escaping ([(String, [Coordinate])]) -> Void) {
        worker.async { [self] in
            guard let line = DocWalks.lines([DocTracks.WalkLine("", 0, corridor)]).first else { deps.post { callback([]) }; return }
            let z = R.VECTOR_MAX_ZOOM, n = Double(1 << z)
            var ids: [TileId] = [], seen = Set<TileId>()
            for p in line.paths where p.count > 1 { for i in 1..<p.count {
                let a = p[i - 1], b = p[i], steps = max(1, Int(ceil(hypot(b.x - a.x, b.y - a.y) * n * 4)))
                for k in 0...steps { let t = Double(k) / Double(steps)
                    let id = TileId(z, Int(floor((a.x + (b.x - a.x) * t) * n)), Int(floor((a.y + (b.y - a.y) * t) * n)))
                    if seen.insert(id).inserted { ids.append(id) } }
            } }
            let index = DocWalks.Index([line]); var pieces: [(String, [VectorTile.Point])] = []
            visitTiles(ids, R.WALK_TILES, ["streets"], { id, features in
                for f in features where f.layer == "streets" && f.properties["kind"] as? String == "track" {
                    for path in f.paths { for part in BoundaryIndex.clip(path, id.bounds) where part.count >= 2 {
                        let r = DocWalks.worldMeters(40.0, part[0].y); var hit = Set<Int>(); var near = 0
                        for p in part { hit.removeAll(); index.near(p.x, p.y, r, &hit); if !hit.isEmpty { near += 1 } }
                        if Double(near) >= Double(part.count) * 0.6 { pieces.append(((f.properties["name"] as? String) ?? "", part)) }
                    } }
                }
                return []
            }) { let out = pieces.map { ($0.0, $0.1.map(R.lonLat)) }; self.deps.post { if !self.closed { callback(out) } } }
        }
    }
    private var options: [String: WalkOptions.Choice] = [:]
    /// A walk's start and end options over the map's tracks within AREA_METERS of DOC's
    /// line [doc]: nil when DOC's legs give none or the area is too large. Main thread callback.
    func walkOptions(_ guid: String, _ legs: [DocPages.Leg], _ starts: [DocPages.Start], _ walk: String, _ time: String, _ doc: [[Coordinate]], _ callback: @escaping (WalkOptions.Choice?) -> Void) {
        worker.async { [self] in
            if let c = options[guid] { deps.post { if !self.closed { callback(c) } }; return }
            func finish(_ c: WalkOptions.Choice?) { worker.async { if let c = c { self.options[guid] = c } }; deps.post { if !self.closed { callback(c) } } }
            area(doc.flatMap { $0 }, R.AREA_METERS) { area in
                guard let area = area else { finish(nil); return }
                let places = PlaceSearch.get(self.deps.assets)
                let locate: (String, Coordinate) -> Coordinate? = { name, near in places?.locate(name, near, 15.0).map { Coordinate($0.longitude, $0.latitude) } }
                finish(WalkOptions.choose(legs, doc, area, locate) ?? WalkOptions.fromStarts(starts, walk, time, doc, area, locate))
            }
        }
    }
    /// [line] (a walk's, shorter than DOC states) continued to the natural ends of the
    /// map's tracks, or nil. Main thread callback.
    func extendWalk(_ line: [Coordinate], _ target: Double, _ callback: @escaping ([Coordinate]?) -> Void) {
        worker.async { [self] in
            area(line, (target - DocTracks.length(line)).coerceIn(500.0, 3000.0)) { area in
                let out = area.flatMap { WalkOptions.extend(line, $0, target) }
                self.deps.post { if !self.closed { callback(out) } }
            }
        }
    }
    /// DOC's walk followed the way its description tells it, or nil. Main thread callback.
    func followWalk(_ sections: [DocPages.Section], _ walk: String, _ distance: String, _ time: String, _ doc: [[Coordinate]], _ current: [Coordinate], _ callback: @escaping (WalkDirections.Result?) -> Void) {
        worker.async { [self] in
            area(doc.flatMap { $0 }, R.AREA_METERS) { area in
                var out: WalkDirections.Result?
                if let a = area, let box = a.box {
                    let places = (PlaceSearch.get(self.deps.assets)?.within(box) ?? []).map { ($0.kind, $0.name, Coordinate($0.longitude, $0.latitude)) }
                    out = WalkDirections.route(sections, walk, distance, time, doc, a, places, current)
                }
                self.deps.post { if !self.closed { callback(out) } }
            }
        }
    }
    /// A drawn route's next piece from [from] along the map's tracks to the track beside
    /// [to], or nil. Main thread callback.
    func followTracks(_ from: Coordinate, _ to: Coordinate, _ reach: Double, _ callback: @escaping ([Coordinate]?) -> Void) {
        worker.async { [self] in
            let margin = (NativeGeo.distance(from, to) * 0.35).coerceIn(400.0, 3000.0)
            area([from, to], margin, R.FOLLOW_ZOOMS, follow: true) { area in
                let out = area.flatMap { TrackFollow.route(from, to, $0.tracks, reach, roads: $0.ways, water: $0.water) }
                self.deps.post { if !self.closed { callback(out) } }
            }
        }
    }
    /// The tracks, walkable roads and rivers around [points] as one network, for dragging
    /// a route point along them. Main thread callback.
    func trackGraph(_ points: [Coordinate], _ around: Coordinate, _ callback: @escaping (TrackFollow.Graph?) -> Void) {
        worker.async { [self] in
            var span = 0.0
            for a in points { for b in points { span = max(span, NativeGeo.distance(a, b)) } }
            area(points, (span * 0.35).coerceIn(500.0, 3000.0), R.FOLLOW_ZOOMS, follow: true) { area in
                let graph = area.map { a in TrackFollow.Graph(a.tracks, a.ways, a.water) { DocTracks.meters($0, around) <= R.DRAG_SPLIT_METERS } }
                self.deps.post { if !self.closed { callback(graph) } }
            }
        }
    }
    /// A loop walk's [line] closed over the map's tracks, or nil. Main thread callback.
    func closeWalk(_ line: [Coordinate], _ target: Double, _ clockwise: Bool?, _ callback: @escaping ([Coordinate]?) -> Void) {
        worker.async { [self] in
            area(line, (target - DocTracks.length(line)).coerceIn(500.0, 3000.0)) { area in
                let out = area.flatMap { WalkOptions.closeLoop(line, $0, target, clockwise) }
                self.deps.post { if !self.closed { callback(out) } }
            }
        }
    }
    /// The map's tracks, aerial lifts and named peaks within [margin] metres of [points]
    /// (the first of [zooms] with at most AREA_TILES tiles, else nil), read on the
    /// walk-route queue: [done] runs there. [follow]: the walkable roads and rivers instead.
    private func area(_ points: [Coordinate], _ margin: Double, _ zooms: [Int] = [R.VECTOR_MAX_ZOOM], follow: Bool = false, _ done: @escaping (WalkOptions.Area?) -> Void) {
        guard !points.isEmpty, let z = R.areaZoom(points, margin, zooms) else { routeJobs.async { done(nil) }; return }
        let lat = points.sumOf { $0.latitude } / Double(points.count), dy = margin / 111_320.0, dx = dy / cos(lat * 0.017453292519943295)
        let n = Double(1 << z)
        let lons = points.map { $0.longitude }, lats = points.map { $0.latitude }
        let x0 = jint(floor((lons.min()! - dx + 180) / 360 * n)), x1 = jint(floor((lons.max()! + dx + 180) / 360 * n))
        let y0 = jint(floor(CameraMath.mercatorY(lats.max()! + dy) * n)), y1 = jint(floor(CameraMath.mercatorY(lats.min()! - dy) * n))
        var ids: [TileId] = []
        for x in x0...x1 { for y in y0...y1 { ids.append(TileId(z, x, y)) } }
        let box = [Double(x0) / n * 360 - 180, CameraMath.latitude(Double(y1 + 1) / n), Double(x1 + 1) / n * 360 - 180, CameraMath.latitude(Double(y0) / n)]
        let lists = follow ? WalkOptions.Lists(ways: true, water: true) : WalkOptions.Lists(roads: true)
        visitTiles(ids, R.AREA_TILES, follow ? WalkOptions.FOLLOW_LAYERS : WalkOptions.LAYERS, { id, features in WalkOptions.read(id, features, lists); return [] }) { [self] in
            routeJobs.async { done(WalkOptions.Area(lists.tracks, lifts: lists.lifts, peaks: lists.peaks, box: box, roads: lists.roads ?? [], ways: lists.ways ?? [], water: lists.water ?? [])) }
        }
    }

    // ---- Walk routes: each large DOC walk followed leg by leg over its DOC line ----
    typealias RouteCallback = (WalkRoutes.Route?, [DocPages.Section], [[Coordinate]], DocPages.Overview?) -> Void
    private final class RouteState { var done = false; var route: WalkRoutes.Route?; var sections: [DocPages.Section] = []; var paths: [[Coordinate]] = []; var overview: DocPages.Overview?; var waiting: [RouteCallback] = [] }
    private var routes: [String: RouteState] = [:]
    private var routeRevision: Int64 = 0
    private func docLine(_ guid: String) -> [[Coordinate]]? {
        for index in docTiles.values { if let l = index.lines.first(where: { $0.guid == guid }) { return lonLat(l.paths) } }
        return nil
    }
    /// DOC's walk [guid] as DOC describes it: its route (nil when DOC's page has no legs
    /// to follow) and its page sections. [page]: DOC's page link; [doc]: DOC's line when
    /// the map has not loaded it; [background]: for map names only. Main thread callback.
    func walkRoute(_ guid: String, _ page: String, doc: [[Coordinate]]? = nil, background: Bool = false, _ callback: @escaping RouteCallback = { _, _, _, _ in }) {
        worker.async { [self] in
            let state = routes[guid] ?? { let s = RouteState(); routes[guid] = s; return s }()
            if state.done { let r = state.route, sec = state.sections, ps = state.paths, o = state.overview; deps.post { if !self.closed { callback(r, sec, ps, o) } }; return }
            let first = state.waiting.isEmpty; state.waiting.append(callback)
            if !first { return }
            var lineUsed: [[Coordinate]] = []
            func finish(_ route: WalkRoutes.Route?, _ sections: [DocPages.Section]) {
                state.paths = lineUsed; state.route = route; state.sections = sections; state.done = true
                routeRevision += 1; docRevision += 1; lastKey = nil; schedulePublication()
                let waiting = state.waiting; state.waiting = []; let ps = lineUsed, o = state.overview
                deps.post { if !self.closed { for w in waiting { w(route, sections, ps, o) } } }
            }
            let rank = background ? R.BACKGROUND_RANK : 9
            func withLine(_ paths: [[Coordinate]]) {
                lineUsed = paths
                if !page.hasPrefix("https://") { finish(nil, []); return }
                _ = get(page, rank) { bytes in
                    let html = bytes.map { String(decoding: $0, as: UTF8.self) }
                    state.overview = html.map(DocPages.overview)
                    let sections = html.map(DocPages.parse) ?? []
                    let legs = DocPages.legs(sections)
                    if legs.isEmpty || paths.isEmpty { finish(nil, sections); return }
                    self.routeJobs.async {
                        let places = PlaceSearch.get(self.deps.assets)
                        let route = WalkRoutes.route(paths, legs) { name, near in places?.locate(name, near, 40.0).map { Coordinate($0.longitude, $0.latitude) } }
                        self.worker.async { finish(route, sections) }
                    }
                }
            }
            if let known = docLine(guid) ?? doc.flatMap({ $0.isEmpty ? nil : $0 }) { withLine(known) }
            else {
                // DOC's line, live; where DOC's service no longer has it, the copy bundled with the app.
                _ = get(DocTracks.lineUrl(guid), rank) { bytes in
                    let live = bytes.map { DocTracks.parseLines(String(decoding: $0, as: UTF8.self)) } ?? []
                    withLine(live.isEmpty ? WalkLines.get(self.deps.assets, guid) : live)
                }
            }
        }
    }
    /// Walks on DOC's lines but not in DOC's walk list (the Milford Track): their name,
    /// difficulty and time from their DOC page.
    private var pageInfos: [String: DocWalks.Info] = [:], pageInfoLoading = Set<String>(), pageInfoFailed = Set<String>()
    private var infosAll: [String: DocWalks.Info] = [:], infosKey: Int64 = -1
    private func infos() -> [String: DocWalks.Info] {
        let key = Int64(docInfos.count) * 100_003 + Int64(pageInfos.count)
        if key != infosKey { infosAll = docInfos.merging(pageInfos) { _, b in b }; infosKey = key }
        return infosAll
    }
    private func pageOf(_ guid: String) -> String { "https://www.doc.govt.nz/link/\(guid.replacingOccurrences(of: "-", with: "")).aspx" }
    private func loadPageInfos(_ index: DocWalks.Index) {
        if docInfos.isEmpty { return }
        for l in index.lines {
            if pageInfoLoading.count >= 3 { return }
            let guid = l.guid
            if docInfos[guid] != nil || pageInfos[guid] != nil || pageInfoLoading.contains(guid) || pageInfoFailed.contains(guid) { continue }
            pageInfoLoading.insert(guid)
            _ = get(pageOf(guid), R.BACKGROUND_RANK) { [self] bytes in
                pageInfoLoading.remove(guid)
                let o = bytes.map { DocPages.overview(String(decoding: $0, as: UTF8.self)) }
                if let o = o, !o.title.isBlank { pageInfos[guid] = DocWalks.Info(guid, o.title, o.difficulty, o.time, pageOf(guid)); docRevision += 1; lastKey = nil; schedulePublication() }
                else { pageInfoFailed.insert(guid) }
                loadPageInfos(index)
            }
        }
    }
    /// A DOC walk's name, difficulty, time and page (worker queue snapshot; any thread).
    func walkInfo(_ guid: String) -> DocWalks.Info? { worker.sync { docInfos[guid] ?? pageInfos[guid] } }
    /// The walk-line index used to name tracks: large walks by the walk itself, so side
    /// trips and extensions on DOC's line keep their own names.
    private var markIndexes: [TileId: (Int64, DocWalks.Index, DocWalks.Index)] = [:]
    private var namingRoutes = Set<String>()
    private func markIndex(_ id: TileId) -> DocWalks.Index? {
        guard let base = docTiles.peek(id) else { return nil }
        let all = infos(), stamp = routeRevision * 1_000_003 + Int64(all.count)
        if let m = markIndexes[id], m.0 == stamp && m.1 === base { return m.2 }
        var lines: [DocWalks.Line] = []
        for l in base.lines {
            guard let info = all[l.guid], info.large else { lines.append(l); continue }
            guard let state = routes[l.guid] else {
                // Two walks' pages at a time for names; the rest when those are in.
                if namingRoutes.count < R.NAMING_ROUTES && namingRoutes.insert(l.guid).inserted {
                    let guid = l.guid
                    walkRoute(guid, info.page.isBlank ? pageOf(guid) : info.page, background: true) { [weak self] _, _, _, _ in self?.worker.async { self?.namingRoutes.remove(guid) } }
                }
                continue
            }
            if !state.done { continue }
            let (walk, _) = WalkRoutes.extent(state.route, state.paths.isEmpty ? lonLat(l.paths) : state.paths, state.overview?.distance ?? "")
            lines.append(DocWalks.Line(l.guid, l.meters, l.paths, true))
            if !walk.isEmpty { lines += DocWalks.lines([DocTracks.WalkLine(l.guid, l.meters, walk)]) }
        }
        let index = DocWalks.Index(lines); markIndexes[id] = (stamp, base, index); return index
    }

    // ---- DOC walks for track names: the walk list once, then walk lines per zoom-10 data tile in view ----
    private var docInfos: [String: DocWalks.Info] = [:]
    private var docListLoading = false, docListRetry = 0.0
    private let docTiles = Lru<TileId, DocWalks.Index>(40)
    private var docLeases: [TileId: () -> Void] = [:]
    private var docRetry: [TileId: Double] = [:]
    private var docWanted: [TileId] = []
    private var docRevision: Int64 = 0
    private func releaseDoc() { for (_, c) in docLeases { c() }; docLeases.removeAll() }
    /// Whether tracks can be tapped: those drawn, or those printed on NZ Topo (whatever is ticked).
    private func tapTracks(_ state: MapSettings.State) -> Bool { state.base == .TOPO || state.tracks && state.overlays() }
    /// DOC's walks drawn as lines where the map's tracks are not yet (zoom 9 to 12).
    private func farTracks(_ state: MapSettings.State, _ zoom: Double) -> Bool { tapTracks(state) && zoom >= R.FAR_TRACKS_ZOOM && zoom < R.NEAR_TRACKS_ZOOM }
    private func dataTiles(_ view: [TileId], _ z: Int) -> [TileId] {
        var out: [TileId] = [], seen = Set<TileId>()
        for id in view {
            if id.z >= z { let t = R.parent(id, z); if seen.insert(t).inserted { out.append(t) } }
            else { let f = 1 << (z - id.z); for dy in 0..<f { for dx in 0..<f { let t = TileId(z, id.x * f + dx, id.y * f + dy); if seen.insert(t).inserted { out.append(t) } } } }
        }
        return out
    }
    private func updateDocWalks(_ on: Bool, _ view: [TileId]) {
        let wanted = on ? Array(dataTiles(view, DocWalks.DATA_ZOOM).prefix(24)) : []
        if wanted != docWanted {
            docWanted = wanted
            for (id, cancel) in docLeases where !wanted.contains(id) { docLeases[id] = nil; cancel() }
        }
        pumpDocWalks()
    }
    private var docWarmAt = -Double.infinity
    private func pumpDocWalks() {
        if closed || !active || docWanted.isEmpty { return }
        let now = MapLayers.now()
        // Track and hut names are on screen: keep DOC's connections open.
        if now - docWarmAt > R.WARM { docWarmAt = now; deps.warm([DocPages.SITE, DocTracks.ORG]) }
        if docInfos.isEmpty && !docListLoading && docListRetry <= now {
            docListLoading = true
            _ = get(DocWalks.listUrl(), 9) { [self] bytes in
                docListLoading = false
                let list = bytes.map { DocWalks.parseList(String(decoding: $0, as: UTF8.self)) }
                if let l = list, !l.isEmpty { docInfos = l; docRevision += 1; lastKey = nil; schedulePublication() } else { docListRetry = MapLayers.now() + 30 }
                pumpDocWalks()
            }
        }
        for id in docWanted {
            if docLeases.count >= 3 { break }
            if docTiles.contains(id) || docLeases[id] != nil || (docRetry[id] ?? 0) > now { continue }
            var cancelled = false
            let cancel = get(DocWalks.linesUrl(id.z, id.x, id.y), 10) { [self] bytes in
                if cancelled || docLeases[id] == nil { return }
                docLeases[id] = nil
                if let b = bytes {
                    let live = DocTracks.parseWalkLines(String(decoding: b, as: UTF8.self))
                    // Walks DOC's service has dropped (the Kepler and Routeburn tracks): the lines bundled with the app.
                    let kept = WalkLines.crossing(deps.assets, DocWalks.tileBox(id.z, id.x, id.y), Set(live.map { $0.guid }))
                    docTiles[id] = DocWalks.Index(DocWalks.lines(live + kept)); docRevision += 1; lastKey = nil; schedulePublication()
                } else { docRetry[id] = MapLayers.now() + 30 }
                pumpDocWalks()
            }
            docLeases[id] = { cancelled = true; cancel() }
        }
    }
    /// A tile's features with tracks marked by their large DOC walk.
    private func marked(_ id: TileId, _ tile: Tile) -> [VectorTile.Feature] {
        if tile.markedRevision == docRevision, let m = tile.marked { return m }
        let data: TileId? = id.z >= DocWalks.DATA_ZOOM ? R.parent(id, DocWalks.DATA_ZOOM) : nil
        if let d = data, let index = docTiles.peek(d) { loadPageInfos(index) }
        let index = data.flatMap(markIndex)
        let out = DocWalks.mark(tile.features, index, infos())
        tile.marked = out; tile.markedRevision = docRevision
        return out
    }

    // ---- Selection ----
    /// The camera or settings changed: select the overlay tiles in view (throttled).
    func refresh() {
        if closed { return }
        worker.async { [self] in
            if closed { return }
            let state = deps.settings()
            if state != displayState { displayState = state; lastKey = nil; schedulePublication() }
            let zoom = view.pose.zoom
            // Overlays off and already cleared: no selection, fetching or publishing.
            if current.isEmpty && tiles.isEmpty && leases.isEmpty && mask(state).isEmpty && !(state.borders && state.base == .LINZ) && !state.hunting && huntingTiles.count == 0 && !farTracks(state, zoom) && !(state.teAraroa && teAraroaValue != nil) && taWanted.isEmpty { return }
            if timerPending { return }
            let every = view.powerSaving ? R.POWER_SELECTION : R.SELECTION
            let wait = (every - (MapLayers.now() - lastSelectionAt)).coerceIn(0, every)
            timerPending = true
            later(wait) { [weak self] in
                guard let self = self else { return }
                self.timerPending = false; self.lastSelectionAt = MapLayers.now()
                self.update()
            }
        }
    }
    private func mask(_ state: MapSettings.State) -> Set<String> {
        if state.base != .TOPO { return style.sourceLayers(state, view.pose.zoom) }
        return view.pose.zoom >= R.NEAR_TRACKS_ZOOM ? R.PRINTED_LAYERS : []
    }
    func setActive(_ value: Bool) {
        worker.async { [self] in
            active = value
            if value { refresh() } else { releaseAll() }
        }
    }
    private func update() {
        let v = view
        if closed || !active || v.width == 0 || v.height == 0 { return }
        let state = deps.settings(), pose = v.pose
        let hunting = state.hunting && pose.zoom >= HuntingAreas.MIN_ZOOM
        let far = farTracks(state, pose.zoom)
        let trail = state.teAraroa && teAraroaValue != nil
        if mask(state).isEmpty && !(state.borders && state.base == .LINZ && pose.zoom >= 8) && !hunting && !far && !trail {
            releaseAll(); current = []; tiles = [:]; tileOrder = []; huntingWanted = []; taWanted = []; lastKey = nil; schedulePublication(); return
        }
        let pw = max(1, Int((Double(v.width) / v.scale).rounded())), ph = max(1, Int((Double(v.height) / v.scale).rounded()))
        let wanted: [TileId]
        if !state.threeD, let flat = FlatSelection.plan(pw, ph, pose, 512.0, 24, R.VECTOR_MAX_ZOOM) { wanted = flat }
        else { wanted = deps.plan(v, 24, 512.0, R.VECTOR_MAX_ZOOM) }
        if Set(current) != Set(wanted) {
            current = wanted
            let available = tileOrder
            trimTiles(Set(wanted).union(LayerCover.display(wanted, available).map { $0.source }))
            retry = retry.filter { wanted.contains($0.key) }
            for (id, cancel) in leases where !wanted.contains(id) { leases[id] = nil; cancel() }
            lastKey = nil
        }
        current = wanted
        if mask(state).isEmpty { for (_, c) in leases { c() }; leases.removeAll(); leaseStarted.removeAll(); tiles = [:]; tileOrder = [] }
        updateHunting(hunting ? HuntingAreas.dataZoom(pose.zoom) : -1, wanted)
        var trailWanted: [TileId] = []
        if trail { let z = R.taZoom(pose.zoom); var seen = Set<TileId>(); for id in wanted { let t = R.parent(id, z); if seen.insert(t).inserted { trailWanted.append(t) } }; trailWanted = Array(trailWanted.prefix(96)) }
        if trailWanted != taWanted { taWanted = trailWanted; lastKey = nil }
        updateDocWalks(tapTracks(state) && pose.zoom >= DocWalks.MIN_ZOOM || far, wanted)
        schedulePublication(); pump()
    }

    // ---- DOC hunting permit areas: one query per data tile ----
    private let huntingTiles = Lru<TileId, [HuntingAreas.Area]>(128)
    private var huntingLeases: [TileId: () -> Void] = [:]
    private var huntingRetry: [TileId: Double] = [:]
    private var huntingWanted: [TileId] = []
    private var huntingGroups: [TileId: LineGroup] = [:]
    private var farGroups: [TileId: LineGroup] = [:]
    /// DOC's lines of a data tile with shared paths once (SharedLines), worked out on a queue
    /// of its own: on the worker, the roads and names of new ground waited behind it.
    private var farDrawn: [TileId: (index: DocWalks.Index, parts: [[VectorTile.Point]])] = [:]
    private var farJobs: [TileId: DocWalks.Index] = [:]
    private let farQueue = DispatchQueue(label: "RazorbackFarTracks", qos: .utility)
    /// Those of [id], or nil while they are being worked out (they are published when done).
    private func farLines(_ id: TileId, _ index: DocWalks.Index) -> [[VectorTile.Point]]? {
        if let d = farDrawn[id], d.index === index { return d.parts }
        if let j = farJobs[id], j === index { return nil }
        farJobs[id] = index
        let b = id.bounds, lines = index.lines
        farQueue.async { [weak self] in
            let parts = SharedLines.drawnOnce(lines, { BoundaryIndex.clip($0, b) })
            guard let self = self else { return }
            self.worker.async {
                guard !self.closed, let j = self.farJobs[id], j === index else { return }
                self.farJobs[id] = nil
                if self.farDrawn.count >= 40 { self.farDrawn = self.farDrawn.filter { self.docWanted.contains($0.key) } }
                self.farDrawn[id] = (index, parts)
                self.lastKey = nil; self.schedulePublication()
            }
        }
        return nil
    }
    private var huntingRevision: Int64 = 0, huntingFailures = 0
    private func releaseHunting() { for (_, c) in huntingLeases { c() }; huntingLeases.removeAll() }
    /// The data tiles covering the visible [view] tiles: a finer view tile's parent at
    /// [dataZoom], a coarser one itself (a distant part of a tilted view).
    private func updateHunting(_ dataZoom: Int, _ view: [TileId]) {
        var wanted: [TileId] = []
        if dataZoom >= 0 { var seen = Set<TileId>(); for id in view { let t = R.parent(id, dataZoom); if seen.insert(t).inserted { wanted.append(t) } }; wanted = Array(wanted.prefix(96)) }
        if wanted != huntingWanted {
            huntingWanted = wanted; lastKey = nil
            for (id, c) in huntingLeases where !wanted.contains(id) { huntingLeases[id] = nil; c() }
        }
        pumpHunting()
    }
    private func pumpHunting() {
        if closed || !active { return }
        let now = MapLayers.now()
        for (rank, id) in huntingWanted.enumerated() {
            if huntingLeases.count >= 3 { break }
            if huntingTiles.contains(id) || huntingLeases[id] != nil || (huntingRetry[id] ?? 0) > now { continue }
            var cancelled = false
            let cancel = get(HuntingAreas.url(id.z, id.x, id.y), 8 + rank) { [self] bytes in
                if cancelled || huntingLeases[id] == nil { return }
                huntingLeases[id] = nil
                if let b = bytes {
                    if let areas = try? HuntingAreas.decode([UInt8](b)) { huntingTiles[id] = areas; huntingRevision += 1; lastKey = nil; schedulePublication() }
                    else { huntingFailures += 1; huntingRetry[id] = MapLayers.now() + 60 }
                } else { huntingFailures += 1; huntingRetry[id] = MapLayers.now() + 30 }
                pumpHunting()
            }
            huntingLeases[id] = { cancelled = true; cancel() }
        }
    }

    // ---- Taps on lines ----
    /// A drawn track line under a tap: the walk to open ([walk]: [ref] is its DOC id) or
    /// the track by its map name (a [section] of walk [ref] when marked).
    struct TrackHit: Equatable { let name: String; let ref: String; let walk: Bool; let section: Bool }
    /// The track line nearest a tap (within a finger's TAP_DP at camera [zoom]).
    func trackAt(_ longitude: Double, _ latitude: Double, _ zoom: Double, _ callback: @escaping (TrackHit?) -> Void) {
        worker.async { [self] in
            let state = deps.settings()
            var found: TrackHit?
            if tapTracks(state) && zoom >= R.FAR_TRACKS_ZOOM {
                let x = (longitude + 180) / 360, y = CameraMath.mercatorY(latitude)
                let reach = R.TAP_DP / (512.0 * pow(2.0, zoom))
                if zoom >= R.NEAR_TRACKS_ZOOM {
                    var best = reach; var hit: VectorTile.Feature?
                    for id in tileOrder { guard let tile = tiles[id] else { continue }
                        let b = id.bounds
                        if x < b[0] - reach || x > b[2] + reach || y < b[1] - reach || y > b[3] + reach { continue }
                        for f in marked(id, tile) where f.layer == "streets" && footTrack(f.properties) {
                            for path in f.paths { let d = TrackHits.distance(path, x, y); if d < best { best = d; hit = f } }
                        }
                    }
                    if let f = hit {
                        let own = ((f.properties["name"] as? String) ?? "").ktrim
                        let walk = f.properties[DocWalks.WALK] as? String, ref = (f.properties[DocWalks.WALK_ID] as? String) ?? ""
                        if let w = walk, !ref.isEmpty && (zoom < DocWalks.CHILD_NAMES || own == w || own.isEmpty) { found = TrackHit(name: w, ref: ref, walk: true, section: false) }
                        else if !own.isEmpty { found = TrackHit(name: own, ref: ref, walk: false, section: walk != nil && !ref.isEmpty) }
                    }
                }
                if found == nil {
                    let all = infos(); var best = reach; var guid: String?
                    for index in docTiles.values { for line in index.lines {
                        if all[line.guid]?.name.isBlank ?? true { continue }
                        for path in line.paths { let d = TrackHits.distance(path, x, y); if d < best { best = d; guid = line.guid } }
                    } }
                    if let g = guid { found = TrackHit(name: all[g]!.name, ref: g, walk: true, section: false) }
                }
            }
            let result = found
            deps.post { if !self.closed { callback(result) } }
        }
    }
    /// Foot tracks as the style draws them (nz-tracks): not vehicle tracks or roads.
    private func footTrack(_ p: [String: Any]) -> Bool {
        p["kind"] as? String == "track" && (p["track_use"] as? String == "foot" || p["subclass"] as? String == "foot_closed" || p["subclass"] as? String == "foot_route_closed")
    }

    // ---- Te Araroa (bundled; see TeAraroa) ----
    private var teAraroaValue: TeAraroa?
    /// The trail, once loaded (read off the main thread).
    var teAraroa: TeAraroa? {
        get { worker.sync { teAraroaValue } }
        set { let v = newValue; worker.async { [self] in teAraroaValue = v; taCache.removeAll(); taGroups.removeAll(); taNameCache = nil; nameGroups.removeAll(); taRevision += 1; lastKey = nil }; refresh() }
    }
    private var taWanted: [TileId] = [], taRevision: Int64 = 0
    private var taGroups: [TileId: LineGroup] = [:]
    /// The trail's lines in Mercator (main or option), simplified for a tile zoom.
    private var taCache: [Int: [(Bool, [VectorTile.Point])]] = [:]
    private var taNameCache: [(String, [[Coordinate]])]?
    private var nameFont: PaintedName.Font?, nameFontTried = false
    /// The zoom band the name is painted for, kept a little past its ends.
    private var nameBand = -1
    /// Per island: whether its name reads from its curve's end.
    private var nameReversed: [String: Bool] = [:]
    private var nameGroups: [String: LineGroup] = [:]
    /// The painted names for the camera now (one group per island), or nil outside zoom 5–11.5.
    private func paintedNames(_ t: TeAraroa, _ pose: CameraPose) -> [LineGroup]? {
        let z = pose.zoom
        if z < 5 || z >= 11.5 { nameBand = -1; return nil }
        if nameBand < 0 || z < Double(nameBand) - 0.15 || z >= Double(nameBand) + 1.15 { nameBand = jint(floor(z)).coerceIn(5, 11) }
        let band = nameBand
        if nameFont == nil && !nameFontTried { nameFontTried = true; nameFont = deps.nameFont() }
        guard let font = nameFont else { return nil }
        // The ink NAME_PX tall at the band's middle zoom.
        let height = R.NAME_PX / (512.0 * pow(2.0, Double(band) + 0.5))
        let curveBand = band < 7 ? 0 : band < 9 ? 1 : 2
        if taNameCache == nil { taNameCache = t.nameCurves() }
        var out: [LineGroup] = [], hits: [([VectorTile.Point], Double, Double)] = []
        defer { nameHitsLock.lock(); nameHits = hits; nameHitsLock.unlock() }
        for (index, (island, curves)) in taNameCache!.enumerated() {
            guard let raw = curves.getOrNull(curveBand), raw.count >= 2 else { continue }
            let curve = raw.map(R.mercator)
            let reversed = PaintedName.reversed(PaintedName.chord(font, curve, height), Double(pose.bearing), nameReversed[island])
            nameReversed[island] = reversed
            // The North Island's sits on its curve; the South Island's above it, as on the website.
            let above = island == "north" ? 0.0 : height * 1.2
            hits.append((curve, height, above))
            let key = "\(island):\(band):\(reversed)"
            if nameGroups[key] == nil, let g = group(400, index, band * 2 + (reversed ? 1 : 0), [0, 0, 1, 1],
                    PaintedName.lines(font, curve, height, reversed, above, Int32(bitPattern: 0xFFB8152F), Int32(bitPattern: 0xD9FAF3E4), R.TA_ORDER + 3)) { nameGroups[key] = g }
            if let g = nameGroups[key] { out.append(g) }
        }
        return out
    }
    /// Where the painted names lie now (curve, height, offset north), for taps on them.
    private var nameHits: [([VectorTile.Point], Double, Double)] = []
    private let nameHitsLock = NSLock()
    /// Whether a tap at this ground point lands on the painted "Te Araroa" name.
    func teAraroaNameAt(_ longitude: Double, _ latitude: Double) -> Bool {
        nameHitsLock.lock(); let hits = nameHits; let font = nameFont; nameHitsLock.unlock()
        guard let f = font else { return false }
        let p = VectorTile.Point((longitude + 180) / 360, CameraMath.mercatorY(latitude))
        return hits.contains { PaintedName.covers(f, $0.0, $0.1, $0.2, p) }
    }
    // ---- Pictures fixed to the map (MapSprite), by owner: drawn with the names ----
    private var spriteSets: [String: [MapSprite]] = [:]
    /// Guards the pictures, the atlas and what both publications share.
    private let labelLock = NSLock()
    private var spritesPending = false
    /// The names of the last full publication (before the pictures).
    private var baseLabels: [TopographyStyle.Label] = []
    private let spriteQueue = DispatchQueue(label: "RazorbackMapPictures", qos: .userInteractive)
    /// Replaces [owner]'s pictures on the map (empty: removes them). They go straight to the
    /// renderer with the names already chosen, on a queue of their own: not behind tile
    /// downloads, decoding and the full rebuild on the cartography queue.
    func sprites(_ owner: String, _ list: [MapSprite]) {
        labelLock.lock()
        if list.isEmpty && spriteSets[owner] == nil { labelLock.unlock(); return }
        if list.isEmpty { spriteSets[owner] = nil } else { spriteSets[owner] = list }
        let schedule = !spritesPending; spritesPending = true
        labelLock.unlock()
        if schedule { spriteQueue.async { [weak self] in self?.publishSprites() } }
    }
    /// The pictures as labels at this camera (call with labelLock held).
    /// [names] with the pictures: the ring on the hut as drawn, whose name moves clear of it.
    private func withPictures(_ names: [TopographyStyle.Label], _ pose: CameraPose) -> [TopographyStyle.Label] {
        var ring: VectorTile.Point?
        if let r = spriteSets[MapLayers.HUT_RING]?.first {
            var drawn: [VectorTile.Point]
            if deps.settings().base == .TOPO { placedLock.lock(); drawn = printedHuts.map { $0.point }; placedLock.unlock() }
            else { drawn = names.filter { $0.key.hasPrefix(TopographyStyle.HUT_DOTS + ":") }.map { $0.point } }
            ring = TopographyStyle.ringPlace(R.mercator(r.point), drawn)
        }
        return (ring.map { TopographyStyle.clearOfRing(names, $0) } ?? names) + spriteLabels(pose, ring)
    }
    static let HUT_RING = "hut"
    private func spriteLabels(_ pose: CameraPose, _ ring: VectorTile.Point?) -> [TopographyStyle.Label] {
        var out: [TopographyStyle.Label] = []
        for (owner, list) in spriteSets { for (i, s) in list.enumerated() where pose.zoom >= s.minZoom {
            let place = owner == MapLayers.HUT_RING ? ring : nil
            var l = TopographyStyle.Label(point: place ?? R.mercator(s.point), text: "", size: 0, color: 0, priority: -100)
            l.key = "sprite:\(owner):\(i)"; l.anchor = s.bottom ? "bottom" : "center"; l.sprite = s.image
            out.append(l)
        } }
        return out
    }
    /// The pictures changed: the last names with the pictures now, to the renderer.
    private func publishSprites() {
        labelLock.lock()
        spritesPending = false
        if closed || !active { labelLock.unlock(); return }
        let v = view, pose = v.pose
        let chosen = TopographyStyle.candidates(withPictures(baseLabels, pose), pose, v.width, v.height, v.scale)
        if chosen == lastLabels { labelLock.unlock(); return }
        atlas = deps.atlas(chosen); lastLabels = chosen
        let batch = Batch(lastGroups, atlas)
        labelLock.unlock()
        deps.post { [weak self] in if let self = self, !self.closed { self.onBatch(batch) } }
    }
    private func taPaths(_ t: TeAraroa, _ z: Int) -> [(Bool, [VectorTile.Point])] {
        if let c = taCache[z] { return c }
        let tolerance = 0.5 / (512.0 * pow(2.0, Double(z)))
        func merc(_ line: [Coordinate]) -> [VectorTile.Point] { R.simplify(line.map(R.mercator), tolerance) }
        var out: [(Bool, [VectorTile.Point])] = []
        for p in t.pieces where p.line.count >= 2 { out.append((true, merc(p.line))) }
        for s in t.options { for part in s.parts where part.count >= 2 { out.append((false, merc(part))) } }
        taCache[z] = out
        return out
    }
    /// The Te Araroa section (or bypass) whose line is under a tap at [zoom]: its slug.
    func teAraroaAt(_ longitude: Double, _ latitude: Double, _ zoom: Double, _ callback: @escaping (String?) -> Void) {
        worker.async { [self] in
            var found: String?
            if let t = teAraroaValue, deps.settings().teAraroa {
                let x = (longitude + 180) / 360, y = CameraMath.mercatorY(latitude), reach = R.TAP_DP / (512.0 * pow(2.0, zoom))
                var best = reach
                for p in t.pieces {
                    let b = p.box
                    if longitude < b[0] - 0.05 || longitude > b[2] + 0.05 || latitude < b[1] - 0.05 || latitude > b[3] + 0.05 { continue }
                    let d = TrackHits.distance(p.line.map(R.mercator), x, y); if d < best { best = d; found = p.section }
                }
                for s in t.options { for part in s.parts { let d = TrackHits.distance(part.map(R.mercator), x, y); if d < best * 0.9 { best = d; found = s.slug } } }
            }
            let result = found
            deps.post { if !self.closed { callback(result) } }
        }
    }
    /// Hunting areas containing a place (from the tiles loaded), for the tap details.
    func huntingAt(_ longitude: Double, _ latitude: Double, _ callback: @escaping ([HuntingAreas.Area]) -> Void) {
        worker.async { [self] in
            let x = (longitude + 180) / 360, y = CameraMath.mercatorY(latitude)
            var seen = Set<Int64>(), found: [HuntingAreas.Area] = []
            for areas in huntingTiles.values { for a in areas where a.contains(x, y) && seen.insert(a.id).inserted { found.append(a) } }
            let sorted = found.sortedBy { $0.hectares }
            deps.post { if !self.closed { callback(sorted) } }
        }
    }

    // ---- Vector tile downloads ----
    private func pump() {
        if closed || !active || mask(deps.settings()).isEmpty { return }
        let now = MapLayers.now()
        while leases.count < R.PARALLEL_TILES {
            guard let id = current.first(where: { tiles[$0] == nil && leases[$0] == nil && (retry[$0] ?? 0) <= now }) else { break }
            var cancelled = false
            let rank = max(0, current.firstIndex(of: id) ?? 0)
            let cancel = get(deps.vectorUrl(id.z, id.x, id.y), rank) { [self] body in
                if cancelled || leases[id] == nil { return }
                leases[id] = nil; leaseStarted[id] = nil
                if closed || !current.contains(id) { pump(); return }
                if let b = body {
                    let enabled = mask(deps.settings()), bytes = [UInt8](b)
                    if let features = try? VectorTile.decode(bytes, id.z, id.x, id.y, enabled) {
                        stamps += 1; setTile(id, Tile(bytes, stamps, enabled, features)); decoded += 1; lastKey = nil
                    } else { retry[id] = MapLayers.now() + 30; diagnostics = "Map layer data could not be decoded; imagery and routes remain available." }
                } else { retry[id] = MapLayers.now() + 15; diagnostics = "Topographic data unavailable · check connection or LINZ access." }
                pump(); schedulePublication()
            }
            leases[id] = { cancelled = true; cancel() }
            leaseStarted[id] = MapLayers.millis(); watchLeases()
        }
        // A free slot with refused or failed tiles waiting: wake for the earliest retry.
        if leases.count < R.PARALLEL_TILES && !retryWakePending {
            let waits = current.filter { tiles[$0] == nil && leases[$0] == nil }.compactMap { retry[$0] }
            if let wake = waits.min() {
                retryWakePending = true
                later(max(0.001, wake - now)) { [weak self] in self?.retryWakePending = false; self?.pump() }
            }
        }
    }

    // ---- Publication ----
    private func schedulePublication(_ delay: Double = 0.008) {
        if closed || publicationPending { return }
        publicationPending = true
        later(delay) { [weak self] in
            guard let self = self else { return }
            self.publicationPending = false
            self.publish()
        }
    }
    private struct PublishKey: Equatable {
        let state: MapSettings.State; let ordered: [TileId]; let stamps: [TileId: Int]; let zoom: Double
        let huntingRevision: Int64; let huntingWanted: [TileId]; let docRevision: Int64; let taWanted: [TileId]; let taRevision: Int64; let painted: [Int64]?
    }
    /// For tests: publishes now (worker queue).
    func publishNow() { worker.sync { lastKey = nil; publish() } }
    /// Reads the layers of [tile] now wanted that were not when it was decoded.
    private func complete(_ id: TileId, _ tile: Tile, _ enabled: Set<String>) {
        let missing = enabled.subtracting(tile.mask)
        if missing.isEmpty { return }
        if let more = try? VectorTile.decode(tile.body, id.z, id.x, id.y, missing) {
            tile.features += more; tile.mask.formUnion(missing); tile.styles.removeAll(); tile.walkLabels.removeAll(); tile.marked = nil; tile.markedRevision = -1; decoded += 1
        }
    }
    private func publish() {
        if closed || !active { return }
        let v = view
        // During gestures, newly arrived overlay tiles are published at a bounded rate.
        let now = MapLayers.now()
        if v.gesture && now - lastPublishAt < R.GESTURE_PUBLISH { schedulePublication(R.GESTURE_PUBLISH - (now - lastPublishAt)); return }
        lastPublishAt = now
        let state = deps.settings(), pose = v.pose, zoom = floor(pose.zoom * 4) / 4
        let ordered = current.sorted { ($0.z, $0.x, $0.y) < ($1.z, $1.x, $1.y) }
        let painted = state.teAraroa ? teAraroaValue.flatMap { paintedNames($0, pose) } : nil
        if painted == nil { nameHitsLock.lock(); nameHits = []; nameHitsLock.unlock() }
        var stampMap: [TileId: Int] = [:]
        for (id, t) in tiles { stampMap[id] = t.stamp }
        let key = PublishKey(state: state, ordered: ordered, stamps: stampMap, zoom: zoom, huntingRevision: huntingRevision, huntingWanted: huntingWanted,
                             docRevision: docRevision, taWanted: taWanted, taRevision: taRevision, painted: painted?.map { $0.id })
        if key == lastKey { return }
        lastKey = key
        var groups: [LineGroup] = [], labels: [TopographyStyle.Label] = []
        let enabled = mask(state)
        let patches = LayerCover.display(ordered, tileOrder)
        trimTiles(Set(current).union(patches.map { $0.source }))
        // NZ Topo prints its own tracks and huts: read for taps, not drawn.
        var printed: [PlacedHut] = []
        if state.base == .TOPO { for (id, tile) in tiles { complete(id, tile, enabled) }; printed = hutsPrinted(zoom) }
        placedLock.lock(); printedHuts = printed; placedLock.unlock()
        if state.overlays() {
            for patch in patches {
                let id = patch.source
                guard let tile = tiles[id] else { continue }
                complete(id, tile, enabled)
                // Track sections named by their DOC walk when the walk data is in; lines never depend on DOC's walks.
                let walks = state.tracks && zoom >= DocWalks.MIN_ZOOM && !docInfos.isEmpty
                let styleKey = StyleKey(state: state, zoom: zoom, tileZoom: patch.zoom, doc: -1)
                let styled: Styled
                if let s = tile.styles[styleKey] { styled = s } else { styled = Styled(style.build(tile.features, state, zoom, tileZoom: Double(patch.zoom))); tile.styles[styleKey] = styled }
                var names = styled.output.labels
                if walks {
                    let nameKey = StyleKey(state: state, zoom: zoom, tileZoom: patch.zoom, doc: docRevision)
                    if let n = tile.walkLabels[nameKey] { names = n }
                    else { names = style.build(marked(id, tile), state, zoom, tileZoom: Double(patch.zoom), withLines: false).labels; tile.walkLabels[nameKey] = names }
                }
                let b = patch.clip.bounds
                if styled.groups[b] == nil {
                    var clipped: [TopographyStyle.Line] = []
                    for line in styled.output.lines { for path in BoundaryIndex.clip(line.points, b) where path.count >= 2 {
                        clipped.append(TopographyStyle.Line(points: path, color: line.color, width: line.width, dash: line.dash, gap: line.gap, order: line.order)) } }
                    styled.groups[b] = group(id.z, id.x, id.y, b, clipped)
                }
                if let g = styled.groups[b] { groups.append(g) }
                for l in names where l.point.x >= b[0] && l.point.x < b[2] && l.point.y >= b[1] && l.point.y < b[3] {
                    if !l.symbol.isEmpty, let image = R.hutSymbol?(l.symbol, zoom) { var s = l; s.circle = false; s.sprite = image; labels.append(s) } else { labels.append(l) }
                }
            }
        }
        if state.borders && state.base == .LINZ && zoom >= 8 {
            if boundary == nil { boundary = BoundaryIndex(readBoundary()) }
            let parts = boundary!
            borderGroups = borderGroups.filter { ordered.contains($0.key) }
            for id in ordered {
                let fragments = parts.fragments(id)
                if fragments.isEmpty { continue }
                let n = 1.0 / Double(1 << id.z)
                if borderGroups[id] == nil, let g = group(id.z + 64, id.x, id.y, [Double(id.x) * n, Double(id.y) * n, Double(id.x + 1) * n, Double(id.y + 1) * n],
                        fragments.map { TopographyStyle.Line(points: $0, color: Int32(bitPattern: 0x8c111111), width: 1, dash: 0.2, gap: 3.8) }) { borderGroups[id] = g }
                if let g = borderGroups[id] { groups.append(g) }
                if zoom >= 11 { for clipped in fragments where clipped.count > 1 {
                    let p = clipped[clipped.count / 2]
                    var l = TopographyStyle.Label(point: p, text: "LINZ imagery | Esri World Imagery", size: 10, color: Int32(bitPattern: 0xffdddddd), priority: 85.0)
                    l.key = "boundary:\(p.x):\(p.y)"; labels.append(l)
                } }
            }
        } else { borderGroups.removeAll() }
        // DOC's walks where the map's tracks are not drawn yet, and from FAR_NAMES_ZOOM the names of large walks.
        if state.overlays() && farTracks(state, zoom) {
            farGroups = farGroups.filter { docWanted.contains($0.key) }
            let all = zoom >= R.FAR_NAMES_ZOOM ? infos() : [:]
            for id in docWanted {
                guard let index = docTiles.peek(id) else { continue }
                let b = id.bounds
                if farGroups[id] == nil, let parts = farLines(id, index) {
                    var lines: [TopographyStyle.Line] = []
                    for part in parts where part.count >= 2 {
                        lines.append(TopographyStyle.Line(points: part, color: R.TRACK_HALO, width: 2.6, dash: 0, gap: 0, order: 7))
                        lines.append(TopographyStyle.Line(points: part, color: R.TRACK_LINE, width: 1.2, dash: 3.6, gap: 2.4, order: 8))
                    }
                    farGroups[id] = group(id.z + 192, id.x, id.y, b, lines)
                }
                if let g = farGroups[id] { groups.append(g) }
                if all.isEmpty { continue }
                func inside(_ p: VectorTile.Point) -> Bool { p.x >= b[0] && p.x < b[2] && p.y >= b[1] && p.y < b[3] }
                for line in index.lines {
                    guard let info = all[line.guid], info.large && !info.name.isBlank else { continue }
                    let name = info.name.take(256)
                    func add(_ p: VectorTile.Point, _ where_: String) {
                        var l = TopographyStyle.Label(point: p, text: name, size: 12, color: R.TRACK_LINE, priority: TopographyStyle.WALK_PRIORITY)
                        l.key = "\(TopographyStyle.TRACK_LABELS):\(name):\(where_)"; l.spacing = 650; l.ref = line.guid
                        labels.append(l)
                    }
                    for path in line.paths { for (p, w) in TopographyStyle.crossings(path, jint(floor(zoom))) where inside(p) { add(p, w) } }
                    if let path = line.paths.maxByOrNull({ $0.count }), inside(path[path.count / 2]) { add(path[path.count / 2], "walk:\(line.guid)") }
                }
            }
        } else { farGroups.removeAll() }
        // Hunting permit areas: hatched blaze orange inside a bolder dashed outline, names when closer.
        if state.hunting && zoom >= HuntingAreas.MIN_ZOOM {
            huntingGroups = huntingGroups.filter { huntingWanted.contains($0.key) }
            var named = Set<Int64>()
            for id in huntingWanted {
                guard let areas = huntingTiles.peek(id) else { continue }
                if huntingGroups[id] == nil {
                    let b = id.bounds; var lines: [TopographyStyle.Line] = []
                    let spacing = HuntingAreas.hatchSpacing(id.z)
                    for area in areas { for part in HuntingAreas.hatch(area, b, spacing) { lines.append(TopographyStyle.Line(points: part, color: R.HUNTING_HATCH, width: 1.3, dash: 0, gap: 0, order: Int(Int32.max) - 1)) } }
                    for area in areas { for ring in area.rings { for part in BoundaryIndex.clip(ring, b) where part.count >= 2 { lines.append(TopographyStyle.Line(points: part, color: R.HUNTING_LINE, width: 2.8, dash: 8, gap: 4)) } } }
                    huntingGroups[id] = group(id.z + 128, id.x, id.y, b, lines)
                }
                if let g = huntingGroups[id] { groups.append(g) }
                if zoom >= HuntingAreas.NAME_ZOOM { for area in areas where !area.name.isBlank && named.insert(area.id).inserted {
                    if let p = area.anchor { var l = TopographyStyle.Label(point: p, text: area.name, size: 11, color: R.HUNTING_TEXT, priority: 140.0); l.key = style.labelKey("hunting", area.name, p); labels.append(l) }
                } }
            }
        } else { huntingGroups.removeAll() }
        // Te Araroa: its line and bypasses, its food stops, shops and places to stay, and its name.
        if state.teAraroa, let trail = teAraroaValue {
            taGroups = taGroups.filter { taWanted.contains($0.key) }
            for id in taWanted {
                let b = id.bounds
                if taGroups[id] == nil {
                    var lines: [TopographyStyle.Line] = []; let w = R.taWidths(id.z)
                    for path in taPaths(trail, id.z) { for part in BoundaryIndex.clip(path.1, b) where part.count >= 2 {
                        if path.0 { lines.append(TopographyStyle.Line(points: part, color: R.TA_HALO, width: w.0, dash: 0, gap: 0, order: R.TA_ORDER)); lines.append(TopographyStyle.Line(points: part, color: R.TA_LINE, width: w.1, dash: 0, gap: 0, order: R.TA_ORDER + 2)) }
                        else { lines.append(TopographyStyle.Line(points: part, color: R.TA_OPTION, width: w.1 * 0.75, dash: 5, gap: 3.6, order: R.TA_ORDER + 1)) }
                    } }
                    taGroups[id] = group(id.z + 256, id.x, id.y, b, lines)
                }
                if let g = taGroups[id], g.lines > 0 { groups.append(g) }
                func inside(_ p: VectorTile.Point) -> Bool { p.x >= b[0] && p.x < b[2] && p.y >= b[1] && p.y < b[3] }
                func dot(_ p: VectorTile.Point, _ r: Float, _ color: Int32, _ priority: Double, _ key: String, _ halo: Int32) {
                    var l = TopographyStyle.Label(point: p, text: "", size: r, color: color, priority: priority); l.circle = true; l.key = key; l.halo = halo; labels.append(l)
                }
                func name(_ p: VectorTile.Point, _ text: String, _ color: Int32, _ priority: Double, _ key: String, gap: Float = -1) {
                    var l = TopographyStyle.Label(point: p, text: text, size: 11, color: color, priority: priority); l.key = key; l.anchor = "top"; l.gap = gap; labels.append(l)
                }
                // A food badge (as the waypoints'), else a dot; true for a badge.
                func food(_ p: VectorTile.Point, _ kind: String, _ size: Int, _ radius: Float, _ priority: Double, _ key: String) -> Bool {
                    if let image = R.foodBadge?(kind, size) {
                        var l = TopographyStyle.Label(point: p, text: "", size: 0, color: 0, priority: priority); l.key = key; l.sprite = image; labels.append(l); return true
                    }
                    dot(p, radius, R.foodColour(kind), priority, key, Int32(bitPattern: 0xFFFFFFFF)); return false
                }
                // Food stops (towns) from zoom 9. From the zoom track names start, each splits into its
                // shops and cafés (named from 14); a stop with none listed (a box to send) keeps its dot.
                let split = zoom >= Double(TopographyStyle.TRACK_NAME_ZOOM)
                if zoom >= 9 { for (i, s) in trail.stops.enumerated() {
                    if split && trail.stocked.contains(i) { continue }
                    let p = R.mercator(s.point); if !inside(p) { continue }
                    let badge = food(p, s.kind, zoom < 10 ? 13 : 17, zoom < 10 ? 2.6 : 3.6, 40.0, "\(R.TA_STOP):\(i)")
                    if zoom >= 10 { name(p, s.name, Int32(bitPattern: 0xFFE7F7EC), 42.0, "\(R.TA_STOP)-name:\(i)", gap: badge ? 8 : -1) }
                } }
                if split { for (i, x) in trail.shops.enumerated() {
                    let p = R.mercator(x.point); if !inside(p) { continue }
                    let badge = food(p, x.kind, zoom < 14 ? 14 : 18, zoom < 14 ? 3 : 4.2, 44.0, "\(R.TA_SHOP):\(i)")
                    if zoom >= 14 { name(p, x.name, Int32(bitPattern: 0xFFECF8EF), 46.0, "\(R.TA_SHOP)-name:\(i)", gap: badge ? 9 : -1) }
                } }
                // Places to stay the map does not show itself (huts it does): campsites, holiday parks, lodges.
                if zoom >= 10 { for (i, pl) in trail.places.enumerated() {
                    guard let pt = pl.point, !pl.approx && !pl.hut else { continue }
                    let p = R.mercator(pt); if !inside(p) { continue }
                    let lodge = pl.type == "Hostel" || pl.type == "Lodge"
                    dot(p, zoom < 13 ? 2.2 : 3.2, lodge ? R.TA_LINE : Int32(bitPattern: 0xFFFFF4F6), 48.0, "\(R.TA_PLACE):\(i)", lodge ? Int32(bitPattern: 0xFFFFF4F6) : R.TA_LINE)
                    if zoom >= 12 { name(p, pl.name, Int32(bitPattern: 0xFFFFE3E8), 50.0, "\(R.TA_PLACE)-name:\(i)") }
                } }
            }
            // The name, once on each island (zoom 5 to 11.5), painted onto the map along a curve.
            if let p = painted { groups += p }
        } else { taGroups.removeAll() }
        // Fixed priority/key order keeps atlas slots stable; screen placement still follows the camera.
        // Nearest the camera first when there are more than the renderer takes (TopographyStyle.candidates).
        labelLock.lock()
        baseLabels = labels
        let chosen = TopographyStyle.candidates(withPictures(labels, pose), pose, v.width, v.height, v.scale)
        if groups.count != lastGroups.count || zip(groups, lastGroups).contains(where: { $0 !== $1 }) { lastGroups = groups }
        if chosen != lastLabels { atlas = deps.atlas(chosen); lastLabels = chosen }
        let batch = Batch(lastGroups, atlas)
        labelLock.unlock()
        diagnostics = "Topography tiles: \(tiles.count) prepared (\(current.filter { tiles[$0] != nil }.count)/\(current.count) in view) · downloading \(leases.count)/\(R.PARALLEL_TILES) · stale releases \(staleReleases) · decoded \(decoded) · hunting \(huntingTiles.count)/\(huntingWanted.count) tiles, \(huntingLeases.count) loading, \(huntingFailures) failed\nLine groups: \(groups.count) · lines \(groups.sumOfInt { $0.lines }) · label candidates \(atlas.labels.count) · atlas \(atlas.width)×\(atlas.height)"
        deps.post { [weak self] in if let self = self, !self.closed { self.onBatch(batch) } }
    }
    private func readBoundary() -> [[VectorTile.Point]] {
        guard let data = deps.assets.data("imagery-boundary.geojson"), let json = try? JSONObject.parse(data), let features = json.optJSONArray("features") else { return [] }
        var result: [[VectorTile.Point]] = []
        for i in 0..<features.length() {
            guard let paths = features.optJSONObject(i)?.optJSONObject("geometry")?.optJSONArray("coordinates") else { continue }
            for j in 0..<paths.length() {
                guard let path = paths.optJSONArray(j) else { continue }
                var line: [VectorTile.Point] = []
                for k in 0..<path.length() { if let p = path.optJSONArray(k) { line.append(VectorTile.Point((p.optDouble(0) + 180) / 360, (1 - asinh(tan(p.optDouble(1) * 0.017453292519943295)) / .pi) / 2)) } }
                result.append(line)
            }
        }
        return result
    }
    private func group(_ z: Int, _ x: Int, _ y: Int, _ clip: [Double], _ lines: [TopographyStyle.Line]) -> LineGroup? {
        do { return try LineGroup.pack(z, x, y, clip, lines) }
        catch { diagnostics = "Visible topographic data exceeds the current layer budget; imagery and routes remain available."; return nil }
    }
    func close() {
        worker.async { [self] in closed = true; releaseAll() }
    }
}
