import Foundation

/// Which terrain tasks may show a provisional measured interior. Plan ranks: 0 focus
/// parent, 1-4 focus leaves, 8+ fallback parents, 64+ other leaves in nearest-first
/// order. The four focus leaves and the next twelve nearest leaves are eligible; staged
/// interiors are bounded by the renderer's own limit. (ProgressiveTerrain.kt)
enum ProgressiveTerrain {
    static let MAX_STAGED = 16
    static func eligibleRank(_ priority: Int) -> Bool { priority <= 4 || (64..<76).contains(priority) }
}

/// A terrain tile's interior from its parent's elevation alone, while the neighbours'
/// (its rim) still load. Never claims a complete grid: only the 128² measured vertices
/// are set. Packet: the measured rectangle (4 × i32), then 129×129 f32 heights, little
/// endian (rl_upload_interior). (MeasuredInterior.kt)
enum MeasuredInterior {
    struct Patch { let rect: [Int]; let packet: [UInt8] }
    static func sample(_ z: Int, _ x: Int, _ y: Int, _ main: DemSampling.Raster) -> Patch? {
        guard (1...19).contains(z), main.id.z == z - 1, main.id.x == x / 2, main.id.y == y / 2 else { return nil }
        let rect = [x % 2 == 0 ? 1 : 0, y % 2 == 0 ? 1 : 0, x % 2 == 0 ? 128 : 127, y % 2 == 0 ? 128 : 127]
        var packet = [UInt8](); packet.reserveCapacity(16 + 129 * 129 * 4)
        func put(_ v: UInt32) { packet.append(UInt8(v & 255)); packet.append(UInt8(v >> 8 & 255)); packet.append(UInt8(v >> 16 & 255)); packet.append(UInt8(v >> 24 & 255)) }
        for v in rect { put(UInt32(bitPattern: Int32(v))) }
        for j in 0...128 { for i in 0...128 {
            if i < rect[0] || i > rect[2] || j < rect[1] || j > rect[3] { put(0); continue }
            let px = (Double(x) * 256 + Double(i) * 2) / 2 - 0.5, py = (Double(y) * 256 + Double(j) * 2) / 2 - 0.5
            let ix = Int(floor(px)), iy = Int(floor(py)), fx = px - Double(ix), fy = py - Double(iy)
            let xx = ix - main.id.x * 256, yy = iy - main.id.y * 256
            func h(_ dx: Int, _ dy: Int) -> Float {
                let v = main.samples[(yy + dy) * 256 + xx + dx]
                return v != 0 ? v : DemSampling.sample(main, Double(ix + dx), Double(iy + dy), z - 1)
            }
            let a = Double(h(0, 0)) * (1 - fx) * (1 - fy) + Double(h(1, 0)) * fx * (1 - fy)
            let b = Double(h(0, 1)) * (1 - fx) * fy + Double(h(1, 1)) * fx * fy
            let value = Float(a + b)
            if !value.isFinite { return nil }
            put(value.bitPattern)
        } }
        return Patch(rect: rect, packet: packet)
    }
}
