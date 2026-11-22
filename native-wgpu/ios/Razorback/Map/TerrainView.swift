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
    var pose = CameraPose() { didSet { if pose != oldValue { cameraChanged = true } } }
    private var cameraChanged = true
    let loader: TileLoader
    private var resident = Set<TileLoader.Source>()
    private var styleApplied = false
    private var demandPacket: [UInt8]?
    private var planned = 0.0
    private(set) lazy var gestures = TerrainGestures(self)

    init(_ assets: AssetSource) {
        loader = TileLoader(assets)
        super.init(frame: .zero)
        loader.density = Double(UIScreen.main.scale)
        loader.prepare()
        backgroundColor = .black
        metalLayer.contentsScale = UIScreen.main.scale
        metalLayer.isOpaque = true
        isMultipleTouchEnabled = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var pixelScale: Double { Double(metalLayer.contentsScale) }
    var pixelScaleValue: Double { pixelScale }
    var pixelDimensions: (Int, Int) { let (w, h) = pixelSize; return (Int(w), Int(h)) }

    // ---- Touch (TerrainGestures) ----
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.began(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.moved(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.ended(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { gestures.ended(touches, cancelled: true) }
    func gestureEnded() { cameraChanged = true }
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
    }
    /// MapSettings' style as the renderer reads it (TerrainView.configure).
    private func stylePacket(_ s: MapSettings.State) -> [UInt8] {
        var out: [UInt8] = []
        func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        let base: Int32 = s.base == .LINZ ? 0 : s.base == .SATELLITE ? 1 : 2
        i32(base); i32(s.natural ? 1 : 0); i32(s.hillshade ? 1 : 0)
        withUnsafeBytes(of: s.relief.bitPattern.littleEndian) { out.append(contentsOf: $0) }
        i32(s.sky); i32(s.threeD ? 1 : 0)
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
        let wanted = loader.plan(pose, width, height)
        demandPacket = demand(wanted)
        loader.request(wanted) { resident.contains($0) }
        cameraChanged = false
        planned = CACurrentMediaTime()
    }
    @objc private func frame(_ link: CADisplayLink) {
        guard handle != 0 else { return }
        let started = CACurrentMediaTime()
        gestures.step()
        if !styleApplied {
            var packet = stylePacket(loader.settings)
            styleApplied = packet.withUnsafeMutableBufferPointer { rl_configure(handle, $0.baseAddress, $0.count) } != 0
        }
        // Replan when the camera moved (at most every 100 ms during a gesture), and now and then.
        if cameraChanged && (!gestures.active || started - planned > 0.1) || started - planned > 1.0 { plan() }
        if var packet = demandPacket {
            if packet.withUnsafeMutableBufferPointer({ rl_demand(handle, $0.baseAddress, $0.count) }) != 0 { demandPacket = nil }
        }
        if rl_gpu_backlog(handle) >= 2 { return }
        // Uploads: within about 6 ms a frame (Android's still-frame allowance).
        var uploaded = 0
        while CACurrentMediaTime() - started < 0.006 {
            guard let tile = loader.take(1).first else { break }
            var bytes = [UInt8](tile.bytes)
            let id = tile.source.id
            let result = bytes.withUnsafeMutableBufferPointer { b -> Int32 in
                tile.source.geometry ? rl_upload_geometry_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), b.baseAddress, b.count)
                    : rl_upload_image_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), b.baseAddress, b.count)
            }
            if result == 1 { resident.insert(tile.source); uploaded += 1 }
            else { NSLog("Razorback: upload %@ %@: %d", tile.source.geometry ? "terrain" : "image", id.description, result) }
        }
        let (w, h) = pixelSize
        rl_prepare_frame(handle, 4_000_000, cameraChanged ? 0 : 1)
        guard rl_acquire(handle, w, h) > 0 else { return }
        // Keep the eye clear of the terrain (TerrainView.kt): the renderer reports the
        // floor under the camera; out of a gesture the camera is lifted above it.
        if !gestures.active {
            for _ in 0..<2 {
                var out = [UInt8](repeating: 0, count: 12)
                let p = pose
                let ok = out.withUnsafeMutableBufferPointer { b in
                    rl_camera_safety(handle, w, h, p.longitude, p.latitude, p.zoom + log2(pixelScale), p.bearing, p.pitch, p.elevation, b.baseAddress, b.count)
                }
                guard ok != 0 else { break }
                let floor = out.withUnsafeBytes { Float(bitPattern: UInt32(littleEndian: $0.load(fromByteOffset: 0, as: UInt32.self))) }
                if !floor.isFinite || floor <= p.elevation + 0.01 { break }
                pose = CameraMath.clearTerrain(p, Int(h), pixelScale, Double(floor - p.elevation))
            }
        }
        revision += 1
        if revision == 1 || revision % 300 == 0 { NSLog("Razorback: frame %lld, %d tiles resident", revision, resident.count) }
        _ = rl_render(handle, w, h, pose.longitude, pose.latitude, pose.zoom + log2(pixelScale), pose.zoom, pose.bearing, pose.pitch, pose.elevation, revision, 0, 0)
    }
    deinit {
        link?.invalidate()
        if handle != 0 { rl_destroy(handle) }
    }
}
