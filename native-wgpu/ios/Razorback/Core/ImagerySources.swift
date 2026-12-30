import Foundation

/// LINZ's shading layers stop at zoom 14 (its aerial config's maxZoom).
let SHADED_TO = 14
/// Shading corrections bundled in the app to this zoom; finer ones are fetched.
let SHADE_BUNDLED = 9
/// Correction blocks: 4x4 tiles; decoded blocks kept.
let SHADE_BLOCK = 1024
let SHADE_BLOCKS_KEPT = 12
/// LINZ topo-raster's finest real detail (z18 tiles are upscaled z17).
let TOPO_MAX_ZOOM = 17
/// Screen pixels per NZ Topo tile when choosing its zoom (2D only).
let TOPO_TARGET_PX = 256.0

/// Work that is pending, cancelled or aborted: never turned into a fallback.
protocol NotAFallback: Error {}
struct Cancelled: NotAFallback {}

/// LINZ's aerial hillshading taken back out (NativeImagery.deshade). A block holds
/// keep*255 for 4x4 tiles (1024 px a side); a photo's own colour is its colour divided
/// by keep. (ShadeCorrection.kt)
enum ShadeCorrection {
    /// Divides [px] (one 256 px tile, ARGB) by the block's keep at tile offset ([ox],[oy])
    /// in place, rounding and capping at 255. False where nothing is shaded.
    @discardableResult static func apply(_ px: inout [UInt32], _ values: [UInt8], _ ox: Int, _ oy: Int) -> Bool {
        precondition(px.count == 65536 && values.count == SHADE_BLOCK * SHADE_BLOCK && (0...(SHADE_BLOCK - 256)).contains(ox) && (0...(SHADE_BLOCK - 256)).contains(oy))
        var changed = false
        for r in 0..<256 {
            let base = (oy + r) * SHADE_BLOCK + ox
            for c in 0..<256 {
                let v = Int(values[base + c])
                if v == 255 { continue }
                let k = max(v, 1), h = k >> 1, i = r * 256 + c, p = px[i]
                let red = min(255, (Int((p >> 16) & 0xff) * 255 + h) / k), green = min(255, (Int((p >> 8) & 0xff) * 255 + h) / k), blue = min(255, (Int(p & 0xff) * 255 + h) / k)
                px[i] = (p & 0xff000000) | UInt32(red << 16) | UInt32(green << 8) | UInt32(blue)
                changed = true
            }
        }
        return changed
    }
    /// The correction, or nil when it cannot be had (offline, not on the host): the photo
    /// is then shown as LINZ shades it. Pending, cancelled or aborted work is rethrown.
    static func orNone<T>(_ read: () throws -> T?, _ checkPreparation: () throws -> Void = {}) throws -> T? {
        do { return try read() } catch let e as NotAFallback { throw e } catch { try checkPreparation(); return nil }
    }
}

/// Seam vetoes use only survey alpha: WebP, the PNG as fallback. (SurveyMasks.kt)
enum SurveyMasks {
    /// [aerial] is the tile's LINZ aerial address (".webp?api=...").
    static func url(_ aerial: String, _ name: String, png: Bool = false) -> String {
        let u = aerial.replacingOccurrences(of: "/aerial/", with: "/\(name)/")
        return png ? u.replacingOccurrences(of: ".webp?", with: ".png?") : u
    }
    static func fetch(_ aerial: String, _ name: String, _ fetch: (String) throws -> Data, _ checkPreparation: () throws -> Void = {}) throws -> Data {
        do { return try fetch(url(aerial, name)) } catch let e as NotAFallback { throw e } catch { try checkPreparation(); return try fetch(url(aerial, name, png: true)) }
    }
}

