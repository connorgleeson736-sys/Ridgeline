import Foundation

/// Exact original pixel-centre sampling, with no redundant interpolation at integer pixels. (DemSampling.kt)
enum DemSampling {
    final class Raster { let id: TileId; let samples: [Float]; init(_ id: TileId, _ samples: [Float]) { self.id = id; self.samples = samples } }
    struct Failure: Error { let reason: String }
    /// The terrain source zoom for a geometry zoom (one level coarser; DEMs stop at 18).
    static func terrainSourceZoom(_ geometryZoom: Int) -> Int { precondition((0...22).contains(geometryZoom)); return (geometryZoom - 1).coerceIn(0, 18) }
    static func sample(_ record: Raster, _ gx: Double, _ gy: Double, _ z: Int) -> Float {
        let scale = pow(2.0, Double(z - record.id.z))
        let px = ((gx + 0.5) / scale - 0.5 - Double(record.id.x * 256)).coerceIn(0.0, 255.0)
        let py = ((gy + 0.5) / scale - 0.5 - Double(record.id.y * 256)).coerceIn(0.0, 255.0)
        let x = Int(px.rounded(.down)), y = Int(py.rounded(.down)), fx = px - Double(x), fy = py - Double(y)
        func h(_ a: Int, _ b: Int) -> Double { Double(record.samples[b * 256 + a]) }
        return Float(h(x, y) * (1 - fx) * (1 - fy) + h(min(255, x + 1), y) * fx * (1 - fy) + h(x, min(255, y + 1)) * (1 - fx) * fy + h(min(255, x + 1), min(255, y + 1)) * fx * fy)
    }
    private static func floorMod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }
    private static func floorDiv(_ a: Int, _ n: Int) -> Int { Int((Double(a) / Double(n)).rounded(.down)) }
    /// Pixel-centre bilinear ground height from available original DEMs only.
    static func point(_ z: Int, _ mx: Double, _ my: Double, _ available: (TileId) -> Raster?) -> Float? {
        if !(0...18).contains(z) || !mx.isFinite || !my.isFinite || !(0.0...1.0).contains(my) { return nil }
        let n = 1 << z, size = n * 256
        let px = (mx - mx.rounded(.down)) * Double(size) - 0.5, py = my * Double(size) - 0.5
        let ix = Int(px.rounded(.down)), iy = Int(py.rounded(.down)), fx = px - Double(ix), fy = py - Double(iy)
        func height(_ x: Int, _ y: Int) -> Float? {
            let gx = floorMod(x, size), gy = y.coerceIn(0, size - 1)
            guard let record = available(TileId(z, gx / 256, gy / 256)) else { return nil }
            let exact = record.samples[(gy % 256) * 256 + gx % 256]
            let v = record.id.z == z && exact != 0 ? exact : sample(record, Double(gx), Double(gy), z)
            return v.isFinite ? v : nil
        }
        guard let a = height(ix, iy), let b = height(ix + 1, iy), let c = height(ix, iy + 1), let d = height(ix + 1, iy + 1) else { return nil }
        let r = Float(Double(a) * (1 - fx) * (1 - fy) + Double(b) * fx * (1 - fy) + Double(c) * (1 - fx) * fy + Double(d) * fx * fy)
        return r.isFinite ? r : nil
    }
    /// DEM tiles touched by the full-resolution mesh and its pixel-centre halo.
    static func footprint(_ z: Int, _ x: Int, _ y: Int, _ sourceZoom: Int? = nil) -> [TileId] {
        let dz = sourceZoom ?? min(z, 18)
        precondition((0...min(z, 18)).contains(dz))
        let factor = Double(1 << (z - dz)), n = 1 << dz
        func lo(_ v: Int) -> Int { Int((Double(v) * 256.0 / factor - 0.5).rounded(.down)) }
        func hi(_ v: Int) -> Int { Int(((Double(v) * 256.0 + 256) / factor - 0.5).rounded(.down)) + 1 }
        var ids: [TileId] = [], seen = Set<TileId>()
        for ty in floorDiv(lo(y), 256)...floorDiv(hi(y), 256) {
            for tx in floorDiv(lo(x), 256)...floorDiv(hi(x), 256) {
                let id = TileId(dz, floorMod(tx, n), ty.coerceIn(0, n - 1))
                if seen.insert(id).inserted { ids.append(id) }
            }
        }
        return ids
    }
    /// A tile's 129×129 heights (row-major) at the source zoom [terrainSourceZoom].
    static func terrainMesh(_ z: Int, _ x: Int, _ y: Int, _ check: () throws -> Void = {}, _ load: (TileId) throws -> Raster) throws -> [Float] {
        try meshAtSourceZoom(z, x, y, terrainSourceZoom(z), check, load)
    }
    static func mesh(_ z: Int, _ x: Int, _ y: Int, _ load: (TileId) throws -> Raster) throws -> [Float] { try meshAtSourceZoom(z, x, y, min(z, 18), {}, load) }
    private static func meshAtSourceZoom(_ z: Int, _ x: Int, _ y: Int, _ dz: Int, _ check: () throws -> Void, _ load: (TileId) throws -> Raster) throws -> [Float] {
        let factor = Double(1 << (z - dz)), n = 1 << dz
        let ids = footprint(z, x, y, dz)
        var columns: [Int] = [], rows: [Int] = []
        for id in ids { if !columns.contains(id.x) { columns.append(id.x) }; if !rows.contains(id.y) { rows.append(id.y) } }
        var halo = [Raster?](repeating: nil, count: columns.count * rows.count)
        for id in ids { halo[rows.firstIndex(of: id.y)! * columns.count + columns.firstIndex(of: id.x)!] = try load(id) }
        var pixelsX = [Int](repeating: 0, count: 258), slotsX = [Int](repeating: 0, count: 258), weightsX = [Double](repeating: 0, count: 129)
        for i in 0...128 {
            let px = (Double(x) * 256.0 + Double(i) * 2.0) / factor - 0.5, ix = Int(px.rounded(.down))
            weightsX[i] = px - Double(ix)
            for tap in 0...1 { let gx = floorMod(ix + tap, n * 256), at = i * 2 + tap; pixelsX[at] = gx; slotsX[at] = columns.firstIndex(of: gx / 256) ?? 0 }
        }
        func height(_ px: Int, _ py: Int, _ slot: Int) -> Float {
            let record = halo[slot]!
            let lx = px % 256, ly = py % 256, exact = record.samples[ly * 256 + lx]
            if record.id.z != dz { return sample(record, Double(px), Double(py), dz) }
            if exact != 0 { return exact }
            // Sea level (exactly zero) as sample() gives it at a whole pixel, bit for bit.
            let s = record.samples, x1 = min(255, lx + 1), y1 = min(255, ly + 1)
            let b = s[ly * 256 + x1], c = s[y1 * 256 + lx], d = s[y1 * 256 + x1]
            if !b.isFinite || !c.isFinite || !d.isFinite { return .nan }
            func negative(_ v: Float) -> Bool { v.sign == .minus }
            return negative(exact) && negative(b) && negative(c) && negative(d) ? -0.0 : 0.0
        }
        var out = [Float](); out.reserveCapacity(129 * 129)
        for j in 0...128 {
            try check()
            let py = (Double(y) * 256.0 + Double(j) * 2.0) / factor - 0.5, iy = Int(py.rounded(.down)), fy = py - Double(iy)
            let py0 = iy.coerceIn(0, n * 256 - 1), py1 = (iy + 1).coerceIn(0, n * 256 - 1)
            let row0 = (rows.firstIndex(of: py0 / 256) ?? 0) * columns.count, row1 = (rows.firstIndex(of: py1 / 256) ?? 0) * columns.count
            for i in 0...128 {
                let a = i * 2, b = a + 1, fx = weightsX[i]
                let h = Float(Double(height(pixelsX[a], py0, row0 + slotsX[a])) * (1 - fx) * (1 - fy) + Double(height(pixelsX[b], py0, row0 + slotsX[b])) * fx * (1 - fy) +
                              Double(height(pixelsX[a], py1, row1 + slotsX[a])) * (1 - fx) * fy + Double(height(pixelsX[b], py1, row1 + slotsX[b])) * fx * fy)
                guard h.isFinite else { throw Failure(reason: "a height that is not a number") }
                out.append(h)
            }
        }
        return out
    }
}
