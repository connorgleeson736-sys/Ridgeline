import Foundation

/// One frame's renderer work, gathered on the main thread (TerrainView.frame) and run on
/// the render queue (FrameWorker.run): settings and overlays applied, finished tiles
/// uploaded, the surface acquired and the camera drawn. The main thread keeps touch,
/// planning and the interface; it makes no renderer call while a frame runs (they would
/// wait on the renderer's lock, held while a drawable is acquired).
struct FrameJob {
    let handle: Int64
    let pose: CameraPose
    let width: Int32, height: Int32
    let pixelScale: Double
    let gestureActive: Bool
    let stationary: Bool
    let frameNanos: Int64, lateness: Int64
    /// rl_prepare_frame's idle flag (the camera is still).
    let idle: Bool
    /// Draw even if nothing is uploaded or applied (the camera moved, names fading…).
    let draw: Bool
    let revision: Int64
    /// The renderer's tiles as the main thread knows them, and their coverage.
    let resident: Set<TileLoader.Source>
    let coverage: (geometry: ResidentCoverage.Index, images: ResidentCoverage.Index)
    /// Reread the renderer's resident tiles even without uploads (planning asked).
    let wantResidency: Bool
    let interiors: [(id: TileId, token: Int64, packet: [UInt8])]
    let style: [UInt8]?
    let demand: [UInt8]?
    let routes: [UInt8]?
    /// Terrain tint: revision, RGBA grid and bounds (nil grid clears it).
    let tint: (revision: Int, grid: [UInt8]?, bounds: [Double]?)?
    let inspection: (revision: Int, point: Coordinate?)?
    let gps: (revision: Int, point: Coordinate?)?
    let renderScale: (scale: Float, prepare: Float)?
    /// The share of the view a bar covers (rl_view_shift), set here so a whole frame, and the
    /// names and markers placed after it, use one value (a bar moving set it mid-frame).
    let shift: Float
}

struct FrameResult {
    var styleApplied = false, demandApplied = false, routesApplied = false
    var tintApplied = false, inspectionApplied = false, gpsApplied = false, scaleApplied = false
    /// The GPU was busy: nothing done, try again next frame.
    var busy = false
    /// The surface could not be acquired or the frame not shown: the renderer's code
    /// (-6 device lost, -5 validation, -4 surface lost, 0 no session…), nil when it drew.
    var failure: Int32?
    var uploaded = 0
    var geometryChanged = false
    /// Finished tiles still waiting (the admission budget ran out).
    var moreWaiting = false
    /// The renderer's resident tiles, reread after uploads (nil: unchanged).
    var residency: (geometry: Set<TileId>, images: Set<TileId>)?
    /// The job's own record of resident tiles (the main thread's plus this frame's uploads).
    var resident: Set<TileLoader.Source> = []
    var drew = false
    var rendered: CameraPose?
    var shown: Int32 = 0
    /// The camera lifted clear of the terrain (applied if the camera has not moved since).
    var corrected: CameraPose?
    var ground = Float.nan
    var groundZoom = -1
    /// The route's waypoints on screen after the frame: x, y, visible flag each.
    var waypoints: [Float]?
}

/// The render queue's state (only touched there): upload costs and the residency buffer.
final class FrameWorker {
    let queue = DispatchQueue(label: "RazorbackRender", qos: .userInteractive)
    private let admission = UploadAdmission()
    private var residencyBuffer = [UInt8](repeating: 0, count: 8 + 1024 * 8)
    private var waypointBuffer = [UInt8](repeating: 0, count: 2048 * 12)
    private let loader: TileLoader
    init(_ loader: TileLoader) { self.loader = loader }

    /// The renderer's resident tiles (rl_residency), or nil when it cannot say.
    static func readResidency(_ handle: Int64, _ buffer: inout [UInt8]) -> (geometry: Set<TileId>, images: Set<TileId>)? {
        guard handle != 0 else { return nil }
        for _ in 0..<2 {
            let ok = buffer.withUnsafeMutableBufferPointer { rl_residency(handle, $0.baseAddress, $0.count) }
            if ok != 0, let r = Residency.parse(buffer) { return r }
            // More tiles than the buffer holds: twice the room, once (at most 64k tiles).
            if buffer.count >= 8 + 65_536 * 8 { return nil }
            buffer = [UInt8](repeating: 0, count: buffer.count * 2)
        }
        return nil
    }
    /// Spare room in the renderer's budget (rl_tile_budget), counted within its memory
    /// cap: 128 images, 96 terrain tiles.
    static func room(_ resident: Set<TileLoader.Source>, _ geometry: Bool) -> Int {
        let held = resident.lazy.filter { $0.geometry == geometry }.count
        return (geometry ? TerrainView.tileBudget * 3 / 4 : TerrainView.tileBudget) - held
    }

