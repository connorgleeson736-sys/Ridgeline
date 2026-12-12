import Foundation

/// A measured terrain hit, independent of the navigation pivot. Range is in
/// normalized Mercator units, matching the reference surface-focus policy. (SurfaceFocus.kt)
struct SurfaceFocus: Hashable { let longitude: Double, latitude: Double, elevation: Double, range: Double }

/// The terrain under the view's centre, measured after frames (TerrainView.kt): the
/// renderer's plan puts its finest detail there rather than at the map's pivot.
final class SurfaceFocusTracker {
    private struct Sample { let pose: CameraPose, width: Int, height: Int, scale: Double, at: Int64, focus: SurfaceFocus? }
    private let lock = NSLock()
    private var sample: Sample?
    private func read() -> Sample? { lock.lock(); defer { lock.unlock() }; return sample }
    func clear() { lock.lock(); sample = nil; lock.unlock() }
    func pending(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ coverChanged: Bool) -> Bool {
        guard let old = read() else { return true }
        return coverChanged || old.pose != pose || old.width != width || old.height != height || old.scale != scale
    }
    func needsSample(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ now: Int64, _ coverChanged: Bool, _ gesturing: Bool) -> Bool {
        guard let old = read() else { return true }
        let changed = pending(pose, width, height, scale, coverChanged)
        return changed && (now - old.at >= 240 || (!gesturing && old.pose != pose) || old.width != width || old.height != height || old.scale != scale)
    }
    /// Records a measurement ([point]: longitude, latitude, height, or nil); true when the focus changed.
    @discardableResult func update(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ now: Int64, _ point: [Double]?) -> Bool {
        let previous = current(pose, width, height, scale, now)
        var next: SurfaceFocus? = nil
        if let p = point, p.count == 3, p.allSatisfy({ $0.isFinite }), (-180.0...180.0).contains(p[0]), (-85.0...85.0).contains(p[1]) {
            let r = SurfaceFocusTracker.range(pose, height, scale, p[0], p[1], p[2])
            if r.isFinite && r > 1e-12 { next = SurfaceFocus(longitude: p[0], latitude: p[1], elevation: p[2], range: r) }
        }
        // Ignore tiny hit changes within the reference's 3.5% range / 6% range bands.
        // This avoids rebuilding plans for immutable-neighbour arrivals.
        var retained = next
        if let prev = previous, let n = next {
            let dx = (n.longitude - prev.longitude) / 360
            let dy = CameraMath.mercatorY(n.latitude) - CameraMath.mercatorY(prev.latitude)
            if hypot(dx, dy) <= n.range * 0.035 && abs(n.range - prev.range) <= n.range * 0.06 { retained = prev }
        }
        lock.lock(); sample = Sample(pose: pose, width: width, height: height, scale: scale, at: now, focus: retained); lock.unlock()
        return retained != previous
    }
    func current(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ now: Int64) -> SurfaceFocus? {
        guard let old = read(), let hit = old.focus else { return nil }
        if old.width != width || old.height != height || old.scale != scale { return nil }
        if old.pose == pose { return hit }
        // A recent real hit may remain useful during a small movement. Never carry it
        // to another view or manufacture a new point on a height plane.
        if now - old.at > 500 || !SurfaceFocusTracker.visible(pose, width, height, scale, hit) { return nil }
        return SurfaceFocus(longitude: hit.longitude, latitude: hit.latitude, elevation: hit.elevation,
                            range: SurfaceFocusTracker.range(pose, height, scale, hit.longitude, hit.latitude, hit.elevation))
    }
    private static func range(_ pose: CameraPose, _ height: Int, _ scale: Double, _ lon: Double, _ lat: Double, _ elevation: Double) -> Double {
        let world = 512 * pow(2.0, pose.zoom) * scale, d = Double(height) * 1.5 / world
        let p = Double(pose.pitch) * .pi / 180, b = Double(pose.bearing) * .pi / 180
        let dx = (lon - pose.longitude) / 360 + sin(b) * sin(p) * d
        let dy = CameraMath.mercatorY(lat) - CameraMath.mercatorY(pose.latitude) - cos(b) * sin(p) * d
        let dz = elevation / (40030228.88407185 * cos(lat * .pi / 180)) - Double(pose.elevation) / (40030228.88407185 * cos(pose.latitude * .pi / 180)) - cos(p) * d
        return sqrt(dx * dx + dy * dy + dz * dz)
    }
    private static func visible(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ hit: SurfaceFocus) -> Bool {
        if width <= 0 || height <= 0 { return false }
        let world = 512 * pow(2.0, pose.zoom) * scale
        let x = (hit.longitude - pose.longitude) / 360 * world
        let y = (CameraMath.mercatorY(pose.latitude) - CameraMath.mercatorY(hit.latitude)) * world
        let z = (hit.elevation - Double(pose.elevation)) * CameraMath.pixelsPerMeter(pose, scale)
        let p = Double(pose.pitch) * .pi / 180, b = Double(pose.bearing) * .pi / 180
        let h = Double(height), depth = h * 1.5 + sin(b) * sin(p) * x + cos(b) * sin(p) * y - cos(p) * z
        return depth > h / 50 && abs(3 * (cos(b) * x - sin(b) * y) / depth * h / Double(width)) <= 0.8 &&
            abs(3 * (sin(b) * cos(p) * x + cos(b) * cos(p) * y + sin(p) * z) / depth) <= 0.8
    }
}

