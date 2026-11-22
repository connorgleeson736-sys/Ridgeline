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