    func run(_ job: FrameJob) -> FrameResult {
        let handle = job.handle
        rl_view_shift(job.shift)
        var result = FrameResult()
        result.resident = job.resident
        var changed = false
        if var packet = job.style {
            result.styleApplied = packet.withUnsafeMutableBufferPointer { rl_configure(handle, $0.baseAddress, $0.count) } != 0
            changed = changed || result.styleApplied
        }
        if var packet = job.demand {
            result.demandApplied = packet.withUnsafeMutableBufferPointer { rl_demand(handle, $0.baseAddress, $0.count) } != 0
            changed = changed || result.demandApplied
        }
        // A busy GPU: the newest camera waits for the next frame, no older frames queue.
        let backlog = Int(rl_gpu_backlog(handle))
        if backlog >= 2 { result.busy = true; return result }
        // Uploads (TerrainView.kt drawFrame, UploadAdmission): the view's best-ranked tile
        // first; while still, the idle allowance; while moving, a bounded minimum keeps
        // terrain and imagery refining; a tile nothing shows yet always goes first.
        let allowance = admission.allowance(job.gestureActive, job.frameNanos, job.lateness, stationary: job.stationary)
        var count = 0, bytes = 0, geometryThisFrame = 0, imagesThisFrame = 0
        let uploadStart = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds - uploadStart) }
        while let tile = loader.peekReady() {
            // A tile loaded ahead goes up only into spare room, never in place of the view's.
            if result.resident.contains(tile.source) && !loader.replaces(tile.source) || (loader.isWarm(tile.source) && FrameWorker.room(result.resident, tile.source.geometry) <= 2) { loader.takeReady(tile.source); continue }
            let kind: UploadAdmission.Kind = tile.source.geometry ? .geometry : .image
            let index = tile.source.geometry ? job.coverage.geometry : job.coverage.images
            let urgent = !index.complete(tile.source.id, allowAncestors: true)
            let now = Int64(DispatchTime.now().uptimeNanoseconds)
            let minimum = !job.stationary && !urgent && admission.movementMinimum(kind, elapsed(), count, bytes, tile.bytes.count, backlog, geometryThisFrame, imagesThisFrame, now)
            if !minimum && !admission.allows(kind, elapsed(), count, bytes, tile.bytes.count, allowance, backlog, urgent: urgent, starvedIdle: job.stationary) { result.moreWaiting = true; break }
            let replace = !tile.source.geometry && loader.replaces(tile.source)
            loader.takeReady(tile.source); loader.drawn(tile.source)
            let id = tile.source.id
            let began = elapsed()
            // The renderer only reads the tile: no copy of its bytes.
            let status = tile.bytes.withUnsafeBytes { raw -> Int32 in
                let p = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
                return tile.source.geometry ? rl_upload_geometry_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), p, raw.count)
                    : replace ? rl_replace_image_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), p, raw.count)
                    : rl_upload_image_result(handle, Int32(id.z), Int32(id.x), Int32(id.y), p, raw.count)
            }
            admission.uploaded(kind, elapsed() - began)
            if minimum { admission.movementUploaded(kind, Int64(DispatchTime.now().uptimeNanoseconds)) }
            count += 1; bytes += tile.bytes.count
            if tile.source.geometry { geometryThisFrame += 1 } else { imagesThisFrame += 1 }
            if status == 1 {
                result.resident.insert(tile.source); result.uploaded += 1
                result.geometryChanged = result.geometryChanged || tile.source.geometry
            } else { NSLog("Razorback: upload %@ %@: %d", tile.source.geometry ? "terrain" : "image", id.description, status) }
        }
        // Provisional interiors are terrain uploads too (at most two a frame, chosen by the main thread).
        var interiorsSent = false
        for entry in job.interiors where !result.resident.contains(TileLoader.Source(id: entry.id, geometry: true)) {
            var packet = entry.packet
            if packet.withUnsafeMutableBufferPointer({ rl_upload_interior(handle, Int32(entry.id.z), Int32(entry.id.x), Int32(entry.id.y), entry.token, $0.baseAddress, $0.count) }) != 0 {
                result.geometryChanged = true; interiorsSent = true
            }
        }
        if loader.readyCount > 0 { result.moreWaiting = true }
        if result.uploaded > 0 || job.wantResidency { result.residency = FrameWorker.readResidency(handle, &residencyBuffer) }
        if let t = job.tint {
            let ok: UInt8
            if var grid = t.grid, let b = t.bounds { ok = grid.withUnsafeMutableBufferPointer { rl_coverage(handle, $0.baseAddress, $0.count, b[0], b[1], b[2], b[3]) } }
            else { ok = rl_coverage(handle, nil, 0, 0, 0, 0, 0) }
            result.tintApplied = ok != 0; changed = changed || result.tintApplied
        }
        if var packet = job.routes {
            result.routesApplied = packet.withUnsafeMutableBufferPointer { rl_routes(handle, $0.baseAddress, $0.count) } != 0
            changed = changed || result.routesApplied
        }
        if let i = job.inspection {
            result.inspectionApplied = rl_inspect(handle, i.point?.longitude ?? 0, i.point?.latitude ?? 0, i.point != nil ? 1 : 0) != 0
            changed = changed || result.inspectionApplied
        }
        if let g = job.gps {
            result.gpsApplied = rl_location(handle, g.point?.longitude ?? 0, g.point?.latitude ?? 0, g.point != nil ? 1 : 0) != 0
            changed = changed || result.gpsApplied
        }
        if let s = job.renderScale { rl_render_scale(handle, s.scale, s.prepare); result.scaleApplied = true; changed = true }
        guard job.draw || changed || result.uploaded > 0 || interiorsSent else { return result }
        result.drew = true
        let (w, h) = (job.width, job.height)
        rl_prepare_frame(handle, 4_000_000, job.idle ? 1 : 0)
        let acquired = rl_acquire(handle, w, h)
        guard acquired > 0 else { result.moreWaiting = true; result.failure = acquired; return result }
        // Keep the eye clear of the terrain (TerrainView.kt): the renderer reports the
        // floor under the camera and the ground under the view's centre; out of a
        // gesture the camera is lifted above it.
        var pose = job.pose
        let zoomOffset = log2(job.pixelScale)
        var out = [UInt8](repeating: 0, count: 12)
        func safety(_ p: CameraPose) -> Bool {
            out.withUnsafeMutableBufferPointer { b in
                rl_camera_safety(handle, w, h, p.longitude, p.latitude, p.zoom + zoomOffset, p.bearing, p.pitch, p.elevation, b.baseAddress, b.count)
            } != 0
        }
        if safety(pose) {
            let r = ByteReader(out)
            result.ground = r.float(at: 4); result.groundZoom = Int(r.float(at: 8))
            let floor = r.float(at: 0)
            if !job.gestureActive && floor.isFinite && floor > pose.elevation + 0.01 {
                pose = CameraMath.clearTerrain(pose, Int(h), job.pixelScale, Double(floor - pose.elevation))
                if safety(pose) {
                    let next = ByteReader(out).float(at: 0)
                    if next.isFinite && next > pose.elevation + 0.01 { pose = CameraMath.clearTerrain(pose, Int(h), job.pixelScale, Double(next - pose.elevation)) }
                }
                result.corrected = pose
            } else if job.gestureActive && floor.isFinite && floor > pose.elevation + 0.01 {
                // Mid-gesture the eye keeps its height but never goes below the ground under
                // it (Android's gestureHeldElevation, raised to the floor); not fed back.
                pose = pose.copy(elevation: floor)
            }
        }
        let renderStarted = DispatchTime.now().uptimeNanoseconds
        result.shown = rl_render(handle, w, h, pose.longitude, pose.latitude, pose.zoom + zoomOffset, pose.zoom, pose.bearing, pose.pitch, pose.elevation, job.revision, 0, 0)
        admission.rendered(Int64(DispatchTime.now().uptimeNanoseconds - renderStarted))
        if result.shown > 0 {
            result.rendered = pose
            let n = Int(waypointBuffer.withUnsafeMutableBufferPointer { rl_waypoints(handle, $0.baseAddress, $0.count) })
            let r = ByteReader(waypointBuffer)
            result.waypoints = (0..<(max(0, min(n, 2048)) * 3)).map { r.float(at: $0 * 4) }
        } else { result.moreWaiting = true; result.failure = result.shown }
        return result
    }
}