/// Pixel-centre even/odd polygons, identical to regional-blend.js (including holes). (SourceGeometry.kt)
enum SourceGeometry {
    struct Point: Equatable { let x: Double; let y: Double; init(_ x: Double, _ y: Double) { self.x = x; self.y = y } }
    static func relation(_ rings: [[Point]], _ box: [Double]) -> Int {
        for ring in rings where ring.count >= 2 {
            for i in 1..<ring.count {
                let a = ring[i - 1], b = ring[i]
                if max(a.x, b.x) >= box[0] && min(a.x, b.x) <= box[2] && max(a.y, b.y) >= box[1] && min(a.y, b.y) <= box[3] { return 0 }
            }
        }
        let x = (box[0] + box[2]) / 2, y = (box[1] + box[3]) / 2
        var hit = false
        for ring in rings where !ring.isEmpty {
            var j = ring.count - 1
            for i in ring.indices {
                let a = ring[i], b = ring[j]
                if (a.y > y) != (b.y > y) && x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
                j = i
            }
        }
        return hit ? 1 : -1
    }
    static func mode(_ z: Int, _ x: Int, _ y: Int, _ mz: Int, _ mx: Int, _ my: Int, _ width: Int, _ height: Int, _ outer: [[Point]], _ inner: [[Point]], _ seams: [[Point]], _ vector: Bool) -> String {
        let size = 256 * pow(2.0, Double(mz - z)), px = Double(x) * size - Double(mx) * 256.0, py = Double(y) * size - Double(my) * 256.0
        if px + size < 0 || py + size < 0 || px > Double(width) || py > Double(height) { return "linz" }
        let box = [px - 2, py - 2, px + size + 2, py + size + 2]
        if !seams.isEmpty && relation(seams, box) != -1 { return "boundary" }
        if relation(outer, box) == -1 { return "linz" }
        if relation(vector ? outer : inner, box) == 1 { return "esri" }
        return "boundary"
    }
    static func mask(_ rings: [[Point]], _ z: Int, _ x: Int, _ y: Int, _ mz: Int, _ mx: Int, _ my: Int) -> [Bool] {
        let f = pow(2.0, Double(z - mz)), dx = (Double(mx) * f - Double(x)) * 256, dy = (Double(my) * f - Double(y)) * 256
        var edges: [(Double, Double, Double, Double)] = []
        for ring in rings where ring.count >= 2 {
            for i in 1..<ring.count {
                let a = ring[i - 1], b = ring[i]
                let ax = a.x * f + dx, ay = a.y * f + dy, bx = b.x * f + dx, by = b.y * f + dy
                if ay != by && max(ay, by) > 0.5 && min(ay, by) < 255.5 { edges.append((ax, ay, bx, by)) }
            }
        }
        var result = [Bool](repeating: false, count: 256 * 256), xs: [Double] = []
        for row in 0...255 {
            let py = Double(row) + 0.5
            xs.removeAll(keepingCapacity: true)
            for e in edges where (e.1 > py) != (e.3 > py) { xs.append(e.0 + (py - e.1) * (e.2 - e.0) / (e.3 - e.1)) }
            xs.sort()
            var j = 0
            while j < xs.count - 1 {
                let lo = max(0, jint((xs[j] - 0.5).rounded(.up))), hi = min(256, jint((xs[j + 1] - 0.5).rounded(.up)))
                if lo < hi { for col in lo..<hi { result[row * 256 + col] = true } }
                j += 2
            }
        }
        return result
    }
}

/// The overview imagery served online (tools/overviews/publish.py). (OverviewStream.kt)
enum OverviewStream {
    private static let payload = JRegex("[a-f0-9]{64}")
    /// Where the packed image at [offset] in payload [file] is served, or nil.
    static func tileUrl(_ base: String, _ file: String, _ offset: Int64) -> String? {
        if base.isBlank || !payload.matches(file) || offset < 0 { return nil }
        return "\(base.trimEnd(["/"]))/tiles/\(file)/\(offset).webp"
    }
    /// The same tile with LINZ's shading already taken out (quality 95).
    static func correctedUrl(_ base: String, _ file: String, _ offset: Int64) -> String? { tileUrl(base, file, offset)?.replacingOccurrences(of: "/tiles/", with: "/ctiles-q95/") }
    /// A whole WebP file: its RIFF header's length is the length received.
    static func completeWebp(_ bytes: Data) -> Bool {
        let b = [UInt8](bytes.prefix(12))
        guard bytes.count >= 20, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 else { return false }
        let riff = Int64(b[4]) | Int64(b[5]) << 8 | Int64(b[6]) << 16 | Int64(b[7]) << 24
        return riff + 8 == Int64(bytes.count)
    }
    private static let pack = JRegex("Ridgeline-Overviews-(NI-)?[0-9.]+-[0-9]+-of-[0-9]+\\.zip")
    static func packUrl(_ base: String, _ name: String) -> String? {
        if base.isBlank || !pack.matches(name) { return nil }
        return "\(base.trimEnd(["/"]))/packs/\(name)"
    }
    /// A served tile is used only when it is exactly the packed image's length.
    static func complete(_ bytes: Data, _ expected: Int) -> Bool { bytes.count == expected }
}