/// The inputs a demand plan depends on (DemandPlanKey).
struct DemandPlanKey: Hashable {
    let width: Int, height: Int, pose: CameraPose
    var terrainDetail = DetailPolicy.DEFAULT, imageryDetail = DetailPolicy.DEFAULT
    var surfaceFocus: SurfaceFocus? = nil
    var settings: MapSettings.State? = nil
    /// The sheet's view shift: as a bar opens or closes, the view (and so the tiles it needs) moves.
    var shift = CameraMath.shift
}

/// One immutable plan, scoped to one loader. Residency is deliberately not cached. (DemandPlanCache.kt)
final class DemandPlanCache<K: Hashable, V> {
    private var key: K?, value: V?
    func clear() { key = nil; value = nil }
    func get(_ input: K, _ build: () throws -> V) rethrows -> V {
        if key == input, let v = value { return v }
        let next = try build() // A failed build must never publish the new key with stale data.
        key = input; value = next
        return next
    }
}

extension TileId {
    func contains(_ other: TileId) -> Bool { z <= other.z && (other.x >> (other.z - z)) == x && (other.y >> (other.z - z)) == y }
    var parent: TileId { TileId(z - 1, x / 2, y / 2) }
}

/// Whether resident tiles already show a tile: itself, an ancestor (when allowed), or
/// complete sets of finer children. Built once per residency revision. (ResidentCoverage.kt)
enum ResidentCoverage {
    final class Index {
        private let available: Set<TileId>
        private let lock = NSLock()
        private var built: Set<TileId>?
        /// Built on first use, once, whichever thread asks (the loader's workers too).
        private var full: Set<TileId> {
            lock.lock(); defer { lock.unlock() }
            if let b = built { return b }
            let b = buildFull(); built = b; return b
        }
        private func buildFull() -> Set<TileId> {
            var out = available
            for source in available {
                var node = source
                while node.z > 0 {
                    let parent = node.parent
                    if out.contains(parent) { break }
                    if !(0..<4).allSatisfy({ q in out.contains(TileId(parent.z + 1, parent.x * 2 + q % 2, parent.y * 2 + q / 2)) }) { break }
                    out.insert(parent); node = parent
                }
            }
            return out
        }
        init(_ available: Set<TileId>) { self.available = available }
        func complete(_ target: TileId, allowAncestors: Bool = true) -> Bool {
            if available.contains(target) { return true }
            if allowAncestors {
                var id = target
                while id.z > 0 { id = id.parent; if available.contains(id) { return true } }
            }
            return full.contains(target)
        }
    }
    static func complete(_ target: TileId, _ available: Set<TileId>, allowAncestors: Bool = true) -> Bool { Index(available).complete(target, allowAncestors: allowAncestors) }
}

/// The nearest ancestor with a value (walks keys only). (CachedFallback.kt)
enum CachedFallback {
    /// The coarser tile to draw where [target] cannot be had (offline, or finer than a saved
    /// region holds): the nearest ancestor [saved] says is on the phone, else the parent (one
    /// level up; the next failure climbs again). Nil at zoom 0.
    static func standIn(_ target: TileId, _ saved: (TileId) -> Bool) -> TileId? {
        if target.z <= 0 { return nil }
        var id = target.parent
        while true { if saved(id) { return id }; if id.z == 0 { return target.parent }; id = id.parent }
    }
    static func nearest<T>(_ target: TileId, _ lookup: (TileId) -> T?) -> (TileId, T)? {
        var id = target
        while id.z > 0 { id = id.parent; if let v = lookup(id) { return (id, v) } }
        return nil
    }
}

extension SourceDemand {
    /// The coarsest bundled overview tile over [id] (zoom 8 or less) that [available] has.
    static func coarseAsset(_ id: TileId, _ available: (String) -> Bool) -> TileId? {
        for level in stride(from: min(id.z, 8), through: 0, by: -1) {
            let shift = id.z - level, x = id.x >> shift, y = id.y >> shift
            if available("\(level)/\(x)/\(y)") { return TileId(level, x, y) }
        }
        return nil
    }
    /// One real coarse source establishes cold coverage. Preserve all ideal leaves and
    /// the nearest normal parent; only a distant fallback may yield its slot. This never
    /// expands the existing source budget. (Rows keep their order; the coarse tile leads.)
    static func bootstrap(_ rows: [(TileId, Int)], _ coarse: TileId, _ budget: Int) -> [(TileId, Int)] {
        if rows.isEmpty || !rows.contains(where: { coarse.contains($0.0) }) { return rows }
        var next = rows
        if !next.contains(where: { $0.0 == coarse }) && next.count >= budget {
            let candidates = next.filter { row in row.1 > 0 && next.contains { $0.0 != row.0 && row.0.contains($0.0) } }
            guard let victim = candidates.max(by: { $0.1 < $1.1 }) else { return rows }
            next.removeAll { $0.0 == victim.0 }
        }
        next = next.map { ($0.0, $0.0 == coarse ? 0 : $0.1 + 1) }
        if !next.contains(where: { $0.0 == coarse }) { next.append((coarse, 0)) }
        return next
    }
}
