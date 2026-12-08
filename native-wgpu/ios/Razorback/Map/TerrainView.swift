import QuartzCore
import UIKit

/// The 3D map (TerrainView.kt): a CAMetalLayer the Rust renderer draws to. Each frame
/// it applies the map style and the tiles wanted, uploads finished tiles within a
/// time budget (as Android's draw loop), then draws the camera.
final class TerrainView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var handle: Int64 = 0
    private var link: CADisplayLink?
    private var revision: Int64 = 0
    /// The camera (CameraPose's default: Aoraki/Mount Cook, as the Android app first opens).
    var pose = CameraPose() { didSet { if pose != oldValue { cameraChanged = true; moved = CACurrentMediaTime(); onCamera() } } }
    /// When the camera last moved (idle preparation waits 0.65 s after it).
    private var moved = 0.0
    private var cameraChanged = true { didSet { if cameraChanged { requestFrame() } } }
    let loader: TileLoader
    private var resident = Set<TileLoader.Source>()
    private var styleApplied = false
    private var demandPacket: [UInt8]?
    private var planned = 0.0
    private(set) lazy var gestures = TerrainGestures(self)
    /// The map's overlays: topographic tiles, DOC walks, hunting areas, Te Araroa (MapLayers).
    private(set) var layers: MapLayers?
    private let raster: LabelRaster

    init(_ assets: AssetSource) {
        loader = TileLoader(assets)
        raster = LabelRaster(assets)
        super.init(frame: .zero)
        loader.density = Double(UIScreen.main.scale)
        loader.prepare()
        let raster = self.raster, loader = self.loader
        let deps = MapLayers.Dependencies(
            fetch: { url, rank, done in loader.layerFetch(url, rank, done) },
            vectorUrl: { loader.vectorUrl($0, $1, $2) },
            warm: { loader.warm($0) },
            settings: { loader.settings },
            plan: { state, budget, target, maxZoom in TerrainView.planFocused(state, budget, target, maxZoom) },
            atlas: { raster.atlas($0) },
            nameFont: { assets.data(MapLayerRules.TA_FONT).flatMap { PaintedNameFont.font($0, "Te Araroa") } },
            assets: assets)
        do { layers = try MapLayers(deps) } catch { NSLog("Razorback: map layers unavailable: %@", "\(error)") }
        layers?.onBatch = { [weak self] batch in self?.mapLayers(batch) }
        layers?.onPlacement = { [weak self] atlas, selection in self?.placeMapLabels(atlas, selection) }
        loader.onCoverage = { [weak self] grid, bounds in self?.coverage(grid, bounds) }
        loader.mapSettings.onChange = { [weak self] before, after in DispatchQueue.main.async { self?.styleChanged(before, after) } }
        if !loader.settings.threeD { pose = pose.copy(pitch: 0, elevation: 0) }
        gestures.maxZoom = loader.settings.base == .TOPO ? 16 : 19
        // The trail, read in the background (MainActivity).
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let data = assets.data("te-araroa/te-araroa.json"), let trail = try? TeAraroa.parse(String(decoding: data, as: UTF8.self)) else { return }
            DispatchQueue.main.async { self?.layers?.teAraroa = trail; self?.teAraroa = trail; self?.onTeAraroa(trail) }
        }
        backgroundColor = .black
        metalLayer.contentsScale = UIScreen.main.scale
        metalLayer.isOpaque = true
        isMultipleTouchEnabled = true
        loader.powerSaving = powerSaving
        // A finished tile wakes a paused map (coalesced: one hop to the main thread at a time).
        let signal = readySignal
        loader.onReady = { [weak self] in if signal.raise() { DispatchQueue.main.async { signal.clear(); self?.requestFrame() } } }
        loader.onInterior = { [weak self] id, token, packet in DispatchQueue.main.async { self?.interior(id, token, packet) } }
        // The system is short of memory: the renderer drops what the view does not show.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.handle != 0 else { return }
            rl_release_unused(self.handle); self.refreshResidency(); self.loader.memoryPressure(); self.cameraChanged = true
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    /// Dark mode on or off (the phone, or Layers > Advanced > Theme): the sky follows.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { styleApplied = false; requestFrame() }
    }
    /// Settings changed (MainActivity's mapSettings.onChange): the renderer's style,
    /// what it must load again, the 2D/3D camera and the overlays.
    var onStyle: (MapSettings.State) -> Void = { _ in }
    private func styleChanged(_ before: MapSettings.State, _ after: MapSettings.State) {
        let reset = loader.changeMapStyle(before, after)
        if handle != 0 {
            if reset.images { rl_clear_images(handle) }
            if reset.geometry { rl_clear_geometry(handle) }
            refreshResidency()
        }
        styleApplied = false
        gestures.maxZoom = after.base == .TOPO ? 16 : 19
        if before.threeD != after.threeD { dimension(after.threeD) }
        if pose.zoom > gestures.maxZoom { pose = pose.copy(zoom: gestures.maxZoom) }
        cameraChanged = true
        layers?.refresh()
        onStyle(after)
    }
    /// The camera tilted (3D) or flat (2D), as Android's dimension.
    func dimension(_ threeD: Bool) { pose = pose.copy(pitch: threeD ? 58 : 0, elevation: threeD ? pose.elevation : 0) }
    /// Eases the map back to north up (the compass).
    func northUp() {
        let b = pose.bearing, difference = ((b + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
        let (w, h) = pixelDimensions
        if abs(difference) > 0.001 { gestures.ease(zoom: pose.zoom, bearing: b - difference, Double(w) * 0.5, Double(h) * 0.5 * (1 - CameraMath.shift)) }
    }
    /// The GPS position dot (nil hides it), applied on the next frame.
    private var gpsPoint: (Int, Coordinate?) = (0, nil)
    private var appliedGps = -1
    func locationPoint(_ point: Coordinate?) { if gpsPoint.1 != point { gpsPoint = (gpsPoint.0 + 1, point); requestFrame() } }
    /// Centres the map on [point], at least [minimumZoom] in.
    func goTo(_ point: Coordinate, _ minimumZoom: Double = 4) {
        pose = pose.copy(longitude: point.longitude, latitude: point.latitude, zoom: max(pose.zoom, minimumZoom).coerceIn(4.0, gestures.maxZoom))
    }
    // ---- Lines over the map (routes, a tapped track), the inspected point, framing ----
    private var routePacket: [UInt8]?
    /// Lines drawn over the map: points, colour (ARGB) and selected waypoint (-1 none);
    /// [shape]: the first path's points along a followed track (TerrainView.routes).
    func routes(_ paths: [([Coordinate], Int32, Int32)], _ shape: [Bool] = []) {
        let flags: [Bool]? = shape.contains(true) && !paths.isEmpty && shape.count == paths[0].0.count ? shape : nil
        waypointShape = flags ?? []
        var w = ByteWriter()
        w.int(paths.count)
        for (points, color, selected) in paths { w.int(points.count); w.int(color); w.int(selected); for p in points { w.double(p.longitude); w.double(p.latitude) } }
        if let f = flags { w.int(f.count); w.append(f.map { $0 ? UInt8(1) : 0 }) }
        routePacket = w.bytes
        requestFrame()
    }
    private var inspection: (Int, Coordinate?) = (0, nil)
    private var appliedInspection = -1
    /// The point marked on the map (the chart's cursor, a hut); nil clears it.
    func inspect(_ point: Coordinate?) { if inspection.1 != point { inspection = (inspection.0 + 1, point); requestFrame() } }
    /// Height of the map a sheet covers at its stop (pixels): framing uses the map above it.
    var bottomInset = 0
    /// Height of the map a sheet covers now (pixels): the centre of perspective is raised
    /// to the middle of the map above it (MapLibre's padding), with no resize.
    func cover(_ px: Int) {
        let h = Double(pixelDimensions.1)
        let f = h > 0 ? (Double(px) / h).coerceIn(0, 0.7) : 0
        if abs(f - CameraMath.shift) < 1e-4 { return }
        CameraMath.shift = f; rl_view_shift(Float(f)); labelPose = nil; cameraChanged = true
    }
    private var focusAnimation: CADisplayLink?
    private var focusFrom = CameraPose(), focusTo = CameraPose(), focusStart = 0.0
    /// Frames [points] (TerrainView.focus): sized to the map above a sheet; [animate]:
    /// eased there over 900 ms (MapLibre's ease curve), a touch stops it.
    func focus(_ points: [Coordinate], maximumZoom: Double = 14, animate: Bool = false) {
        guard !points.isEmpty else { return }
        focusAnimation?.invalidate(); focusAnimation = nil
        let lons = points.map { $0.longitude }, lats = points.map { $0.latitude }
        let minLon = lons.min()!, maxLon = lons.max()!, minLat = lats.min()!, maxLat = lats.max()!
        let r = 0.017453292519943295
        let span = max((maxLon - minLon) / 360, (asinh(tan(maxLat * r)) - asinh(tan(minLat * r))) / (2 * .pi))
        let (w, h) = pixelDimensions
        let visible = Double(max(h - bottomInset, h / 3))
        let size = min(Double(w) / pixelScale, visible / pixelScale) * 0.65
        let z = span > 0 ? log(size / (512 * span)) / log(2.0) : 15
        let target = pose.copy(longitude: (minLon + maxLon) / 2, latitude: CameraMath.latitude((CameraMath.mercatorY(minLat) + CameraMath.mercatorY(maxLat)) * 0.5),
                               zoom: z.coerceIn(4, maximumZoom.coerceIn(4, gestures.maxZoom)), pitch: min(pose.pitch, 45))
        if !animate || w == 0 { pose = target; return }
        focusFrom = pose; focusTo = target; focusStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(focusStep)); link.add(to: .main, forMode: .common); focusAnimation = link
    }
    @objc private func focusStep() {
        if gestures.active { focusAnimation?.invalidate(); focusAnimation = nil; return }
        let f = min(1, (CACurrentMediaTime() - focusStart) / 0.9), t = TerrainGestures.bezier((0.25, 0.1, 0.25, 1), f)
        let fx = (focusFrom.longitude + 180) / 360, tx = (focusTo.longitude + 180) / 360, fy = CameraMath.mercatorY(focusFrom.latitude), ty = CameraMath.mercatorY(focusTo.latitude)
        pose = pose.copy(longitude: (fx + (tx - fx) * t) * 360 - 180, latitude: CameraMath.latitude(fy + (ty - fy) * t),
                         zoom: focusFrom.zoom + (focusTo.zoom - focusFrom.zoom) * t, pitch: focusFrom.pitch + (focusTo.pitch - focusFrom.pitch) * Float(t))
        if f >= 1 { focusAnimation?.invalidate(); focusAnimation = nil }
    }
    // ---- Terrain tint (stored detail, painted areas) ----
    private var coverage: (Int, [UInt8]?, [Double]?) = (0, nil, nil)
    private var appliedCoverage = 0
    /// Tints the terrain: a straight-alpha RGBA grid over Mercator bounds (west, north,
    /// east, south), or nil to clear it.
    func coverage(_ grid: [UInt8]?, _ bounds: [Double]?) { coverage = (coverage.0 + 1, grid, bounds); requestFrame() }
    /// While set, the map moves as usual and pressing and holding (then dragging)
    /// paints: called with PAINT_START, PAINT_MOVE, PAINT_END or PAINT_CANCEL and the
    /// touch in pixels. A second finger ends the stroke and moves the map.
    var paintTouch: ((Int, Double, Double) -> Void)?
    static let PAINT_START = 0, PAINT_MOVE = 1, PAINT_END = 2, PAINT_CANCEL = 3
    static let HOLD_TO_PAINT = 0.28
    /// The ground under pixel ([x], [y]): longitude, latitude and height, or nil.
    func pick(_ x: Double, _ y: Double) -> (Double, Double, Double)? {
        guard handle != 0 else { return nil }
        let (w, h) = pixelSize, s = loader.settings
        var out = [UInt8](repeating: 0, count: 24)
        let ok = out.withUnsafeMutableBufferPointer { b in
            rl_pick_snapshot(handle, x, y, w, h, pose.longitude, pose.latitude, pose.zoom + log2(pixelScale), pose.bearing, pose.pitch, pose.elevation, s.threeD ? 1 : 0, s.relief, b.baseAddress, b.count)
        }
        guard ok != 0 else { return nil }
        var r = ByteReader(out)
        let lon = r.double(), lat = r.double(), height = r.double()
        return lon.isFinite && lat.isFinite ? (lon, lat, height) : nil
    }
    // ---- Route editing (TerrainView.kt): waypoints on screen, taps and drags ----
    /// Drawing a route: taps add points at once (no double-tap zoom), waypoints drag.
    var routeEditing = false
    var onWaypointDragStart: ((Int) -> Bool)?
    var onWaypointDrag: ((Coordinate) -> Void)?
    var onWaypointDragEnd: ((Bool) -> Void)?
    /// A tap on the map (pixels) with the waypoint under it (-1 none); set by the planner.
    var onMapTap: ((Double, Double, Int) -> Void)?
    /// The route's waypoints on screen after the last frame: x, y (pixels), visible flag.
    private(set) var projected: [Float] = []
    private var waypointShape: [Bool] = []
    /// The waypoint (not a point along a followed track) within 20 pt of a pixel, or -1.
    func nearestWaypoint(_ x: Double, _ y: Double) -> Int {
        let points = projected, radius = 20 * pixelScale
        var best = radius * radius, found = -1
        for i in 0..<(points.count / 3) where points[i * 3 + 2] > 0 && !(waypointShape.getOrNull(i) ?? false) {
            let dx = x - Double(points[i * 3]), dy = y - Double(points[i * 3 + 1]), d = dx * dx + dy * dy
            if d < best { best = d; found = i }
        }
        return found
    }
    /// Elevation-chart section ends (A, B), projected after each frame like labels.
    private var rangeMarkerPoints: [Coordinate] = []
    private var markerPose: CameraPose?
    /// Whether A and B were last reported as shown, so clearing them reports once.
    private var markersShown = false
    var onRangeMarkers: ([Coordinate], [Float]) -> Void = { _, _ in }
    /// A and B as pictures fixed to the map (PlannerUi).
    var onRangeSprites: ([Coordinate]) -> Void = { _ in }
    func rangeMarkers(_ points: [Coordinate]) {
        if points == rangeMarkerPoints { return }
        rangeMarkerPoints = points; markerPose = nil; onRangeSprites(points)
        // Cleared: hidden at once, without waiting for a frame to be drawn.
        if points.isEmpty { if markersShown { markersShown = false; onRangeMarkers([], []) } } else { requestFrame() }
    }
    private func projectMarkers(_ pose: CameraPose) {
        let markers = rangeMarkerPoints
        if markers.isEmpty { markerPose = nil; if markersShown { markersShown = false; onRangeMarkers([], []) }; return }
        if markerPose == pose { return }
        markerPose = pose; markersShown = true
        var w = ByteWriter(); for m in markers { w.double((m.longitude + 180) / 360); w.double(CameraMath.mercatorY(m.latitude)) }
        var input = w.bytes, output = [UInt8](repeating: 0, count: markers.count * 12)
        let n = Int(input.withUnsafeMutableBufferPointer { i in output.withUnsafeMutableBufferPointer { o in rl_project(handle, i.baseAddress, i.count, o.baseAddress, o.count) } })
        let r = ByteReader(output)
        onRangeMarkers(markers, (0..<(max(0, n) * 3)).map { r.float(at: $0 * 4) })
    }
    /// Pins over the map (waypoints, the ruler, a dropped pin): projected after each frame
    /// the camera moved, as A and B; [onPins] gets x, y (pixels) and a visible flag each.
    private var pinPoints: [Coordinate] = []
    private var pinPose: CameraPose?
    var onPins: ([Coordinate], [Float]) -> Void = { _, _ in }
    func pins(_ points: [Coordinate]) {
        pinPoints = points; pinPose = nil
        if points.isEmpty { onPins([], []) } else { requestFrame() }
    }
    private func projectPins(_ pose: CameraPose) {
        let points = pinPoints
        if points.isEmpty || pinPose == pose { return }
        pinPose = pose
        var w = ByteWriter(); for m in points { w.double((m.longitude + 180) / 360); w.double(CameraMath.mercatorY(m.latitude)) }
        var input = w.bytes, output = [UInt8](repeating: 0, count: points.count * 12)
        let n = Int(input.withUnsafeMutableBufferPointer { i in output.withUnsafeMutableBufferPointer { o in rl_project(handle, i.baseAddress, i.count, o.baseAddress, o.count) } })
        let r = ByteReader(output)
        onPins(points, (0..<(max(0, min(n, points.count)) * 3)).map { r.float(at: $0 * 4) })
    }
    /// Press and hold on the map (pixels), when not drawing a route or painting.
    var onLongPress: ((Double, Double) -> Void)?
    /// Status notes for the top of the map ("" hides it): loading until the first tiles are drawn.
    var onStatus: (String) -> Void = { _ in }
    private var loaded = false
    /// Called each time the camera moves (the map's chrome follows it).
    var onCamera: () -> Void = {}
    /// The trail is loaded (its pages can open).
    var onTeAraroa: (TeAraroa) -> Void = { _ in }
    /// The trail once loaded (for its sheets).
    private(set) var teAraroa: TeAraroa?

    /// The renderer's overlay tiles for a tilted view (MapLayers' 3D selection), in points.
    private static func planFocused(_ state: MapLayers.ViewState, _ budget: Int, _ target: Double, _ maxZoom: Int) -> [TileId] {
        let w = Int32(max(1, (Double(state.width) / state.scale).rounded())), h = Int32(max(1, (Double(state.height) / state.scale).rounded()))
        var buffer = [UInt8](repeating: 0, count: 32 * 12)
        let p = state.pose
        let n = buffer.withUnsafeMutableBufferPointer { b in
            rl_plan_focused(w, h, p.longitude, p.latitude, p.zoom, p.bearing, p.pitch, p.elevation, Int32(budget), target, Int32(maxZoom), 1.0, .nan, .nan, .nan, b.baseAddress, b.count)
        }
        let r = ByteReader(buffer)
        return (0..<Int(max(0, n))).map { TileId(Int(r.int(at: $0 * 12)), Int(r.int(at: $0 * 12 + 4)), Int(r.int(at: $0 * 12 + 8))) }
    }

    // ---- Overlays: line groups, the label atlas and placement (TerrainView.kt) ----
    private var layerBatch: MapLayers.Batch?
    private var appliedLayers: MapLayers.Batch?
    /// Line group ids the renderer holds and the batch whose lines it has.
    private var heldLines: (Int64, Set<Int64>)?
    private var parsedLines: (Int64, [Int64])?
    private let lineQueue = DispatchQueue(label: "RazorbackLinePackets", qos: .userInitiated)
    private var parsingLines = false
    private var refusedLines: ([Int64], Double)?
    private var lineRefusals = 0
    private var labelPlacement: (LabelAtlas, [UInt8])?
    private var appliedPlacement: (LabelAtlas, [UInt8])?
    private var curveAtlas: LabelAtlas?, curveSet: LabelPlacement.Curves?, curvePose: (CameraPose, Int32, Int32)?
    private var labelPose: CameraPose?, labelSize: (Int32, Int32) = (0, 0), labelTime = 0.0
    private var labelVisible: [UInt8]?, labelVisiblePrevious: [UInt8]?, labelVisibilityRevision: Int64 = -1
    private var submittedPose: CameraPose?
    private var layerView = MapLayers.ViewState()
    /// Names further than this many screen widths from the view's centre are not shown.
    private static let FAR_LABEL_SCREENS = TopographyStyle.FAR_LABEL_SCREENS
    private func mapLayers(_ batch: MapLayers.Batch) { layerBatch = batch; prepareMapLines(); requestFrame() }
    private func placeMapLabels(_ atlas: LabelAtlas, _ selection: [UInt8]) {
        if let p = labelPlacement, p.0 === atlas && p.1 == selection { return }
        labelPlacement = (atlas, selection)
        requestFrame()
    }
    /// Sends the batch's line groups to the renderer off the main thread (bodies only
    /// for groups it does not hold); a refused packet backs off.
    private func prepareMapLines() {
        guard handle != 0, !parsingLines, let batch = layerBatch else { return }
        let scene = handle, ids = batch.lines.map { $0.id }
        if let p = parsedLines, p.0 == scene && p.1 == ids { return }
        if let r = refusedLines, r.0 == ids && CACurrentMediaTime() < r.1 { return }
        parsingLines = true
        let held = heldLines.flatMap { $0.0 == scene ? $0.1 : nil } ?? []
        let lines = batch.lines
        lineQueue.async { [weak self] in
            var packet = LineGroup.packet(lines, held)
            var result = packet.withUnsafeMutableBufferPointer { rl_cartography(scene, $0.baseAddress, $0.count) }
            if result == 2 { packet = LineGroup.packet(lines, []); result = packet.withUnsafeMutableBufferPointer { rl_cartography(scene, $0.baseAddress, $0.count) } }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.parsingLines = false
                if result != 1 {
                    let wait = min(30.0, 0.25 * Double(1 << min(self.lineRefusals, 7))); self.lineRefusals += 1
                    self.refusedLines = (ids, CACurrentMediaTime() + wait)
                    NSLog("Razorback: overlay lines refused (%d)", result)
                    return
                }
                self.lineRefusals = 0; self.refusedLines = nil
                self.heldLines = (scene, Set(ids)); self.parsedLines = (scene, ids); self.requestFrame()
                if let b = self.layerBatch, b.lines.map({ $0.id }) != ids { self.prepareMapLines() }
            }
        }
    }
    /// Uploads a newly published batch's atlas (whole, changed rows, or metadata only)
    /// once its lines are in the renderer; then the names' placement.
    private func applyLayers() {
        if let batch = layerBatch, batch !== appliedLayers {
            prepareMapLines()
            let ids = batch.lines.map { $0.id }
            if let p = parsedLines, p.0 == handle && p.1 == ids {
                let atlas = batch.atlas, old = appliedLayers?.atlas
                let changedAtlas = atlas !== old
                let band: [Int]? = changedAtlas && old != nil && atlas.rgba === old!.rgba && atlas.height == old!.height ? raster.changedRows(old!.revision, atlas.revision) : nil
                var metadata = atlas.metadata
                func whole() -> Bool {
                    atlas.rgba.read { px in metadata.withUnsafeMutableBufferPointer { m in
                        rl_label_atlas(handle, Int32(atlas.width), Int32(atlas.height), UnsafeMutablePointer(mutating: px.baseAddress), px.count, m.baseAddress, m.count) != 0 } }
                }
                let ready: Bool
                if !changedAtlas { ready = true }
                else if let b = band {
                    if b.isEmpty { ready = metadata.withUnsafeMutableBufferPointer { rl_label_metadata(handle, $0.baseAddress, $0.count) } != 0 }
                    else {
                        let rows = atlas.rgba.read { px in metadata.withUnsafeMutableBufferPointer { m in
                            rl_label_atlas_rows(handle, Int32(atlas.width), Int32(atlas.height), Int32(b[0]), UnsafeMutablePointer(mutating: px.baseAddress! + b[0] * atlas.width * 4), (b[1] - b[0]) * atlas.width * 4, m.baseAddress, m.count) } }
                        ready = rows == 1 ? true : whole()
                    }
                } else { ready = whole() }
                if ready { appliedLayers = batch; if changedAtlas { labelPose = nil; appliedPlacement = nil } }
            }
        }
        guard let placement = labelPlacement, placement.0 === appliedLayers?.atlas else { return }
        let atlas = placement.0
        if curveAtlas !== atlas { curveAtlas = atlas; curveSet = LabelPlacement.curves(atlas) }
        let (w, h) = pixelSize
        if let curves = curveSet, let drawn = submittedPose, let layers = layers {
            if !(appliedPlacement.map { $0.0 === placement.0 && $0.1 == placement.1 } ?? false) || !(curvePose.map { $0.0 == drawn && $0.1 == w && $0.2 == h } ?? false) {
                let scene = handle
                var merged = layers.placement.withCurves(atlas, curves, placement.1, { input, output in
                    var i = input
                    return Int(i.withUnsafeMutableBufferPointer { a in output.withUnsafeMutableBufferPointer { o in rl_project_curve(scene, a.baseAddress, a.count, o.baseAddress, o.count) } })
                }, Int(w), Int(h), Float(pixelScale), drawn.zoom)
                if merged.withUnsafeMutableBufferPointer({ rl_place_labels(handle, $0.baseAddress, $0.count) }) != 0 { appliedPlacement = placement; curvePose = (drawn, w, h) }
            }
        } else if !(appliedPlacement.map { $0.0 === placement.0 && $0.1 == placement.1 } ?? false) {
            var bytes = placement.1
            if bytes.withUnsafeMutableBufferPointer({ rl_place_labels(handle, $0.baseAddress, $0.count) }) != 0 { appliedPlacement = placement }
        }
    }
    /// After a frame: the names projected for the camera drawn (terrain-hidden ones left
    /// out once two readings agree, far ones dropped), for background placement.
    private func projectLabels(_ pose: CameraPose, _ w: Int32, _ h: Int32) {
        guard let atlas = appliedLayers?.atlas, !atlas.labels.isEmpty, let layers = layers else { return }
        let count = atlas.labels.count
        var visible = [UInt8](repeating: 0, count: count)
        let revision = visible.withUnsafeMutableBufferPointer { rl_label_visibility(handle, $0.baseAddress, $0.count, Int32(count)) }
        if revision != labelVisibilityRevision {
            labelVisibilityRevision = revision; labelVisiblePrevious = labelVisible
            labelVisible = revision < 0 ? nil : visible; labelPose = nil
        }
        let now = CACurrentMediaTime()
        if labelPose == pose && labelSize == (w, h) || now - labelTime < (gestures.active ? 0.1 : 0.033) { return }
        var points = atlas.points
        var output = [UInt8](repeating: 0, count: count * 12)
        let n = Int(points.withUnsafeMutableBufferPointer { p in output.withUnsafeMutableBufferPointer { o in rl_project(handle, p.baseAddress, p.count, o.baseAddress, o.count) } })
        let r = ByteReader(output)
        var positions = (0..<(max(0, n) * 3)).map { r.float(at: $0 * 4) }
        if let v = labelVisible, v.count == n {
            let before = labelVisiblePrevious.flatMap { $0.count == n ? $0 : nil }
            for i in 0..<n where v[i] == 0 && (before == nil || before![i] == 0) { positions[i * 3 + 2] = 0 }
        }
        // Far beyond the view (towards the horizon when tilted): not shown.
        let span = Double(max(w, h)) / pixelScale / (512.0 * pow(2.0, pose.zoom))
        let limit = span * TerrainView.FAR_LABEL_SCREENS, cx = (pose.longitude + 180) / 360, cy = CameraMath.mercatorY(pose.latitude)
        let pr = ByteReader(atlas.points)
        for i in 0..<min(n, count) where (i + 1) * 16 <= atlas.points.count && atlas.labels[i].label.path.isEmpty {
            var c = pr; c.at = i * 16
            let x = c.double(), y = c.double()
            if hypot(x - cx, y - cy) > limit { positions[i * 3 + 2] = 0 }
        }
        if curveAtlas === atlas && positions.count == count * 3, let set = curveSet {
            let scene = handle
            LabelPlacement.project(atlas, set, &positions) { input, output in
                var i = input
                return Int(i.withUnsafeMutableBufferPointer { a in output.withUnsafeMutableBufferPointer { o in rl_project_curve(scene, a.baseAddress, a.count, o.baseAddress, o.count) } })
            }
        }
        labelPose = pose; labelSize = (w, h); labelTime = now
        layers.projected(atlas, positions, Int(w), Int(h), Float(pixelScale))
    }

    private var pixelScale: Double { Double(metalLayer.contentsScale) }
    var pixelScaleValue: Double { pixelScale }
    var pixelDimensions: (Int, Int) { let (w, h) = pixelSize; return (Int(w), Int(h)) }

    // ---- Touch (TerrainGestures) ----
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.began(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.moved(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.ended(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.ended(touches, cancelled: true) }
    func gestureEnded() { recenterPending = true; cameraChanged = true }
    /// The drawn ground's height under pixel ([x], [y]), or nil (the renderer's pick snapshot).
    func pickHeight(_ x: Double, _ y: Double) -> Double? {
        guard handle != 0 else { return nil }
        let (w, h) = pixelSize, s = loader.settings
        var out = [UInt8](repeating: 0, count: 24)
        let ok = out.withUnsafeMutableBufferPointer { b in
            rl_pick_snapshot(handle, x, y, w, h, pose.longitude, pose.latitude, pose.zoom + log2(pixelScale), pose.bearing, pose.pitch, pose.elevation, s.threeD ? 1 : 0, s.relief, b.baseAddress, b.count)
        }
        guard ok != 0 else { return nil }
        let v = out.withUnsafeBytes { Double(bitPattern: UInt64(littleEndian: $0.load(fromByteOffset: 16, as: UInt64.self))) }
        return v.isFinite ? v : nil
    }
    private var pixelSize: (Int32, Int32) {
        let s = metalLayer.contentsScale
        return (Int32(max(1, (bounds.width * s).rounded())), Int32(max(1, (bounds.height * s).rounded())))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let (w, h) = pixelSize
        metalLayer.drawableSize = CGSize(width: CGFloat(w), height: CGFloat(h))
        if handle == 0 && w > 1 && h > 1 {
            NSLog("Razorback: creating the renderer (%d x %d)", w, h)
            // Layers > Advanced > GPU textures (applies when the renderer starts).
            rl_texture_backend(0) // Automatic (the choice left Advanced)
            handle = rl_create(Unmanaged.passUnretained(metalLayer).toOpaque(), w, h)
            NSLog("Razorback: renderer %lld", handle)
            if handle != 0 { start() } else { NSLog("Razorback: the renderer could not start") }
        }
        cameraChanged = true
    }
    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        applyFrameRate()
        // The renderer asks for a frame when GPU work completes (TerrainView.kt registerFrameWake).
        // Retained for the renderer's life (one small object; never freed under a late call).
        let box = Unmanaged.passRetained(readySignal).toOpaque()
        readySignal.view = self
        rl_frame_wake(handle, { context in
            guard let context = context else { return }
            let signal = Unmanaged<ReadySignal>.fromOpaque(context).takeUnretainedValue()
            if signal.raise() { DispatchQueue.main.async { signal.clear(); signal.view?.requestFrame() } }
        }, box)
        // While the map sleeps, a look once a second: planning, idle preparation, coverage.
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self, let link = self.link, link.isPaused else { return }
            self.idleFrames = TerrainView.IDLE_FRAMES - 1; link.isPaused = false
        }
        // Room above the loader's limits (96 images, 48 terrain tiles) for the view's
        // backdrop and idle tiles: at the limits exactly, each upload past them dropped
        // a tile the view still wanted, which then loaded again, round and round.
        // Android's value on most phones (TerrainView.kt: memoryClass/2 up to 128): up to
        // 160 images and 192 terrain tiles within 128 images' and 192 heights' memory.
        rl_tile_budget(handle, Int32(TerrainView.tileBudget))
        // The overlay texture pool from the device's memory (TerrainView.kt overlayLayers).
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)
        rl_overlay_budget(handle, gb <= 3.2 ? 16 : gb <= 4.2 ? 24 : gb <= 6.2 ? 40 : 48)
    }
    // ---- Power saving and resolution while moving (Layers > Advanced) ----
    private static let displayPreferences = UserDefaults(suiteName: "display") ?? .standard
    /// Layers > Advanced > GPU textures: 0 automatic, 1 compatibility, 2 texture arrays
    /// (TerrainView.kt textureBackend); read when the renderer starts.
    static var textureBackend: Int {
        get { displayPreferences.integer(forKey: "textureBackend").coerceIn(0, 2) }
        set { displayPreferences.set(newValue.coerceIn(0, 2), forKey: "textureBackend") }
    }
    /// Saves battery: up to 20 frames a second at lower resolution; labels and map layers
    /// update less often.
    var powerSaving: Bool = TerrainView.displayPreferences.bool(forKey: "powerSaving") {
        didSet { TerrainView.displayPreferences.set(powerSaving, forKey: "powerSaving"); loader.powerSaving = powerSaving; applyFrameRate() }
    }
    /// Fewer pixels while a gesture moves the map, a full frame once it stops (on by
    /// default on phones with 4 GB of memory or less, as Android).
    /// Lower resolution while moving: on for phones with 4 GB or less (the choice left Advanced).
    var motionResolution: Bool = ProcessInfo.processInfo.physicalMemory <= UInt64(4.2 * Double(1 << 30)) {
        didSet { TerrainView.displayPreferences.set(motionResolution, forKey: "motionResolution") }
    }
    private var appliedScale: Float = -1, appliedPrepare: Float = -1
    private func applyFrameRate() {
        guard let link = link else { return }
        if powerSaving { link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 20) }
        else { link.preferredFrameRateRange = .default }
    }
    private func applyRenderScale() {
        // Lower resolution while moving saves GPU work in 3D only: a flat map is cheap to draw and
        // its fine print (NZ Topo above all) would blur, so it stays at full resolution.
        let scale: Float = powerSaving ? 0.6 : (motionResolution && gestures.active && loader.settings.threeD ? 0.75 : 1)
        let prepare: Float = powerSaving ? 0.6 : (motionResolution ? 0.75 : 1)
        if scale != appliedScale || prepare != appliedPrepare { rl_render_scale(handle, scale, prepare); appliedScale = scale; appliedPrepare = prepare }
    }
    /// MapSettings' style as the renderer reads it (TerrainView.configure).
    private func stylePacket(_ s: MapSettings.State) -> [UInt8] {
        var out: [UInt8] = []
        func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        let base: Int32 = s.base == .LINZ ? 0 : s.base == .SATELLITE ? 1 : 2
        i32(base); i32(s.natural ? 1 : 0); i32(s.hillshade ? 1 : 0)
        withUnsafeBytes(of: s.relief.bitPattern.littleEndian) { out.append(contentsOf: $0) }
        // The clear sky by day, the night gradient in dark mode (the website's colours).
        i32(s.sky >> 24 == 0 ? (traitCollection.userInterfaceStyle == .dark ? NIGHT_SKY : CLEAR_SKY) : s.sky); i32(s.threeD ? 1 : 0)
        i32(s.slope ? 1 : 0)
        return out
    }
    /// The wanted tiles as the renderer's demand packet: counts, then (z, x, y) for terrain then imagery.
    private func demand(_ wanted: [(TileLoader.Source, Int)]) -> [UInt8] {
        let g = wanted.filter { $0.0.geometry }.map { $0.0.id }, i = wanted.filter { !$0.0.geometry }.map { $0.0.id }
        var out: [UInt8] = []
        func i32(_ v: Int) { withUnsafeBytes(of: Int32(v).littleEndian) { out.append(contentsOf: $0) } }
        i32(g.count); i32(i.count)
        for id in g + i { i32(id.z); i32(id.x); i32(id.y) }
        return out
    }
    private func plan() {
        let width = Int(bounds.width.rounded()), height = Int(bounds.height.rounded())
        if width < 1 || height < 1 { return }
        // What the renderer holds now: it drops tiles past its budget, and those load again.
        refreshResidency()
        let (pw, ph) = pixelDimensions
        let focus = surfaceFocus.current(pose, pw, ph, pixelScale, TerrainView.millis())
        let index = coverageIndex
        let covered: (TileLoader.Source, Bool) -> Bool = { source, ancestors in
            (source.geometry ? index.geometry : index.images).complete(source.id, allowAncestors: ancestors)
        }
        let wanted = loader.plan(pose, width, height, focus: focus, covered: covered)
        let packet = demand(wanted)
        if packet != appliedDemand { demandPacket = packet }
        loader.movement(gestures.active)
        loader.request(wanted, resident: { resident.contains($0) }, covered: covered)
        // Imagery a little ahead of a moving camera, into the RAM cache.
        if gestures.active { loader.predict(plannedPose, pose, width, height, gestureStarted: !plannedInGesture) }
        plannedInGesture = gestures.active; plannedPose = pose
        if !gestures.active && CACurrentMediaTime() - moved > 0.65 { loader.prepareIdle(pose, width, height, room: room) { resident.contains($0) } }
        loader.updateCoverage(pose)
        cameraChanged = false
        planned = CACurrentMediaTime()
    }
    static func millis() -> Int64 { Int64(CACurrentMediaTime() * 1000) }
    private var plannedPose: CameraPose?, plannedInGesture = false
    // ---- Drawing only when something changed (TerrainView.kt requestFrame, frameWake) ----
    /// Wakes from other threads, coalesced (at most one hop to the main thread waiting).
    final class ReadySignal {
        private let lock = NSLock(); private var raised = false
        weak var view: TerrainView?
        func raise() -> Bool { lock.lock(); defer { lock.unlock() }; if raised { return false }; raised = true; return true }
        func clear() { lock.lock(); raised = false; lock.unlock() }
    }
    private let readySignal = ReadySignal()
    private var heartbeat: Timer?
    /// A frame is wanted (main thread): the display link runs again if it was asleep.
    private var drawPending = true
    private var idleFrames = 0
    /// Frames with nothing to draw before the display link sleeps.
    private static let IDLE_FRAMES = 12
    /// When the renderer asked to draw again (names fading in or out), or 0.
    private var adaptiveAt = 0.0
    func requestFrame() {
        drawPending = true; idleFrames = 0
        if let link = link, link.isPaused { link.isPaused = false }
    }
    // ---- Detail focus and recentring (TerrainView.kt surfaceFocus, recenter) ----
    private let surfaceFocus = SurfaceFocusTracker()
    /// New terrain or imagery drawn: the measured focus may have moved.
    private var focusCoverDirty = false
    /// After a gesture (and on new terrain) the map's pivot moves onto the ground under
    /// the view's centre, the eye unchanged.
    private var recenterPending = true
    private var appliedDemand: [UInt8]?
    private var coverageIndex = (geometry: ResidentCoverage.Index([]), images: ResidentCoverage.Index([]))
    private var focusWakeAt = 0.0
    /// Provisional terrain interiors waiting to upload (TerrainView.kt offerInterior).
    private var interiors: [TileId: (Int64, [UInt8])] = [:]
    /// How many uploads a frame takes (measured upload and render costs).
    private let admission = UploadAdmission()
    private func interior(_ id: TileId, _ token: Int64, _ packet: [UInt8]?) {
        if let p = packet { interiors[id] = (token, p) }
        else {
            if interiors[id]?.0 == token { interiors[id] = nil }
            if handle != 0 { rl_clear_interior(handle, Int32(id.z), Int32(id.x), Int32(id.y), token) }
        }
        requestFrame()
    }
    /// The ground under the view's centre (the renderer's depth): longitude, latitude, height.
    private func centrePoint(_ w: Int32, _ h: Int32) -> [Double]? {
        var out = [UInt8](repeating: 0, count: 24)
        let ok = out.withUnsafeMutableBufferPointer { rl_pick(handle, Double(w) * 0.5, Double(h) * 0.5, $0.baseAddress, $0.count) }
        guard ok != 0 else { return nil }
        var r = ByteReader(out)
        let p = [r.double(), r.double(), r.double()]
        return p.allSatisfy { $0.isFinite } ? p : nil
    }
    private var residencyBuffer = [UInt8](repeating: 0, count: 8 + 1024 * 8)
    static let tileBudget = 128
    /// Spare room in the renderer's budget (rl_tile_budget), counted within its memory
    /// cap: 128 images, 96 terrain tiles.
    private func room(_ geometry: Bool) -> Int {
        let held = resident.filter { $0.geometry == geometry }.count
        return (geometry ? TerrainView.tileBudget * 3 / 4 : TerrainView.tileBudget) - held
    }
    /// Uploads since launch (loading diagnostics and the periodic log).
    private(set) var uploads = 0
    /// The renderer's resident tiles (TerrainView.kt refreshResidency).
    private func refreshResidency() {
        guard handle != 0 else { resident.removeAll(); return }
        for _ in 0..<2 {
            let ok = residencyBuffer.withUnsafeMutableBufferPointer { rl_residency(handle, $0.baseAddress, $0.count) }
            if ok != 0, let r = Residency.parse(residencyBuffer) {
                resident = Set(r.geometry.map { TileLoader.Source(id: $0, geometry: true) } + r.images.map { TileLoader.Source(id: $0, geometry: false) })
                coverageIndex = (ResidentCoverage.Index(r.geometry), ResidentCoverage.Index(r.images))
                return
            }
            // More tiles than the buffer holds: twice the room, once (at most 64k tiles).
            if residencyBuffer.count >= 8 + 65_536 * 8 { return }
            residencyBuffer = [UInt8](repeating: 0, count: residencyBuffer.count * 2)
        }
    }
    @objc private func frame(_ link: CADisplayLink) {
        guard handle != 0 else { return }
        let started = CACurrentMediaTime()
        let animating = gestures.step()
        var changed = false
        if !styleApplied {
            var packet = stylePacket(loader.settings)
            styleApplied = packet.withUnsafeMutableBufferPointer { rl_configure(handle, $0.baseAddress, $0.count) } != 0
            changed = changed || styleApplied
        }
        // Replan when the camera moved (leading edge, then at most every 50 ms: PlanCadence), and now and then.
        if cameraChanged && started - planned >= 0.05 || started - planned > 1.0 { plan() }
        else if cameraChanged { drawPending = true }
        if let layers = layers {
            let (w, h) = pixelDimensions
            let state = MapLayers.ViewState(pose: pose, width: w, height: h, scale: pixelScale, gesture: gestures.active, powerSaving: powerSaving)
            if state != layerView { layerView = state; layers.update(state); layers.refresh() }
        }
        if var packet = demandPacket {
            if packet.withUnsafeMutableBufferPointer({ rl_demand(handle, $0.baseAddress, $0.count) }) != 0 { appliedDemand = packet; demandPacket = nil; changed = true }
        }
        // A busy GPU: the newest camera waits for the next frame, no older frames queue.
        if rl_gpu_backlog(handle) >= 2 { drawPending = true; return }
        // Uploads (TerrainView.kt drawFrame, UploadAdmission): the view's best-ranked tile
        // first; while still, the idle allowance; while moving, a bounded minimum keeps
        // terrain and imagery refining; a tile nothing shows yet always goes first.
        var uploaded = 0, geometryChanged = false
        let backlog = Int(rl_gpu_backlog(handle))
        let stationary = submittedPose == pose && !gestures.active
        let frameNanos = Int64(max(0.004, link.targetTimestamp - link.timestamp) * 1e9)
        let lateness = Int64(max(0, started - link.timestamp) * 1e9)
        let allowance = admission.allowance(gestures.active, frameNanos, lateness, stationary: stationary)
        var count = 0, bytes = 0, geometryThisFrame = 0, imagesThisFrame = 0
        let uploadStart = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds - uploadStart) }
        while let tile = loader.peekReady() {
            // A tile loaded ahead goes up only into spare room, never in place of the view's.
            if resident.contains(tile.source) || (loader.isWarm(tile.source) && room(tile.source.geometry) <= 2) { loader.takeReady(tile.source); continue }
            let kind: UploadAdmission.Kind = tile.source.geometry ? .geometry : .image
            let index = tile.source.geometry ? coverageIndex.geometry : coverageIndex.images
            let urgent = !index.complete(tile.source.id, allowAncestors: true)
            let now = Int64(DispatchTime.now().uptimeNanoseconds)
            let minimum = !stationary && !urgent && admission.movementMinimum(kind, elapsed(), count, bytes, tile.bytes.count, backlog, geometryThisFrame, imagesThisFrame, now)
            if !minimum && !admission.allows(kind, elapsed(), count, bytes, tile.bytes.count, allowance, backlog, urgent: urgent, starvedIdle: stationary) { drawPending = true; break }
            loader.takeReady(tile.source)
            var payload = [UInt8](tile.bytes)
            let id = tile.source.id
            let began = elapsed()
            let result = payload.withUnsafeMutableBufferPointer { b -> Int32 in
                tile.source.geometry ? rl_upload_geometry_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), b.baseAddress, b.count)
                    : rl_upload_image_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), b.baseAddress, b.count)
            }
            admission.uploaded(kind, elapsed() - began)
            if minimum { admission.movementUploaded(kind, Int64(DispatchTime.now().uptimeNanoseconds)) }
            count += 1; bytes += tile.bytes.count
            if tile.source.geometry { geometryThisFrame += 1 } else { imagesThisFrame += 1 }
            if result == 1 {
                resident.insert(tile.source); uploaded += 1; uploads += 1; geometryChanged = geometryChanged || tile.source.geometry
                if tile.source.geometry { interiors[id] = nil }
                if !loaded { loaded = true; onStatus("") }
            } else { NSLog("Razorback: upload %@ %@: %d", tile.source.geometry ? "terrain" : "image", id.description, result) }
        }
        // Provisional interiors are terrain uploads too: at most two a frame, oldest first.
        var interiorsSent = 0
        for (id, entry) in interiors.sorted(by: { $0.value.0 < $1.value.0 }) {
            if interiorsSent >= 2 || CACurrentMediaTime() - started > 0.008 { drawPending = true; break }
            interiors[id] = nil
            if resident.contains(TileLoader.Source(id: id, geometry: true)) { continue }
            var packet = entry.1
            if packet.withUnsafeMutableBufferPointer({ rl_upload_interior(handle, Int32(id.z), Int32(id.x), Int32(id.y), entry.0, $0.baseAddress, $0.count) }) != 0 {
                geometryChanged = true; changed = true
            }
            interiorsSent += 1
        }
        // More waiting: the next frame continues.
        if loader.readyCount > 0 { drawPending = true }
        if uploaded > 0 { refreshResidency(); focusCoverDirty = true }
        let layersBefore = appliedLayers, placementBefore = appliedPlacement?.1
        applyLayers()
        if appliedLayers !== layersBefore || appliedPlacement?.1 != placementBefore { changed = true }
        if coverage.0 != appliedCoverage {
            let c = coverage
            let ok: UInt8
            if var grid = c.1, let b = c.2 { ok = grid.withUnsafeMutableBufferPointer { rl_coverage(handle, $0.baseAddress, $0.count, b[0], b[1], b[2], b[3]) } }
            else { ok = rl_coverage(handle, nil, 0, 0, 0, 0, 0) }
            if ok != 0 { appliedCoverage = c.0; changed = true }
        }
        if var packet = routePacket {
            if packet.withUnsafeMutableBufferPointer({ rl_routes(handle, $0.baseAddress, $0.count) }) != 0 { routePacket = nil; changed = true }
        }
        if inspection.0 != appliedInspection {
            let p = inspection.1
            if rl_inspect(handle, p?.longitude ?? 0, p?.latitude ?? 0, p != nil ? 1 : 0) != 0 { appliedInspection = inspection.0; changed = true }
        }
        if gpsPoint.0 != appliedGps {
            let p = gpsPoint.1
            if rl_location(handle, p?.longitude ?? 0, p?.latitude ?? 0, p != nil ? 1 : 0) != 0 { appliedGps = gpsPoint.0; changed = true }
        }
        let scaleBefore = (appliedScale, appliedPrepare)
        applyRenderScale()
        if scaleBefore != (appliedScale, appliedPrepare) { changed = true }
        // Draw only when something changed, the renderer asked (names fading), or the map
        // moves; otherwise the display link sleeps until a change or the renderer wakes it.
        let adaptiveDue = adaptiveAt > 0 && started >= adaptiveAt
        let draw = drawPending || changed || uploaded > 0 || animating || gestures.active || adaptiveDue || submittedPose != pose
        if !draw {
            idleFrames += 1
            if idleFrames >= TerrainView.IDLE_FRAMES {
                link.isPaused = true
                if adaptiveAt > 0 {
                    let wait = max(0, adaptiveAt - CACurrentMediaTime())
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.requestFrame() }
                }
            }
            return
        }
        drawPending = false; idleFrames = 0
        if adaptiveDue { adaptiveAt = 0 }
        let (w, h) = pixelSize
        rl_prepare_frame(handle, 4_000_000, cameraChanged || gestures.active ? 0 : 1)
        guard rl_acquire(handle, w, h) > 0 else { drawPending = true; return }
        // Keep the eye clear of the terrain (TerrainView.kt): the renderer reports the
        // floor under the camera and the ground under the view's centre; out of a
        // gesture the camera is lifted above it.
        var ground = Float.nan, groundZoom = -1
        do {
            var out = [UInt8](repeating: 0, count: 12)
            let p = pose
            let ok = out.withUnsafeMutableBufferPointer { b in
                rl_camera_safety(handle, w, h, p.longitude, p.latitude, p.zoom + log2(pixelScale), p.bearing, p.pitch, p.elevation, b.baseAddress, b.count)
            }
            if ok != 0 {
                let r = ByteReader(out)
                ground = r.float(at: 4); groundZoom = Int(r.float(at: 8))
                let floor = r.float(at: 0)
                if !gestures.active && floor.isFinite && floor > p.elevation + 0.01 {
                    pose = CameraMath.clearTerrain(p, Int(h), pixelScale, Double(floor - p.elevation))
                    var again = [UInt8](repeating: 0, count: 12)
                    let q = pose
                    if again.withUnsafeMutableBufferPointer({ b in rl_camera_safety(handle, w, h, q.longitude, q.latitude, q.zoom + log2(pixelScale), q.bearing, q.pitch, q.elevation, b.baseAddress, b.count) }) != 0 {
                        let next = ByteReader(again).float(at: 0)
                        if next.isFinite && next > q.elevation + 0.01 { pose = CameraMath.clearTerrain(q, Int(h), pixelScale, Double(next - q.elevation)) }
                    }
                }
            }
        }
        // Refined terrain changes the pivot, not the physical eye.
        let shouldRecenter = ground.isFinite && groundZoom >= 0 && !gestures.active && (geometryChanged || recenterPending)
        revision += 1
        if revision == 1 || revision % 300 == 0 { NSLog("Razorback: frame %lld, %d tiles resident, %d uploads", revision, resident.count, uploads) }
        let rendered = pose
        let renderStarted = DispatchTime.now().uptimeNanoseconds
        let shown = rl_render(handle, w, h, rendered.longitude, rendered.latitude, rendered.zoom + log2(pixelScale), rendered.zoom, rendered.bearing, rendered.pitch, rendered.elevation, revision, 0, 0)
        admission.rendered(Int64(DispatchTime.now().uptimeNanoseconds - renderStarted))
        if shown > 1 { adaptiveAt = CACurrentMediaTime() + Double(shown - 2) / 1000 }
        if shown > 0 {
            submittedPose = rendered; projectLabels(rendered, w, h)
            // Names along curves follow the frame just drawn: once more after the camera stops.
            if curveSet != nil && curvePose?.0 != rendered { drawPending = true }
            var out = [UInt8](repeating: 0, count: 2048 * 12)
            let n = Int(out.withUnsafeMutableBufferPointer { rl_waypoints(handle, $0.baseAddress, $0.count) })
            let r = ByteReader(out)
            projected = (0..<(max(0, min(n, 2048)) * 3)).map { r.float(at: $0 * 4) }
            projectMarkers(rendered)
            projectPins(rendered)
            // The detail focus: the ground under the view's centre, measured after frames.
            let now = TerrainView.millis()
            let sample = surfaceFocus.needsSample(rendered, Int(w), Int(h), pixelScale, now, focusCoverDirty, gestures.active)
            if sample || shouldRecenter {
                let point = centrePoint(w, h)
                if surfaceFocus.update(rendered, Int(w), Int(h), pixelScale, now, point) { cameraChanged = true }
                focusCoverDirty = false
                if shouldRecenter {
                    recenterPending = false
                    if let p = point, let next = CameraMath.recenter(rendered, Int(h), pixelScale, p[2]), pose == rendered { pose = next }
                }
            } else if surfaceFocus.pending(rendered, Int(w), Int(h), pixelScale, focusCoverDirty), focusWakeAt <= started {
                focusWakeAt = started + 0.24
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in self?.requestFrame() }
            }
        } else { drawPending = true }
    }
    deinit {
        layers?.close()
        heartbeat?.invalidate()
        link?.invalidate()
        if handle != 0 { rl_destroy(handle) }
    }
}
