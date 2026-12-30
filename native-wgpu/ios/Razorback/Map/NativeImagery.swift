import CoreGraphics
import Foundation
import ImageIO

/// The imagery source chain (NativeImagery.kt): for LINZ aerial, the corrected overview
/// imagery served online (to zoom 12), else the overview original or LINZ's own tile with
/// LINZ's shading taken out; Esri imagery where LINZ has none, blended along the
/// boundary (the gap atlas); NZ Topo and satellite for the other bases.
final class NativeImagery {
    private let assets: AssetSource
    private let fetch: (String) throws -> Data
    private let linz: (Int, Int, Int) -> String
    private let settings: () -> MapSettings.State
    private let overviewBase: String
    /// Screen pixels per point (NZ Topo's layer choice); set by the map view once known.
    var density: Double
    /// The catalogues, read once (under their own lock: decode workers share them).
    private let loadLock = NSLock()
    private var loaded: (catalog: JSONObject, atlas: JSONObject, shade: JSONObject?)?
    private func catalogues() -> (catalog: JSONObject, atlas: JSONObject, shade: JSONObject?) {
        loadLock.lock(); defer { loadLock.unlock() }
        if let l = loaded { return l }
        let l = ((try? JSONObject(assets.text("overview-index.json") ?? "{}")) ?? JSONObject(),
                 (try? JSONObject(assets.text("gap-atlas.json") ?? "{}")) ?? JSONObject(),
                 (try? JSONObject(assets.text("shade-index.json") ?? ""))?.optJSONObject("zooms"))
        loaded = l
        return l
    }
    private var catalog: JSONObject { catalogues().catalog }
    private var atlas: JSONObject { catalogues().atlas }
    private var shadeZooms: JSONObject? { catalogues().shade }
    private let lock = NSLock()
    private var shadeSets: [Int: Set<String>] = [:]
    private var shadeValues: [String: [UInt8]] = [:], shadeOrder: [String] = []
    private struct Meta { let data: JSONObject; let outer: [[SourceGeometry.Point]]; let inner: [[SourceGeometry.Point]]; let seams: [[SourceGeometry.Point]] }
    private var metadata: [String: Meta] = [:]
    private struct Plan { let factor: Double; let coarse: JSONObject?; let entry: Meta?; let mode: String }
    private var plans: [String: Plan] = [:], planOrder: [String] = []
    struct Failure: Error { let reason: String }

    init(_ assets: AssetSource, fetch: @escaping (String) throws -> Data, linz: @escaping (Int, Int, Int) -> String, settings: @escaping () -> MapSettings.State, overviewBase: String, density: Double) {
        self.assets = assets; self.fetch = fetch; self.linz = linz; self.settings = settings; self.overviewBase = overviewBase; self.density = density
    }
    /// Reads the catalogues (about 3 MB of JSON) ahead of the first imagery request.
    func initialize() { _ = catalogues() }
    /// Whether the catalogues are read (never waits for them: planning runs on the main thread).
    var ready: Bool { guard loadLock.try() else { return false }; defer { loadLock.unlock() }; return loaded != nil }
    /// The bundled coarse overview tile covering a tile (zoom 8 or less): shown at once
    /// in a new region, with no request to any server (NativeImagery.bootstrap).
    func bootstrap(_ z: Int, _ x: Int, _ y: Int) -> TileId? {
        guard let coarse = catalog.optJSONObject("coarse") else { return nil }
        return SourceDemand.coarseAsset(TileId(z, x, y)) { coarse.has($0) }
    }

