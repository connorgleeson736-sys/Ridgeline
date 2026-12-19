import Foundation

/// Route elevation profiles, following the Capacitor profile engine: a quick z13
/// preview, then a detail pass sampled every 5 m from z17 LINZ elevation, plus 2 m
/// samples along the part in view at zoom 15 or closer. (RouteProfile.kt)
enum RouteProfile {
    struct Bounds: Equatable {
        let west: Double, south: Double, east: Double, north: Double
        func contains(_ p: Coordinate) -> Bool { (west...east).contains(p.longitude) && (south...north).contains(p.latitude) }
        func stamp() -> String { [west, south, east, north].map { String(jroundInt($0 * 1000)) }.joined(separator: ",") }
    }
    struct Stage { let samples: [NativeGeo.ProfilePoint]; let zooms: [Int]; let tiles: [TileId]; let zoom: Int; let focusZoom: Int }
    struct Result { let values: [NativeGeo.ProfilePoint]; let zooms: [Int] }

    static let PREVIEW_LIMIT = 320, PREVIEW_SPACING = 40.0, PREVIEW_ZOOM = 13, PREVIEW_BUDGET = 16
    static let DETAIL_LIMIT = 1600, DETAIL_SPACING = 5.0, DETAIL_ZOOM = 17, DETAIL_BUDGET = 64
    static let FOCUS_LIMIT = 400, FOCUS_SPACING = 2.0, FOCUS_MIN_ZOOM = 15.0

