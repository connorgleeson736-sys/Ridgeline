import Foundation

/// The same seven 0–1.5 zoom-bias detail choices as the Capacitor controls. (DetailPolicy.kt)
enum DetailPolicy {
    static let DEFAULT = 1
    static let MAX = 6
    static func target(_ geometry: Bool, _ step: Int) -> Double {
        let bias = Double(step.coerceIn(0, MAX)) * 0.25
        return geometry ? (512.0 / pow(2.0, bias)).rounded() : 256.0 / pow(2.0, bias)
    }
    static func multiplier(_ step: Int) -> Double { pow(2.0, Double(step.coerceIn(0, MAX)) * 0.25) }
}

/// Keep the whole visible region covered while the closest detail starts at once. (SourceDemand.kt)
enum SourceDemand {
    private static func parent(_ id: TileId) -> TileId { TileId(id.z - 1, id.x / 2, id.y / 2) }
    private static func contains(_ a: TileId, _ b: TileId) -> Bool { a.z <= b.z && (b.x >> (b.z - a.z)) == a.x && (b.y >> (b.z - a.z)) == a.y }
    /// A few coarse ancestors covering every planned tile, about four levels above the
    /// focus leaf (zoom 5–10, at most [maxTiles]): they load first and stay drawable underneath.
    static func backdrop(_ rows: [(TileId, Int)], _ maxTiles: Int = 6) -> [TileId] {
        if rows.isEmpty { return [] }
        let focus = rows.filter { (1...4).contains($0.1) }.minByOrNull { $0.1 }?.0 ?? rows.map { $0.0 }.maxByOrNull { $0.z }!
        var level = (focus.z - 4).coerceIn(5, 10)
        let keys = Set(rows.map { $0.0 })
        while true {
            var ancestors: [TileId] = []
            for (id, _) in rows where id.z > level {
                let a = TileId(level, id.x >> (id.z - level), id.y >> (id.z - level))
                if !ancestors.contains(a) { ancestors.append(a) }
            }
            if ancestors.count <= maxTiles || level <= 3 { return ancestors.filter { !keys.contains($0) } }
            level -= 1
        }
    }
    /// The plan within [budget] tiles, ranked (0 first): leaves collapsed into parents as
    /// needed, the focus's parent first, then the focus neighbourhood, then the rest.
    static func bounded(_ input: [TileId], _ budget: Int) -> [(TileId, Int)] {
        precondition(budget >= 16)
        var leaves: [TileId] = []
        for id in input where !leaves.contains(id) { leaves.append(id) }
        func collapse(_ rows: inout [TileId]) {
            var selected = -1
            for i in rows.indices where rows[i].z > 0 && (selected < 0 || rows[i].z >= rows[selected].z) { selected = i }
            if selected < 0 { return }
            let p = parent(rows[selected])
            let slot = rows.firstIndex { contains(p, $0) }!
            rows.removeAll { contains(p, $0) }
            rows.insert(p, at: min(slot, rows.count))
        }
        while leaves.count > budget { collapse(&leaves) }
        let spare = budget - leaves.count
        var fallback: [TileId] = []
        for id in leaves where id.z > 0 { let p = parent(id); if !fallback.contains(p) && !leaves.contains(p) { fallback.append(p) } }
        while fallback.count > spare && spare > 0 { collapse(&fallback) }
        if spare == 0 { fallback.removeAll() }
        var out: [(TileId, Int)] = []
        func put(_ id: TileId, _ rank: Int) { if let i = out.firstIndex(where: { $0.0 == id }) { out[i].1 = rank } else { out.append((id, rank)) } }
        let focus = leaves.first
        for (index, id) in fallback.enumerated() { put(id, focus != nil && contains(id, focus!) ? 0 : 8 + index) }
        for (index, id) in leaves.enumerated() { put(id, index < 4 ? 1 + index : 64 + index) }
        return out
    }
}

/// Coarser parents of the visible tiles, 2 and 3 levels up, with one ring of
/// neighbours (a few screens wide), nearest to the camera first. Bounded: at most
/// [perKind] tiles each for terrain and imagery per idle batch. (ParentPreload.kt)
enum ParentPreload {
    struct Tile: Hashable { let z: Int, x: Int, y: Int, geometry: Bool }
    static func plan(_ visible: [Tile], _ pose: CameraPose, perKind: Int = 12) -> [Tile] {
        let mx = (pose.longitude + 180) / 360, my = CameraMath.mercatorY(pose.latitude)
        func distance(_ t: Tile) -> Double {
            let n = Double(1 << t.z), dx = (Double(t.x) + 0.5) / n - mx, dy = (Double(t.y) + 0.5) / n - my
            return dx * dx + dy * dy
        }
        var result: [Tile] = []
        for geometry in [true, false] {
            let tiles = visible.filter { $0.geometry == geometry }
            guard let z = tiles.map({ $0.z }).max() else { continue }
            // Two thirds of the batch two levels up (sharper stand-ins), the rest three
            // levels up (wider reach), nearest to the camera first.
            for (up, quota) in [(2, perKind * 2 / 3), (3, perKind - perKind * 2 / 3)] {
                let level = z - up
                if level < 1 { continue }
                let n = 1 << level
                var seen = Set<Tile>(), candidates: [Tile] = []
                var parents = Set<Tile>(), parentOrder: [Tile] = []
                for t in tiles where t.z >= level {
                    let p = Tile(z: level, x: t.x >> (t.z - level), y: t.y >> (t.z - level), geometry: geometry)
                    if parents.insert(p).inserted { parentOrder.append(p) }
                }
                for p in parentOrder { for dy in -1...1 { for dx in -1...1 {
                    let y = p.y + dy
                    if y < 0 || y >= n { continue }
                    let c = Tile(z: level, x: ((p.x + dx) % n + n) % n, y: y, geometry: geometry)
                    if seen.insert(c).inserted { candidates.append(c) }
                } } }
                // Stable: equal distances keep their first-seen order, as Kotlin's sortedBy.
                let ordered = candidates.enumerated().sorted { a, b in
                    let da = distance(a.element), db = distance(b.element)
                    return da != db ? da < db : a.offset < b.offset
                }.map { $0.element }
                result.append(contentsOf: ordered.prefix(quota))
            }
        }
        return result
    }
}

/// The renderer's resident tiles (rl_residency): geometry count, image count (u32 LE
/// each), then each tile as z<<44 | x<<22 | y (u64 LE), geometry first.
enum Residency {
    static func parse(_ bytes: [UInt8]) -> (geometry: Set<TileId>, images: Set<TileId>)? {
        guard bytes.count >= 8 else { return nil }
        func u32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        let g = u32(0), i = u32(4)
        guard g >= 0, i >= 0, bytes.count >= 8 + (g + i) * 8 else { return nil }
        var geometry = Set<TileId>(), images = Set<TileId>()
        for k in 0..<(g + i) {
            var v: UInt64 = 0
            for b in 0..<8 { v |= UInt64(bytes[8 + k * 8 + b]) << (8 * UInt64(b)) }
            let id = TileId(Int(v >> 44), Int((v >> 22) & 0x3fffff), Int(v & 0x3fffff))
            if k < g { geometry.insert(id) } else { images.insert(id) }
        }
        return (geometry, images)
    }
}