    // ---- Decoding and drawing (RGBA, premultiplied: PixelPacking.rgbaOwned's layout) ----
    private func image(_ data: Data) throws -> CGImage {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw Failure(reason: "Imagery decode failed") }
        return i
    }
    private func tile(_ data: Data) throws -> CGImage {
        let i = try image(data)
        if i.width != 256 || i.height != 256 { throw Failure(reason: "Unexpected imagery size") }
        return i
    }
    /// [image] (or its [factor]×[factor] part for tile x, y) drawn to 256×256, filtered as Android's FILTER_BITMAP_FLAG.
    private func draw(_ image: CGImage, _ x: Int = 0, _ y: Int = 0, _ factor: Int = 1, over base: [UInt8]? = nil) throws -> [UInt8] {
        var out = base ?? [UInt8](repeating: 0, count: 262144)
        var source = image
        if factor > 1 {
            let size = Double(image.width) / Double(factor)
            let rect = CGRect(x: Double(x % factor) * size, y: Double(y % factor) * size, width: size, height: size)
            guard let c = image.cropping(to: rect.integral.width < 1 ? CGRect(x: rect.minX.rounded(.down), y: rect.minY.rounded(.down), width: 1, height: 1) : rect) else { throw Failure(reason: "crop") }
            source = c
        }
        let ok = out.withUnsafeMutableBytes { b -> Bool in
            guard let ctx = CGContext(data: b.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.interpolationQuality = factor > 1 ? .medium : .none
            if base == nil { ctx.setBlendMode(.copy) }
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        if !ok { throw Failure(reason: "no drawing context") }
        return out
    }

    // ---- LINZ's hillshading, taken back out (see NativeImagery.kt) ----
    private func shadeBlock(_ z: Int, _ x: Int, _ y: Int) -> String? {
        if z > SHADED_TO { return nil }
        let zooms = shadeZooms
        lock.lock(); defer { lock.unlock() }
        if shadeSets[z] == nil {
            var set = Set<String>()
            if let a = zooms?.optJSONArray("\(z)") { for i in 0..<a.length() { set.insert(a.optString(i)) } }
            shadeSets[z] = set
        }
        let block = "\(x >> 2)/\(y >> 2)"
        return shadeSets[z]!.contains(block) ? block : nil
    }
    private func hosted(_ path: String) -> String? { overviewBase.isBlank ? nil : "\(overviewBase.trimEnd(["/"]))/\(path)" }
    private func blockValues(_ z: Int, _ block: String) throws -> [UInt8]? {
        let key = "\(z)/\(block)"
        lock.lock(); if let v = shadeValues[key] { lock.unlock(); return v }; lock.unlock()
        let bytes: Data?
        if z <= SHADE_BUNDLED { bytes = assets.data("shade/\(z)/\(block).webp") }
        else { guard let url = hosted("shade/v1/\(z)/\(block).webp") else { return nil }; bytes = try fetch(url) }
        guard let data = bytes else { return nil }
        let i = try image(data)
        if i.width != SHADE_BLOCK || i.height != SHADE_BLOCK { return nil }
        // The green channel of the greyscale block (Android reads (pixel >> 8) & 0xff).
        var rgba = [UInt8](repeating: 0, count: SHADE_BLOCK * SHADE_BLOCK * 4)
        let ok = rgba.withUnsafeMutableBytes { b -> Bool in
            guard let ctx = CGContext(data: b.baseAddress, width: SHADE_BLOCK, height: SHADE_BLOCK, bitsPerComponent: 8, bytesPerRow: SHADE_BLOCK * 4, space: i.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.setBlendMode(.copy); ctx.draw(i, in: CGRect(x: 0, y: 0, width: SHADE_BLOCK, height: SHADE_BLOCK)); return true
        }
        if !ok { return nil }
        var values = [UInt8](repeating: 0, count: SHADE_BLOCK * SHADE_BLOCK)
        for p in 0..<values.count { values[p] = rgba[p * 4 + 1] }
        lock.lock(); shadeValues[key] = values; shadeOrder.append(key)
        while shadeOrder.count > SHADE_BLOCKS_KEPT { shadeValues[shadeOrder.removeFirst()] = nil }
        lock.unlock()
        return values
    }
    /// The photograph with LINZ's shading taken out (the photo itself where there is none).
    private func deshade(_ photo: [UInt8], _ z: Int, _ x: Int, _ y: Int) throws -> [UInt8] {
        guard let block = shadeBlock(z, x, y), let values = try ShadeCorrection.orNone({ try self.blockValues(z, block) }) else { return photo }
        var px = [UInt32](repeating: 0, count: 65536)
        for i in 0..<65536 { px[i] = UInt32(photo[i * 4 + 3]) << 24 | UInt32(photo[i * 4]) << 16 | UInt32(photo[i * 4 + 1]) << 8 | UInt32(photo[i * 4 + 2]) }
        if !ShadeCorrection.apply(&px, values, (x & 3) * 256, (y & 3) * 256) { return photo }
        var out = photo
        for i in 0..<65536 { let p = px[i]; out[i * 4] = UInt8((p >> 16) & 0xff); out[i * 4 + 1] = UInt8((p >> 8) & 0xff); out[i * 4 + 2] = UInt8(p & 0xff) }
        return out
    }

    // ---- The overview imagery ----
    private func variant() -> String { settings().natural ? "natural" : "raw" }
    private func hasSaved(_ z: Int, _ x: Int, _ y: Int) -> Bool {
        if z > 12 { return false }
        let key = "\(z)/\(x)/\(y)"
        if catalog.optJSONObject("coarse")?.has(key) == true { return true }
        // Overview packs are not bundled in the iOS app (they stream from the overview host).
        return false
    }
    private func saved(_ z: Int, _ x: Int, _ y: Int) -> Data? {
        guard let row = catalog.optJSONObject("coarse")?.optJSONObject("\(z)/\(x)/\(y)") else { return nil }
        return assets.data(row.optString(variant()).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }
    private func tileRow(_ z: Int, _ x: Int, _ y: Int) -> JSONObject? {
        guard let entry = catalog.optJSONObject("tiles")?.optJSONObject("\(z)/\(x)/\(y)") else { return nil }
        return entry.optJSONObject(variant()) ?? entry
    }
    /// An overview tile served online: its URL and exact length.
    private func streamed(_ z: Int, _ x: Int, _ y: Int) -> (String, Int)? {
        if z > 12 || hasSaved(z, x, y) { return nil }
        guard let row = tileRow(z, x, y) else { return nil }
        let length = row.optInt("bytes")
        if !(20...1048576).contains(length) { return nil }
        return OverviewStream.tileUrl(overviewBase, row.optString("file"), row.optLong("offset")).map { ($0, length) }
    }
    /// The corrected overview tile's address online.
    private func correctedStream(_ z: Int, _ x: Int, _ y: Int) -> String? {
        if z > 12 || hasSaved(z, x, y) { return nil }
        guard let row = tileRow(z, x, y) else { return nil }
        return OverviewStream.correctedUrl(overviewBase, row.optString("file"), row.optLong("offset"))
    }
    /// The photograph, and whether it comes already corrected for LINZ's shading.
    private func photo(_ z: Int, _ x: Int, _ y: Int) throws -> ([UInt8], Bool) {
        if hasSaved(z, x, y), let bytes = saved(z, x, y) { return (try draw(try tile(bytes)), false) }
        if let url = correctedStream(z, x, y), let bytes = try ShadeCorrection.orNone({ try self.fetch(url) }), OverviewStream.completeWebp(bytes) {
            return (try draw(try tile(bytes)), true)
        }
        if let (url, length) = streamed(z, x, y), let bytes = try? fetch(url), OverviewStream.complete(bytes, length) { return (try draw(try tile(bytes)), false) }
        return (try draw(try tile(try fetch(linz(z, x, y)))), false)
    }
    private func base(_ z: Int, _ x: Int, _ y: Int) throws -> [UInt8] {
        let (b, corrected) = try photo(z, x, y)
        return corrected ? b : try deshade(b, z, x, y)
    }

    // ---- Where LINZ has no imagery: the gap atlas ----
    private func rings(_ rows: JSONArray?) -> [[SourceGeometry.Point]] {
        guard let rows = rows else { return [] }
        return (0..<rows.length()).compactMap { i in rows.optJSONArray(i).map { r in (0..<r.length()).compactMap { j in r.optJSONArray(j).map { SourceGeometry.Point($0.optDouble(0), $0.optDouble(1)) } } } }
    }
    private func meta(_ key: String) -> Meta? {
        lock.lock(); if let m = metadata[key] { lock.unlock(); return m }; lock.unlock()
        guard let data = atlas.optJSONObject("entries")?.optJSONObject(key) else { return nil }
        let m = Meta(data: data, outer: rings(data.optJSONArray("outer")), inner: rings(data.optJSONArray("inner")), seams: rings(data.optJSONArray("seamRings")))
        lock.lock(); metadata[key] = m; lock.unlock()
        return m
    }
    private func plan(_ z: Int, _ x: Int, _ y: Int) -> Plan {
        let key = "\(z)/\(x)/\(y)"
        lock.lock(); if let p = plans[key] { lock.unlock(); return p }; lock.unlock()
        let az = atlas.optInt("z")
        let coarse = z < az ? atlas.optJSONObject("coarse")?.optJSONObject(key) : nil
        let factor = pow(2.0, Double(z - az))
        let entry = z >= az ? meta("\(jint((Double(x) / factor).rounded(.down)))/\(jint((Double(y) / factor).rounded(.down)))") : nil
        let mode: String
        if let c = coarse { mode = c.optBoolean("full") ? "esri" : "boundary" }
        else if let e = entry {
            let m = e.data
            mode = SourceGeometry.mode(z, x, y, m.optInt("z"), m.optInt("x"), m.optInt("y"), m.optInt("width"), m.optInt("height"), e.outer, e.inner, e.seams, m.optBoolean("vector"))
        } else { mode = "linz" }
        let p = Plan(factor: factor, coarse: coarse, entry: entry, mode: mode)
        lock.lock(); plans[key] = p; planOrder.append(key); while planOrder.count > 512 { plans[planOrder.removeFirst()] = nil }; lock.unlock()
        return p
    }
    /// Whether the tile is blended from several sources (worth keeping prepared).
    func composed(_ z: Int, _ x: Int, _ y: Int) -> Bool {
        guard settings().base == .LINZ else { return false }
        let mode = plan(z, x, y).mode
        return mode == "boundary" || (z > 18 && mode != "linz")
    }
    private func esri(_ z: Int, _ x: Int, _ y: Int) -> String { "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/\(z)/\(y)/\(x)" }
    private func alternateZoom(_ z: Int) -> Int { min(z, settings().base == .TOPO ? TOPO_MAX_ZOOM : 18) }
    /// NZ Topo's tile at zoom [z]: Topo250 or Topo50 by the chosen switch (TopoLayers).
    func topoUrl(_ z: Int, _ x: Int, _ y: Int) -> String { linz(z, x, y).replacingOccurrences(of: "/aerial/", with: "/\(TopoLayers.layer(z, settings().topoSwitch, density, low50: topoLow50))/") }
    /// The view is at Topo50's zooms: coarser NZ Topo tiles come from Topo50 as well (TopoLayers.layer).
    var topoLow50: Bool {
        get { lowLock.lock(); defer { lowLock.unlock() }; return low50 }
        set { lowLock.lock(); low50 = newValue; lowLock.unlock() }
    }
    private var low50 = false
    private let lowLock = NSLock()
    private func alternate(_ z: Int, _ x: Int, _ y: Int) -> String? {
        let mode = settings().base
        if mode == .LINZ { return nil }
        let ez = alternateZoom(z), factor = 1 << (z - ez)
        return mode == .TOPO ? topoUrl(ez, x / factor, y / factor) : esri(ez, x / factor, y / factor)
    }
    private func vetoFine(_ mask: inout [Bool], _ fine: JSONArray, _ z: Int, _ x: Int, _ y: Int) throws {
        var survey: [UInt8]? = nil
        for i in 0..<fine.length() {
            guard let row = fine.optJSONObject(i) else { continue }
            let fz = min(z, row.optInt("maxZoom", 19), 19), f = 1 << (z - fz)
            let bytes = try SurveyMasks.fetch(linz(fz, x / f, y / f), row.optString("name"), fetch)
            survey = try draw(try tile(bytes), x, y, f, over: survey ?? [UInt8](repeating: 0, count: 262144))
        }
        if let s = survey { for i in mask.indices where s[i * 4 + 3] > 0 { mask[i] = false } }
    }

    /// The tile's photograph's address (what an offline region saves for it), or nil where it
    /// comes from the app or the overview (zoom 12 and below, the bundled coarse tiles).
    func photoUrl(_ z: Int, _ x: Int, _ y: Int) -> String? {
        if let a = alternate(z, x, y) { return a }
        if z <= 12 { return nil }
        let p = plan(z, x, y)
        if p.mode == "linz" || p.mode == "boundary" { return linz(z, x, y) }
        if p.coarse != nil { return nil }
        let ez = min(z, 18), f = 1 << (z - ez)
        return esri(ez, x / f, y / f)
    }
    /// Fetches what [loadRgba] needs, to be kept offline. Past the zooms LINZ shades, a plain tile
    /// is one whole WebP file: nothing to decode or correct (NativeImagery.kt save).
    func save(_ z: Int, _ x: Int, _ y: Int) throws {
        var bytes: Data?
        // NZ Topo that cannot be had has other printed maps to try (loadRgba); the photo has not.
        if let other = alternate(z, x, y) { bytes = try? fetch(other) } else if z > SHADED_TO && plan(z, x, y).mode == "linz" { bytes = try fetch(linz(z, x, y)) }
        if let b = bytes, OverviewStream.completeWebp(b) { return }
        _ = try loadRgba(z, x, y)
    }
    /// The tile's pixels, ready to upload (256×256 RGBA).
    func loadRgba(_ z: Int, _ x: Int, _ y: Int) throws -> [UInt8] {
        precondition((0...22).contains(z))
        if let url = alternate(z, x, y) {
            let ez = alternateZoom(z)
            let bytes: Data
            do { bytes = try fetch(url) } catch {
                // A coarse Topo50 tile not to be had (offline: downloads keep Topo250 there): the Topo250 one.
                guard settings().base == .TOPO, ez < TopoLayers.firstTopo50(settings().topoSwitch, density), url.contains("/\(TopoLayers.TOPO50)/") else { throw error }
                bytes = try fetch(url.replacingOccurrences(of: "/\(TopoLayers.TOPO50)/", with: "/\(TopoLayers.TOPO250)/"))
            }
            let source = try tile(bytes)
            return z <= ez ? try draw(source) : try draw(source, x, y, 1 << (z - ez))
        }
        let p = plan(z, x, y)
        if p.mode == "linz" { return try base(z, x, y) }
        let ez = min(z, 18), f = 1 << (z - ez)
        let esriImage: CGImage
        if let c = p.coarse, let bytes = assets.data(c.optString("url").trimmingCharacters(in: CharacterSet(charactersIn: "/"))) { esriImage = try tile(bytes) }
        else { esriImage = try tile(try fetch(esri(ez, x / f, y / f))) }
        if p.mode == "esri" && (p.coarse != nil || z == ez) { return try draw(esriImage) }
        let cropped = try draw(esriImage, x, y, p.coarse != nil ? 1 : f)
        if p.mode != "boundary" { return cropped }
        let original = try base(z, x, y)
        if p.coarse != nil {
            // The coarse Esri tile drawn over the original, as Android's Canvas does.
            return try draw(esriImage, over: original)
        }
        guard let entry = p.entry else { return original }
        let m = entry.data
        var mask = SourceGeometry.mask(entry.outer, z, x, y, m.optInt("z"), m.optInt("x"), m.optInt("y"))
        let size = 256 / p.factor, px = Double(x) * size - Double(m.optInt("x") * 256), py = Double(y) * size - Double(m.optInt("y") * 256)
        let onSeam = !entry.seams.isEmpty && SourceGeometry.relation(entry.seams, [px - 2, py - 2, px + size + 2, py + size + 2]) != -1
        if onSeam, let fine = m.optJSONArray("fineSources") { try vetoFine(&mask, fine, z, x, y) }
        var out = original
        for i in 0..<65536 where mask[i] { for c in 0..<4 { out[i * 4 + c] = cropped[i * 4 + c] } }
        return out
    }
}