    private static func mercator(_ p: Coordinate) -> (Double, Double) { ((p.longitude + 180) / 360, (1 - asinh(tan(p.latitude.radians)) / .pi) / 2) }
    static func tile(_ p: Coordinate, _ z: Int) -> TileId {
        let (mx, my) = mercator(p), n = 1 << z
        return TileId(z, jint((mx * Double(n)).rounded(.down)).coerceIn(0, n - 1), jint((my * Double(n)).rounded(.down)).coerceIn(0, n - 1))
    }
    /// Tiles holding the four pixel centres a pixel-centre bilinear sample reads.
    static func footprint(_ p: Coordinate, _ z: Int) -> [TileId] {
        let (mx, my) = mercator(p), size = (1 << z) * 256
        let px = mx * Double(size) - 0.5, py = my * Double(size) - 0.5, ix = Int(px.rounded(.down)), iy = Int(py.rounded(.down))
        var out: [TileId] = []
        for y in iy...(iy + 1) { for x in ix...(ix + 1) {
            let gx = ((x % size) + size) % size, gy = y.coerceIn(0, size - 1), id = TileId(z, gx / 256, gy / 256)
            if !out.contains(id) { out.append(id) }
        } }
        return out
    }
    /// Evenly spaced samples along the clipped parts of the route that fall inside [bounds].
    static func focusSamples(_ points: [Coordinate], _ bounds: Bounds, _ limit: Int = FOCUS_LIMIT, _ spacing: Double = FOCUS_SPACING) -> [NativeGeo.ProfilePoint] {
        struct Segment { let a: Coordinate, b: Coordinate, lo: Double, hi: Double, length: Double, distance: Double, visible: Double }
        var segments: [Segment] = [], d = 0.0, total = 0.0
        if points.count >= 2 {
            for i in 1..<points.count {
                let a = points[i - 1], b = points[i], length = NativeGeo.distance(a, b), dx = b.longitude - a.longitude, dy = b.latitude - a.latitude
                var lo = 0.0, hi = 1.0, valid = true
                for (p, q) in [(-dx, a.longitude - bounds.west), (dx, bounds.east - a.longitude), (-dy, a.latitude - bounds.south), (dy, bounds.north - a.latitude)] {
                    if p == 0.0 { if q < 0 { valid = false }; continue }
                    let t = q / p
                    if p < 0 { lo = max(lo, t) } else { hi = min(hi, t) }
                }
                if valid && hi >= lo && length > 0 { let visible = (hi - lo) * length; segments.append(Segment(a: a, b: b, lo: lo, hi: hi, length: length, distance: d, visible: visible)); total += visible }
                d += length
            }
        }
        if total == 0.0 { return [] }
        let step = max(spacing, total / Double(max(1, limit - segments.count * 2)))
        var result: [NativeGeo.ProfilePoint] = []
        for s in segments {
            let n = max(1, jint((s.visible / step).rounded(.up)))
            for i in 0...n {
                let t = s.lo + (s.hi - s.lo) * Double(i) / Double(n)
                result.append(NativeGeo.ProfilePoint(point: Coordinate(s.a.longitude + (s.b.longitude - s.a.longitude) * t, s.a.latitude + (s.b.latitude - s.a.latitude) * t), distance: s.distance + s.length * t))
            }
        }
        return result
    }
    /// Choose the finest zoom whose tile set fits the budget, with in-view samples at a
    /// finer focus zoom when it fits.
    static func plan(_ points: [Coordinate], _ detail: Bool, _ focus: Bounds?) -> Stage {
        var samples: [NativeGeo.ProfilePoint] = detail ? NativeGeo.samples(points, limit: DETAIL_LIMIT, spacing: DETAIL_SPACING) : NativeGeo.samples(points, limit: PREVIEW_LIMIT, spacing: PREVIEW_SPACING)
        if detail, let f = focus { samples += focusSamples(points, f) }
        samples.sortBy { $0.distance }
        var unique: [NativeGeo.ProfilePoint] = []
        for (i, s) in samples.enumerated() where i == 0 || s.distance - samples[i - 1].distance > 0.01 { unique.append(s) }
        let budget = detail ? DETAIL_BUDGET : PREVIEW_BUDGET
        var z = detail ? DETAIL_ZOOM : PREVIEW_ZOOM
        while z > 11 && Set(unique.map { tile($0.point, z) }).count > budget { z -= 1 }
        let inside = unique.map { detail && focus != nil && focus!.contains($0.point) }
        var focusZoom = DETAIL_ZOOM
        func zooms() -> [Int] { unique.indices.map { inside[$0] ? max(z, focusZoom) : z } }
        func keys(_ levels: [Int]) -> Set<TileId> { Set(unique.indices.map { tile(unique[$0].point, levels[$0]) }) }
        while focusZoom > z && keys(zooms()).count > budget { focusZoom -= 1 }
        var levels = zooms()
        while z > 0 && keys(levels).count > budget { z -= 1; focusZoom = z; levels = zooms() }
        var tiles: [TileId] = [], seen = Set<TileId>()
        for i in unique.indices { let t = tile(unique[i].point, levels[i]); if seen.insert(t).inserted { tiles.append(t) } }
        for i in unique.indices { for t in footprint(unique[i].point, levels[i]) where seen.insert(t).inserted { tiles.append(t) } }
        return Stage(samples: unique, zooms: levels, tiles: tiles, zoom: z, focusZoom: focusZoom)
    }
    /// Pixel-centre bilinear height at [z]; a missing neighbour falls back to the clamped
    /// edge pixel of the containing tile, as Capacitor does.
    static func height(_ p: Coordinate, _ z: Int, _ rasters: (TileId) -> DemSampling.Raster?) -> Double? {
        let (mx, my) = mercator(p)
        if let v = DemSampling.point(z, mx, my, rasters).map(Double.init), v.isFinite { return v }
        guard let record = rasters(tile(p, z)) else { return nil }
        let size = Double(1 << z) * 256.0
        let v = Double(DemSampling.sample(record, mx * size - 0.5, my * size - 0.5, z))
        return v.isFinite ? v : nil
    }
    /// Samples a planned stage; unavailable tiles fall back to up to four coarser ancestors.
    static func sample(_ stage: Stage, _ fetched: [TileId: DemSampling.Raster?], _ fetch: (TileId) -> DemSampling.Raster?, _ cancelled: () -> Bool = { false }) -> Result {
        var extra: [TileId: DemSampling.Raster?] = [:]
        func raster(_ id: TileId) -> DemSampling.Raster? {
            if let f = fetched[id] { return f }
            if let e = extra[id] { return e }
            let r = cancelled() ? nil : fetch(id)
            extra[id] = .some(r)
            return r
        }
        var zooms = [Int](repeating: -1, count: stage.samples.count)
        var values: [NativeGeo.ProfilePoint] = []
        for (i, s) in stage.samples.enumerated() {
            var h: Double? = nil, z = stage.zooms[i]
            let floor = max(0, z - 4)
            while h == nil && z >= floor && !cancelled() { h = height(s.point, z, raster); if h == nil { z -= 1 } }
            if h != nil { zooms[i] = z }
            var v = s; v.height = h; values.append(v)
        }
        return Result(values: values, zooms: zooms)
    }
    /// Visible ground bounds for in-view focus sampling (zoom 15 or closer); rows above the horizon skipped.
    static func focusBounds(_ pose: CameraPose, _ width: Int, _ height: Int) -> Bounds? {
        if pose.zoom < FOCUS_MIN_ZOOM || width <= 0 || height <= 0 { return nil }
        var anchors: [CameraMath.Anchor] = []
        for row in 0...8 {
            let y = Double(height) * Double(row) / 8.0
            let line = [0.0, Double(width) * 0.5, Double(width)].map { CameraMath.anchor(pose, width, height, 1.0, $0, y) }
            if line.allSatisfy({ $0 != nil }) { anchors += line.compactMap { $0 } }
        }
        if anchors.count < 6 { return nil }
        let west = anchors.map { $0.mx }.min()! * 360 - 180, east = anchors.map { $0.mx }.max()! * 360 - 180
        let north = CameraMath.latitude(anchors.map { $0.my }.min()!), south = CameraMath.latitude(anchors.map { $0.my }.max()!)
        return Bounds(west: west, south: south, east: east, north: north)
    }
    /// At most four samples (first, last, low, high) per chart column; missing gaps kept.
    static func chartSamples(_ profile: [NativeGeo.ProfilePoint], _ width: Int = 650) -> [NativeGeo.ProfilePoint] {
        if profile.count <= width * 2 { return profile }
        let total = profile.last!.distance != 0.0 ? profile.last!.distance : 1.0
        var result: [NativeGeo.ProfilePoint] = [], bucket: [NativeGeo.ProfilePoint] = [], column = -1
        func flush() {
            if bucket.isEmpty { return }
            let low = bucket.minByOrNull { $0.height! }!, high = bucket.maxByOrNull { $0.height! }!
            let selected = [bucket.first!, bucket.last!, low, high].sortedBy { $0.distance }
            for (i, p) in selected.enumerated() where i == 0 || p != selected[i - 1] { result.append(p) }
            bucket = []
        }
        for p in profile {
            if p.height == nil { flush(); result.append(p); column = -1; continue }
            let next = jint((p.distance / total * Double(width)).rounded(.down))
            if next != column { flush(); column = next }
            bucket.append(p)
        }
        flush()
        return result
    }
}
