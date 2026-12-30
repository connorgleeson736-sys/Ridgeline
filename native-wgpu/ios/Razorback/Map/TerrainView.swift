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
    var pose = TerrainView.savedPose() { didSet { if pose != oldValue { cameraChanged = true; moved = CACurrentMediaTime(); onCamera() } } }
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
        let raster = self.raster, loader = self.loader, focus = self.surfaceFocus
        let deps = MapLayers.Dependencies(
            fetch: { url, rank, done in loader.layerFetch(url, rank, done) },
            vectorUrl: { loader.vectorUrl($0, $1, $2) },
            warm: { loader.warm($0) },
            settings: { loader.settings },
            plan: { state, budget, target, maxZoom in
                // The ground under the view's centre (as Android's MapLayers): tilted over
                // hills, the finest lines go where the picture is, not the sea-level pivot.
                let f = focus.current(state.pose, state.width, state.height, state.scale, TerrainView.millis())
                return TerrainView.planFocused(state, budget, target, maxZoom, f) },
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
        // iOS allows no GPU work in the background: frames stop when the app leaves the
        // screen, and after the background the renderer starts afresh (TerrainView.kt
        // surfaceDestroyed / surfaceCreated). Uploads and overlay paints the system
        // dropped meanwhile were recorded as done: tiles showed another tile's imagery
        // or none, and tracks went missing, until the app was closed.
        let centre = NotificationCenter.default
        // Only inactive (a swipe at the home indicator, Control Center, a call banner): the map
        // keeps drawing and its place is kept; pausing there froze it for a moment as a bar was
        // swiped up from its lowest stop. It stops in the background.
        centre.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.savePose() }
        centre.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.suspend(background: true) }
        centre.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resume() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    /// Dark mode on or off (the phone, or Layers > Advanced > Theme): the sky follows.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { styleApplied = false; if !suspended { dropFrame() }; requestFrame() }
    }
    /// Settings changed (MainActivity's mapSettings.onChange): the renderer's style,
    /// what it must load again, the flat or tilted camera and the overlays.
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
    func dimension(_ threeD: Bool) { gestures.tiltChanged(threeD ? TerrainView.TILT : 0); pose = pose.copy(pitch: threeD ? TerrainView.TILT : 0, elevation: threeD ? pose.elevation : 0); if threeD { aim(at: pose) } }
    private static let TILT: Float = 58
    /// The compass tapped: north up; already north, straight down; already that, tilted again
    /// (when the map has terrain to tilt to).
    func compass() {
        let p = pose, turned = ((p.bearing + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
        let (w, h) = pixelDimensions, x = Double(w) * 0.5, y = Double(h) * 0.5 * (1 - CameraMath.shift)
        if abs(turned) > 1 { northUp() }
        else if p.pitch > 1 { gestures.ease(zoom: p.zoom, bearing: p.bearing - turned, pitch: 0, x, y) }
        else if loader.settings.threeD { gestures.ease(zoom: p.zoom, bearing: p.bearing - turned, pitch: TerrainView.TILT, x, y) }
    }
    /// Eases the map back to north up.
    func northUp() {
        let b = pose.bearing, difference = ((b + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
        let (w, h) = pixelDimensions
        if abs(difference) > 0.001 { gestures.ease(zoom: pose.zoom, bearing: b - difference, Double(w) * 0.5, Double(h) * 0.5 * (1 - CameraMath.shift)) }
    }
    /// The renderer's own GPS dot, unused now that LocationView draws it (Follow me).
    private var gpsPoint: (Int, Coordinate?) = (0, nil)
    private var appliedGps = -1
    /// Centres the map on [point], at least [minimumZoom] in.
    func goTo(_ point: Coordinate, _ minimumZoom: Double = 4) {
        pose = pose.copy(longitude: point.longitude, latitude: point.latitude, zoom: max(pose.zoom, minimumZoom).coerceIn(4.0, gestures.maxZoom))
        aim(at: pose)
    }
    // ---- Lines over the map (routes, a tapped track), the inspected point, framing ----
    private var routePacket: [UInt8]?
    /// The lines last given (sent again to a renderer started afresh).
    private var lastRoutes: [UInt8]?
    /// Lines drawn over the map: points, colour (ARGB) and selected waypoint (-1 none);
    /// [shape]: the first path's points along a followed track (TerrainView.routes).
    func routes(_ paths: [([Coordinate], Int32, Int32)], _ shape: [Bool] = [], _ gradient: Steepness.Painted? = nil) {
        let flags: [Bool]? = shape.contains(true) && !paths.isEmpty && shape.count == paths[0].0.count ? shape : nil
        waypointShape = flags ?? []
        var w = ByteWriter()
        w.int(paths.count)
        for (points, color, selected) in paths { w.int(points.count); w.int(color); w.int(selected); for p in points { w.double(p.longitude); w.double(p.latitude) } }
        if let f = flags { w.int(f.count); w.append(f.map { $0 ? UInt8(1) : 0 }) } else if gradient != nil { w.int(0) }
        // Over them, a line in the colours of its gradient.
        if let g = gradient { w.int(g.points.count); for (p, c) in zip(g.points, g.colors) { w.double(p.longitude); w.double(p.latitude); w.int(Int32(bitPattern: c)) } }
        routePacket = w.bytes; lastRoutes = w.bytes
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
        CameraMath.shift = f; labelPose = nil; markerPose = nil; pinPose = nil; dotPose = nil; mePose = nil; cameraChanged = true
    }
    private var focusAnimation: CADisplayLink?
    /// Where the map was last sent (a hut, a route, the location) with nobody having moved it
    /// since: kept in the middle while the ground's height there loads (CameraMath.settled).
    private var aim: (longitude: Double, latitude: Double)?
    private func aim(at view: CameraPose) { aim = (view.longitude, view.latitude); lifted = nil; recenterPending = true }
    /// The camera last lifted clear of the terrain: what was asked for, and what it became.
    private var lifted: (from: CameraPose, to: CameraPose)?
    private var focusFrom = CameraPose(), focusTo = CameraPose(), focusStart = 0.0
    private var focusDuration = 0.9, focusDip = 0.0
    private var focusTurn: Float = 0
    /// The ground's height eased too (slide(to:)).
    private var focusRaises = false
    /// Frames [points] (TerrainView.focus): sized to the map above a sheet; [animate]:
    /// eased there over 900 ms (MapLibre's ease curve), a touch stops it.
    /// [glide]: quicker (0.65 s), and when the target is far off the map zooms out on the way so
    /// the move reads as a pan across, not a blur (opening a route).
    func focus(_ points: [Coordinate], maximumZoom: Double = 14, animate: Bool = false, glide: Bool = false) {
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
        aim(at: target)
        if !animate || w == 0 { pose = target; return }
        move(to: target, size: size, glide: glide)
    }
    /// The ground under the middle has loaded at another height: the view is the same, but its
    /// centre (pose) is now elsewhere, with nobody having moved the map.
    var onSettle: () -> Void = {}
    /// While that change is made (onCamera hears of it as of any other).
    private(set) var settling = false
    /// A glide (glide(to:), focus) is under way.
    var gliding: Bool { focusAnimation != nil }
    /// Back to [view] (an earlier pose) with the same glide as a route or track opening.
    func glide(to view: CameraPose) {
        focusAnimation?.invalidate(); focusAnimation = nil
        let (w, h) = pixelDimensions
        aim(at: view)
        if w == 0 { pose = view; return }
        let visible = Double(max(h - bottomInset, h / 3))
        move(to: view, size: min(Double(w) / pixelScale, visible / pixelScale) * 0.65, glide: true)
    }
    /// A tapped hut to the middle of the map above its page: the same zoom, tilt and bearing. [height]:
    /// the ground's there (as pick gives it), so the hut does not shift once the map has arrived
    /// (in 3D: the flat map lies at no height, and raising the camera would zoom it out).
    /// Nothing when it is there already, or a finger is moving the map.
    func slide(to point: Coordinate, height: Double? = nil) {
        if gestures.active || CameraMath.apart(pose, point.longitude, point.latitude) < CameraMath.CENTRED { return }
        let ground = height.flatMap { loader.settings.threeD && $0.isFinite ? Float($0) : nil } ?? pose.elevation
        let target = pose.copy(longitude: point.longitude, latitude: point.latitude, elevation: ground)
        focusAnimation?.invalidate(); focusAnimation = nil
        aim(at: target)
        if pixelDimensions.0 == 0 { pose = target; return }
        move(to: target, size: 0, glide: true, dips: false, raises: true)
    }
    private func move(to target: CameraPose, size: Double, glide: Bool, dips: Bool = true, raises: Bool = false) {
        focusRaises = raises
        focusFrom = pose; focusTo = target; focusStart = CACurrentMediaTime()
        // The bearing turns the short way round (unchanged for a focus).
        focusTurn = Float((Double(target.bearing - pose.bearing).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
        // Gliding: the zoom that shows both ends at once; below the lower of the two ends'
        // zooms, the path dips to it at the middle (a sine), so both stay in sight.
        focusDuration = glide ? 0.65 : 0.9; focusDip = 0
        if glide && dips {
            let apart = max(abs((target.longitude - pose.longitude) / 360), abs(CameraMath.mercatorY(target.latitude) - CameraMath.mercatorY(pose.latitude)))
            if apart > 0 { focusDip = (min(pose.zoom, target.zoom) - log(size * 0.9 / (512 * apart)) / log(2.0)).coerceIn(0, 6) }
        }
        let link = CADisplayLink(target: self, selector: #selector(focusStep)); link.add(to: .main, forMode: .common); focusAnimation = link
    }
    @objc private func focusStep() {
        if gestures.active { focusAnimation?.invalidate(); focusAnimation = nil; return }
        let f = min(1, (CACurrentMediaTime() - focusStart) / focusDuration), t = TerrainGestures.bezier((0.25, 0.1, 0.25, 1), f)
        let fx = (focusFrom.longitude + 180) / 360, tx = (focusTo.longitude + 180) / 360, fy = CameraMath.mercatorY(focusFrom.latitude), ty = CameraMath.mercatorY(focusTo.latitude)
        pose = pose.copy(longitude: (fx + (tx - fx) * t) * 360 - 180, latitude: CameraMath.latitude(fy + (ty - fy) * t),
                         zoom: (focusFrom.zoom + (focusTo.zoom - focusFrom.zoom) * t - focusDip * sin(.pi * t)).coerceIn(4, gestures.maxZoom), bearing: focusFrom.bearing + focusTurn * Float(t), pitch: focusFrom.pitch + (focusTo.pitch - focusFrom.pitch) * Float(t))
        if focusRaises { pose = pose.copy(elevation: focusFrom.elevation + (focusTo.elevation - focusFrom.elevation) * Float(t)) }
        if f >= 1 { focusAnimation?.invalidate(); focusAnimation = nil; recenterPending = true; requestFrame() }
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
    func rangeMarkers(_ points: [Coordinate]) {
        if points == rangeMarkerPoints { return }
        rangeMarkerPoints = points; markerPose = nil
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
    /// Compare's cursor: a dot on each line at the graph's distance, projected as A and B.
    private var dotPoints: [Coordinate] = []
    private var dotPose: CameraPose?
    private var dotsShown = false
    var onDots: ([Coordinate], [Float]) -> Void = { _, _ in }
    func dots(_ points: [Coordinate]) {
        if points == dotPoints { return }
        dotPoints = points; dotPose = nil
        if points.isEmpty { if dotsShown { dotsShown = false; onDots([], []) } } else { requestFrame() }
    }
    private func projectDots(_ pose: CameraPose) {
        let points = dotPoints
        if points.isEmpty { dotPose = nil; if dotsShown { dotsShown = false; onDots([], []) }; return }
        if dotPose == pose { return }
        dotPose = pose; dotsShown = true
        var w = ByteWriter(); for m in points { w.double((m.longitude + 180) / 360); w.double(CameraMath.mercatorY(m.latitude)) }
        var input = w.bytes, output = [UInt8](repeating: 0, count: points.count * 12)
        let n = Int(input.withUnsafeMutableBufferPointer { i in output.withUnsafeMutableBufferPointer { o in rl_project(handle, i.baseAddress, i.count, o.baseAddress, o.count) } })
        let r = ByteReader(output)
        onDots(points, (0..<(max(0, min(n, points.count)) * 3)).map { r.float(at: $0 * 4) })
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
    /// Where the phone is, projected the same way (LocationView draws it): x, y (pixels) and
    /// a visible flag, or empty when location is off.
    private var mePoint: Coordinate?
    private var mePose: CameraPose?
    var onMe: ([Float]) -> Void = { _ in }
    func me(_ point: Coordinate?) {
        if point == mePoint { return }
        mePoint = point; mePose = nil
        if point == nil { onMe([]) } else { requestFrame() }
    }
    private func projectMe(_ pose: CameraPose) {
        guard let m = mePoint, mePose != pose else { return }
        mePose = pose
        var w = ByteWriter(); w.double((m.longitude + 180) / 360); w.double(CameraMath.mercatorY(m.latitude))
        var input = w.bytes, output = [UInt8](repeating: 0, count: 12)
        let n = Int(input.withUnsafeMutableBufferPointer { i in output.withUnsafeMutableBufferPointer { o in rl_project(handle, i.baseAddress, i.count, o.baseAddress, o.count) } })
        let r = ByteReader(output)
        onMe((0..<(max(0, min(n, 1)) * 3)).map { r.float(at: $0 * 4) })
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
    private static func planFocused(_ state: MapLayers.ViewState, _ budget: Int, _ target: Double, _ maxZoom: Int, _ focus: SurfaceFocus?) -> [TileId] {
        let w = Int32(max(1, (Double(state.width) / state.scale).rounded())), h = Int32(max(1, (Double(state.height) / state.scale).rounded()))
        var buffer = [UInt8](repeating: 0, count: 32 * 12)
        let p = state.pose
        let n = buffer.withUnsafeMutableBufferPointer { b in
            rl_plan_focused(w, h, p.longitude, p.latitude, p.zoom, p.bearing, p.pitch, p.elevation, Int32(budget), target, Int32(maxZoom), 1.0, focus?.longitude ?? .nan, focus?.latitude ?? .nan, focus?.range ?? .nan, b.baseAddress, b.count)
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
                    // Tried again once the wait is over (as Android): left until the next batch,
                    // the roads and trails stayed missing until the map moved.
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.02) { [weak self] in self?.prepareMapLines() }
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
        if let v = heldFrame, v.frame.size != bounds.size { dropFrame() }
        let (w, h) = pixelSize
        metalLayer.drawableSize = CGSize(width: CGFloat(w), height: CGFloat(h))
        if handle == 0 && w > 1 && h > 1 && !suspended { createRenderer(w, h) }
        cameraChanged = true
    }
    private func createRenderer(_ w: Int32, _ h: Int32) {
        NSLog("Razorback: creating the renderer (%d x %d)", w, h)
        // Layers > Advanced > GPU textures (applies when the renderer starts).
        rl_texture_backend(0) // Automatic (the choice left Advanced)
        handle = rl_create(Unmanaged.passUnretained(metalLayer).toOpaque(), w, h)
        NSLog("Razorback: renderer %lld", handle)
        if handle != 0 { start(); watchLoading() }
        else { NSLog("Razorback: the renderer could not start"); onStatus("The map could not start. Close the app and open it again.") }
    }
    private var watchingLoad = false
    /// Nothing drawn after a while (no signal, and nothing stored here): says so, rather than
    /// "Loading map…" for ever. It goes with the first tile, as that note does.
    private func watchLoading() {
        if loaded || watchingLoad { return }
        watchingLoad = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self = self else { return }
            self.watchingLoad = false
            if self.loaded || self.handle == 0 { return }
            if self.suspended || self.covered { return }
            self.onStatus("No connection yet. The map loads once there is signal; downloaded areas show without it.")
        }
    }
    // ---- The app leaving and returning to the screen ----
    /// The app is not active: no frames (and so no GPU work) until it is again.
    private var suspended = false
    /// The app went to the background: the renderer starts afresh on its return.
    private var rebuildWanted = false
    /// Frames in a row that could not be shown, and when the renderer was last recreated.
    private var presentationFailures = 0, lastRecovery = 0.0
    /// The map as it was when the app was left, over the new renderer until that has the view's
    /// tiles again: returning to the app no longer shows the map loading from nothing.
    private var heldFrame: UIView?, heldPose: CameraPose?
    private func holdFrame() {
        dropFrame()
        guard let v = snapshotView(afterScreenUpdates: false) else { return }
        v.isUserInteractionEnabled = false; v.isAccessibilityElement = false; v.frame = bounds
        addSubview(v); heldFrame = v; heldPose = pose
    }
    private func dropFrame() { heldFrame?.removeFromSuperview(); heldFrame = nil; heldPose = nil }
    /// Something covers the whole map (the subscription screen): nothing is drawn or loaded under it.
    var covered = false {
        didSet { if oldValue == covered { return }; if covered { link?.isPaused = true } else { cameraChanged = true; requestFrame() } }
    }
    private func suspend(background: Bool) {
        savePose()
        if background && loaded && !rebuildWanted { holdFrame() }
        suspended = true
        if background { rebuildWanted = true }
        link?.isPaused = true
    }
    private func resume() {
        guard suspended else { return }
        suspended = false
        // At most three seconds, should a tile of the view be slow to come.
        if let v = heldFrame { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in if self?.heldFrame === v { self?.dropFrame() } } }
        // A frame still on the render queue: the renderer is rebuilt when it finishes.
        if rebuildWanted && !rendering { rebuild() }
        if handle != 0 { watchLoading() }
        if handle == 0 { setNeedsLayout() }
        requestFrame()
    }
    /// A new renderer for the same layer, given everything again: style, demand, lines,
    /// tint, markers, names; tiles upload again from the loader's caches.
    private func rebuild() {
        rebuildWanted = false
        guard handle != 0 else { return }
        NSLog("Razorback: restarting the renderer")
        heartbeat?.invalidate(); heartbeat = nil
        link?.invalidate(); link = nil
        // Calls still queued with the old handle (line packets) do nothing once it is gone.
        rl_destroy(handle); handle = 0
        styleApplied = false; demandPacket = nil; appliedDemand = nil
        routePacket = lastRoutes
        appliedCoverage = coverage.0 == 0 ? 0 : -1
        appliedInspection = -1; appliedGps = -1; appliedScale = -1; appliedPrepare = -1
        appliedLayers = nil; appliedPlacement = nil; curvePose = nil; labelPose = nil
        labelVisible = nil; labelVisiblePrevious = nil; labelVisibilityRevision = -1
        refusedLines = nil; lineRefusals = 0
        submittedPose = nil; markerPose = nil; pinPose = nil; dotPose = nil; mePose = nil; adaptiveAt = 0
        resident.removeAll(); coverageIndex = (ResidentCoverage.Index([]), ResidentCoverage.Index([]))
        residencyGeneration += 1; residencyWanted = false
        focusCoverDirty = true; recenterPending = true
        let (w, h) = pixelSize
        metalLayer.drawableSize = CGSize(width: CGFloat(w), height: CGFloat(h))
        if w > 1 && h > 1 { createRenderer(w, h) }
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
            guard let self = self, !self.suspended, !self.covered, let link = self.link, link.isPaused else { return }
            self.idleFrames = TerrainView.IDLE_FRAMES - 1; link.isPaused = false
        }
        // Room above the loader's limits (96 images, 48 terrain tiles) for the view's
        // backdrop and idle tiles: at the limits exactly, each upload past them dropped
        // a tile the view still wanted, which then loaded again, round and round.
        // Android's value on most phones (TerrainView.kt: memoryClass/2 up to 128): up to
        // 160 images and 192 terrain tiles within 128 images' and 192 heights' memory.
        rl_tile_budget(handle, Int32(TerrainView.tileBudget))
        // The overlay texture pool (roads, tracks and other map lines are painted into
        // one texture per visible image tile). Android's steps (TerrainView.kt
        // overlayLayers) gave a 4 GB iPhone 24 MiB, about 62 tiles: tilted, and more so
        // with higher imagery detail, the view had more image tiles than that, so tiles
        // took the textures in turn and lines flickered or went missing. iPhones have no
        // Android-style memory pressure at this size (16 MiB more), so one step up.
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)
        rl_overlay_budget(handle, gb <= 3.2 ? 24 : gb <= 4.2 ? 40 : 48)
    }
    // ---- Power saving and resolution while moving (Layers > Advanced) ----
    // ---- Where the map was, for the next start (TerrainView.kt cameraPreferences) ----
    private static let cameraPreferences = UserDefaults(suiteName: "camera") ?? .standard
    /// The camera saved when the app last left the screen; the default view if none, or
    /// if what was saved is outside New Zealand or not a usable pose.
    static func savedPose() -> CameraPose {
        let p = cameraPreferences, d = CameraPose()
        guard p.object(forKey: "lon") != nil else { return d }
        let pose = CameraPose(longitude: p.double(forKey: "lon"), latitude: p.double(forKey: "lat"), zoom: p.double(forKey: "zoom"),
                              bearing: p.float(forKey: "bearing"), pitch: p.float(forKey: "pitch"), elevation: p.float(forKey: "elevation"))
        let ok = (165.0...180.0).contains(pose.longitude) && (-49.0 ... -33.0).contains(pose.latitude) && (4.0...19.0).contains(pose.zoom)
            && pose.bearing.isFinite && (0...85).contains(pose.pitch) && pose.elevation.isFinite
        return ok ? pose : d
    }
    /// Keeps the camera for the next start: whenever the app leaves the screen (closing it
    /// from the app switcher gives no later chance), as Android's savePose.
    func savePose() {
        let p = TerrainView.cameraPreferences
        p.set(pose.longitude, forKey: "lon"); p.set(pose.latitude, forKey: "lat"); p.set(pose.zoom, forKey: "zoom")
        p.set(pose.bearing, forKey: "bearing"); p.set(pose.pitch, forKey: "pitch"); p.set(pose.elevation, forKey: "elevation")
    }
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
    /// The render scale and the one kept ready (rl_render_scale), applied by the next frame.
    private func wantedRenderScale() -> (Float, Float) {
        // Lower resolution while moving saves GPU work in 3D only: a flat map is cheap to draw and
        // its fine print (NZ Topo above all) would blur, so it stays at full resolution.
        let scale: Float = powerSaving ? 0.6 : (motionResolution && gestures.active && loader.settings.threeD ? 0.75 : 1)
        let prepare: Float = powerSaving ? 0.6 : (motionResolution ? 0.75 : 1)
        return (scale, prepare)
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
        i32(0)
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
        // (While a frame runs, that frame rereads them.)
        if rendering { residencyWanted = true } else { refreshResidency() }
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
        if suspended || covered { return }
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
    private func room(_ geometry: Bool) -> Int { FrameWorker.room(resident, geometry) }
    /// Uploads since launch (loading diagnostics and the periodic log).
    private(set) var uploads = 0
    /// The renderer's resident tiles (TerrainView.kt refreshResidency). Main thread, never
    /// while a frame runs on the render queue (that frame rereads them instead).
    private func refreshResidency() {
        guard handle != 0 else { resident.removeAll(); return }
        if rendering { residencyWanted = true; residencyGeneration += 1; return }
        residencyGeneration += 1; residencyWanted = false
        if let r = FrameWorker.readResidency(handle, &residencyBuffer) { applyResidency(r) }
    }
    private func applyResidency(_ r: (geometry: Set<TileId>, images: Set<TileId>)) {
        resident = Set(r.geometry.map { TileLoader.Source(id: $0, geometry: true) } + r.images.map { TileLoader.Source(id: $0, geometry: false) })
        coverageIndex = (ResidentCoverage.Index(r.geometry), ResidentCoverage.Index(r.images))
    }
    // ---- Frames: gathered here (main thread), drawn on the render queue (FrameWorker) ----
    private lazy var worker = FrameWorker(loader)
    /// A frame's renderer work is running on the render queue: the main thread makes no
    /// renderer call until it finishes (they would wait on the renderer's lock).
    private var rendering = false
    /// Planning asked for the renderer's resident tiles while a frame ran.
    private var residencyWanted = false
    /// Bumped whenever the main thread rereads the resident tiles: an older frame's
    /// record of them is then not applied.
    private var residencyGeneration = 0
    @objc private func frame(_ link: CADisplayLink) {
        guard handle != 0 else { return }
        if suspended || covered { link.isPaused = true; return }
        // The map moved, or has all it needs: the held picture goes.
        if heldFrame != nil && !rebuildWanted && (gestures.active || heldPose != pose || loader.settled(resident) && !rendering && submittedPose == pose) { dropFrame() }
        let started = CACurrentMediaTime()
        let animating = gestures.step()
        // Replan when the camera moved (leading edge, then at most every 50 ms: PlanCadence), and now and then.
        if cameraChanged && started - planned >= 0.05 || started - planned > 1.0 { plan() }
        else if cameraChanged { drawPending = true }
        if let layers = layers {
            let (w, h) = pixelDimensions
            let state = MapLayers.ViewState(pose: pose, width: w, height: h, scale: pixelScale, gesture: gestures.active, powerSaving: powerSaving)
            if state != layerView { layerView = state; layers.update(state); layers.refresh() }
        }
        // One frame at a time: the next is gathered when this one has finished (finish).
        if rendering { if animating || gestures.active { drawPending = true }; return }
        var changed = false
        let layersBefore = appliedLayers, placementBefore = appliedPlacement?.1
        applyLayers()
        if appliedLayers !== layersBefore || appliedPlacement?.1 != placementBefore { changed = true }
        let style: [UInt8]? = styleApplied ? nil : stylePacket(loader.settings)
        let tint = coverage.0 != appliedCoverage ? (revision: coverage.0, grid: coverage.1, bounds: coverage.2) : nil
        let inspect = inspection.0 != appliedInspection ? (revision: inspection.0, point: inspection.1) : nil
        let gps = gpsPoint.0 != appliedGps ? (revision: gpsPoint.0, point: gpsPoint.1) : nil
        let scale = wantedRenderScale()
        let rescale = scale.0 != appliedScale || scale.1 != appliedPrepare ? (scale: scale.0, prepare: scale.1) : nil
        let packets = style != nil || demandPacket != nil || routePacket != nil || tint != nil || inspect != nil || gps != nil || rescale != nil
        let waiting = loader.readyCount > 0 || !interiors.isEmpty
        // Draw only when something changed, the renderer asked (names fading), or the map
        // moves; otherwise the display link sleeps until a change or the renderer wakes it.
        let adaptiveDue = adaptiveAt > 0 && started >= adaptiveAt
        let draw = drawPending || changed || animating || gestures.active || adaptiveDue || submittedPose != pose
        if draw {
            drawPending = false; idleFrames = 0
            if adaptiveDue { adaptiveAt = 0 }
        } else {
            idleFrames += 1
            if idleFrames >= TerrainView.IDLE_FRAMES {
                link.isPaused = true
                if adaptiveAt > 0 {
                    let wait = max(0, adaptiveAt - CACurrentMediaTime())
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.requestFrame() }
                }
            }
            if !waiting && !packets && !residencyWanted { return }
        }
        // Provisional interiors: at most two a frame, oldest first.
        var sent: [(id: TileId, token: Int64, packet: [UInt8])] = []
        for (id, entry) in interiors.sorted(by: { $0.value.0 < $1.value.0 }).prefix(2) {
            interiors[id] = nil
            if !resident.contains(TileLoader.Source(id: id, geometry: true)) { sent.append((id: id, token: entry.0, packet: entry.1)) }
        }
        let (w, h) = pixelSize
        revision += 1
        let job = FrameJob(
            handle: handle, pose: pose, width: w, height: h, pixelScale: pixelScale,
            gestureActive: gestures.active, stationary: submittedPose == pose && !gestures.active,
            frameNanos: Int64(max(0.004, link.targetTimestamp - link.timestamp) * 1e9),
            lateness: Int64(max(0, started - link.timestamp) * 1e9),
            idle: !(cameraChanged || gestures.active), draw: draw, revision: revision,
            resident: resident, coverage: coverageIndex, wantResidency: residencyWanted, interiors: sent,
            style: style, demand: demandPacket, routes: routePacket, tint: tint, inspection: inspect, gps: gps, renderScale: rescale, shift: Float(CameraMath.shift))
        residencyWanted = false
        rendering = true
        let generation = residencyGeneration, worker = self.worker
        worker.queue.async { [weak self] in
            let result = worker.run(job)
            DispatchQueue.main.async { self?.finish(job, result, generation) }
        }
    }
    /// A frame's results, back on the main thread: what was applied, the resident tiles,
    /// the camera drawn and what follows it on screen.
    private func finish(_ job: FrameJob, _ result: FrameResult, _ generation: Int) {
        rendering = false
        if rebuildWanted && !suspended { rebuild(); requestFrame(); return }
        guard handle == job.handle else { return }
        // A GPU that stops presenting (device lost, a surface that keeps failing) gets a new
        // renderer, as on Android (TerrainView.kt recoverGpu): the map no longer stays broken
        // until the app is closed. A busy GPU or a covered screen only waits.
        if let code = result.failure {
            presentationFailures += 1
            let n = presentationFailures
            if code == -6 || (code == -5 && n >= 3) || (code == -4 && n >= 6) || (code == 0 && n >= 6) {
                let now = CACurrentMediaTime()
                if now - lastRecovery >= 2 && !suspended {
                    lastRecovery = now; presentationFailures = 0
                    NSLog("Razorback: renderer recovering (code %d)", code)
                    rebuild(); requestFrame(); return
                }
            }
            let wait = code == -2 ? 0.25 : min(0.25, 0.016 * Double(1 << min(n, 4)))
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.requestFrame() }
        } else if result.drew { presentationFailures = 0 }
        // Applied, unless the style changed meanwhile (the next frame applies the new one).
        if result.styleApplied, let applied = job.style, applied == stylePacket(loader.settings) { styleApplied = true; labelPose = nil }
        if result.demandApplied, let d = job.demand { appliedDemand = d; if demandPacket == d { demandPacket = nil } }
        if result.routesApplied, let r = job.routes, routePacket == r { routePacket = nil }
        if result.tintApplied, let t = job.tint { appliedCoverage = t.revision }
        if result.inspectionApplied, let i = job.inspection { appliedInspection = i.revision }
        if result.gpsApplied, let g = job.gps { appliedGps = g.revision }
        if result.scaleApplied, let s = job.renderScale { appliedScale = s.scale; appliedPrepare = s.prepare }
        if result.busy || result.moreWaiting { drawPending = true }
        if generation == residencyGeneration {
            if let r = result.residency { applyResidency(r) } else { resident = result.resident }
        } else { refreshResidency() }
        if result.uploaded > 0 {
            uploads += result.uploaded; focusCoverDirty = true
            if !loaded { loaded = true; onStatus("") }
        }
        if result.drew && (job.revision == 1 || job.revision % 300 == 0) { NSLog("Razorback: frame %lld, %d tiles resident, %d uploads", job.revision, resident.count, uploads) }
        // The camera lifted clear of the terrain, unless it has moved since.
        if gestures.active || job.gestureActive { aim = nil; lifted = nil }
        // Sent to a place: it stays in the middle, on its own ground.
        let shouldRecenter = result.ground.isFinite && result.groundZoom >= 0 && !job.gestureActive && (result.geometryChanged || recenterPending)
        var held = false
        if shouldRecenter, focusAnimation == nil, pose == job.pose, let a = aim {
            // As it was asked for, not as lifted clear of ground it took to be elsewhere.
            let asked = lifted.flatMap { $0.to == job.pose ? $0.from : nil } ?? job.pose
            if let next = CameraMath.settled(asked, a.longitude, a.latitude, result.ground) {
                held = true; recenterPending = false
                if next != asked { lifted = nil; settling = true; pose = next; settling = false; onSettle() }
            }
        }
        if let corrected = result.corrected, pose == job.pose { lifted = (lifted.flatMap { $0.to == job.pose ? $0.from : nil } ?? job.pose, corrected); pose = corrected }
        if result.shown > 1 { adaptiveAt = CACurrentMediaTime() + Double(result.shown - 2) / 1000 }
        if let rendered = result.rendered {
            let (w, h) = (job.width, job.height)
            submittedPose = rendered; projectLabels(rendered, w, h)
            // Names along curves follow the frame just drawn: once more after the camera stops.
            if curveSet != nil && curvePose?.0 != rendered { drawPending = true }
            if let p = result.waypoints { projected = p }
            projectMarkers(rendered)
            projectPins(rendered)
            projectDots(rendered)
            // Ground still loading under the dot lifts it: placed again with each new tile.
            if result.geometryChanged { mePose = nil }
            projectMe(rendered)
            // Refined terrain changes the pivot, not the physical eye.
            // The detail focus: the ground under the view's centre, measured after frames.
            let now = TerrainView.millis(), started = CACurrentMediaTime()
            let sample = surfaceFocus.needsSample(rendered, Int(w), Int(h), pixelScale, now, focusCoverDirty, gestures.active)
            if sample || shouldRecenter {
                let point = centrePoint(w, h)
                // A new focus replans the terrain and the map lines (Android: onCamera).
                if surfaceFocus.update(rendered, Int(w), Int(h), pixelScale, now, point) { cameraChanged = true; layers?.refresh() }
                focusCoverDirty = false
                if shouldRecenter && !held {
                    recenterPending = false
                    if let p = point, let next = CameraMath.recenter(rendered, Int(h), pixelScale, p[2]), pose == rendered { settling = true; pose = next; settling = false; onSettle() }
                }
            } else if surfaceFocus.pending(rendered, Int(w), Int(h), pixelScale, focusCoverDirty), focusWakeAt <= started {
                focusWakeAt = started + 0.24
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in self?.requestFrame() }
            }
        }
        if drawPending || submittedPose != pose || loader.readyCount > 0 { requestFrame() }
    }
    deinit {
        layers?.close()
        heartbeat?.invalidate()
        link?.invalidate()
        if handle != 0 { rl_destroy(handle) }
    }
}
