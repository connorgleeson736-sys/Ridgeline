import Foundation

/// Longitude/latitude bounds (TileLoader.Bounds).
struct GeoBounds: Equatable {
    let west: Double, south: Double, east: Double, north: Double
    init(_ west: Double, _ south: Double, _ east: Double, _ north: Double) { self.west = west; self.south = south; self.east = east; self.north = north }
    /// Inside New Zealand's mainland box and not empty (OfflineStore's check).
    var inNewZealand: Bool { west >= 165 && east <= 180 && south >= -49 && north <= -33 && west < east && south < north }
}

/// Areas painted for offline download (PaintedArea.kt): a grid of zoom-[CELL_ZOOM]
/// cells (about 440 m square in New Zealand), each with one of [DETAILS]. Painting
/// overwrites, erasing removes; each stroke can be undone. Pure, unit tested.
/// Thread-safe: the overlay and the estimate read it off the main thread.
final class PaintedArea {
    static let CELL_ZOOM = 16
    static let GRID = 1 << CELL_ZOOM
    /// Every detail a cell can have, as its imagery zoom, coarse to fine. Zooms 13 and 15 are
    /// no longer offered: areas saved with them (1.0.4 and earlier) keep them.
    static let DETAILS = [13, 14, 15, 16, 17, 18]
    /// The details offered (indices in [DETAILS]): Overview, Standard, Detailed, Maximum.
    static let CHOICES = [1, 3, 4, 5]
    static let STANDARD = 3
    static let NAMES = ["Overview", "Overview", "Standard", "Standard", "Detailed", "Maximum"]
    /// Red, orange, yellow, green (ARGB): as the stored-detail legend.
    static let COLORS: [UInt32] = [0xffe0503a, 0xffe0503a, 0xffef8a2b, 0xffef8a2b, 0xffe8c22e, 0xff3fae5a]
    /// The offered detail of the same name as [d].
    static func choice(_ d: Int) -> Int { CHOICES.first { NAMES[$0] == NAMES[d] } ?? STANDARD }
    static let MAX_DETAIL_ZOOM = 18
    /// The finest elevation a download keeps. Terrain is drawn from elevation one zoom coarser
    /// than its imagery (DemSampling.terrainSourceZoom), so 17 is all that zoom-18 imagery uses.
    static let ELEVATION_ZOOM = 17
    /// Version 1's details (zooms 13, 14, 15, 17) in [DETAILS].
    private static let VERSION_1 = [0, 1, 2, 4]
    /// About 100,000 km²: more than the South Island's hill country.
    static let MAX_CELLS = 400_000
    private static let MAX_DAB_CELLS = 200_000
    private static let MAX_UNDO = 50

    private let lock = NSLock()
    /// Cell key (y · 2^16 + x at zoom 16) to detail index in [DETAILS].
    private var cells: [Int: Int] = [:]
    /// Each stroke's previous values (-1: unpainted), newest last.
    private var strokes: [[Int: Int]] = []
    private var open: [Int: Int]?
    private(set) var revision: Int64 = 0

    init() {}
    var size: Int { lock.lock(); defer { lock.unlock() }; return cells.count }
    func isEmpty() -> Bool { size == 0 }
    func canUndo() -> Bool { lock.lock(); defer { lock.unlock() }; return !strokes.isEmpty || !(open?.isEmpty ?? true) }
    func detailAt(_ key: Int) -> Int { lock.lock(); defer { lock.unlock() }; return cells[key] ?? -1 }
    func snapshot() -> [Int: Int] { lock.lock(); defer { lock.unlock() }; return cells }

    func begin() { end(); lock.lock(); open = [:]; lock.unlock() }
    /// Ends the current stroke (kept for undo if it changed anything).
    func end() {
        lock.lock(); defer { lock.unlock() }
        guard let s = open else { return }
        open = nil
        if !s.isEmpty { strokes.append(s); while strokes.count > PaintedArea.MAX_UNDO { strokes.removeFirst() } }
    }
    /// Reverts the current stroke (a second finger turned it into a map gesture).
    func cancel() { lock.lock(); defer { lock.unlock() }; guard let s = open else { return }; open = nil; restore(s) }
    func undo() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let o = open, !o.isEmpty { open = nil; restore(o); return true }
        guard let s = strokes.popLast() else { return false }
        restore(s); return true
    }
    private func restore(_ previous: [Int: Int]) {
        for (k, v) in previous { if v < 0 { cells[k] = nil } else { cells[k] = v } }
        revision += 1
    }
    private func set(_ key: Int, _ value: Int) {
        let before = cells[key] ?? -1
        if before == value { return }
        if open == nil { open = [:] }
        if open![key] == nil { open![key] = before }
        if value < 0 { cells[key] = nil } else { cells[key] = value }
        revision += 1
    }
    /// Paints (or with [detail] -1 erases) a disc at Mercator ([mx], [my]) with radius
    /// [r] in Mercator units: cells whose centre is inside, plus the cell under the
    /// centre so a small brush always paints something.
    func dab(_ mx: Double, _ my: Double, _ r: Double, _ detail: Int) {
        lock.lock(); defer { lock.unlock() }
        dabLocked(mx, my, r, detail)
    }
    private func dabLocked(_ mx: Double, _ my: Double, _ r: Double, _ detail: Int) {
        if !mx.isFinite || !my.isFinite { return }
        let g = PaintedArea.GRID, n = Double(g), rc = max(r, 0.0) * n
        let cx = mx * n, cy = my * n
        func cell(_ v: Double) -> Int { Int(floor(v).coerceIn(-1e9, 1e9)).coerceIn(0, g - 1) }
        let x0 = cell(cx - rc), x1 = cell(cx + rc), y0 = cell(cy - rc), y1 = cell(cy + rc)
        if (x1 - x0 + 1) * (y1 - y0 + 1) > PaintedArea.MAX_DAB_CELLS { return }
        for y in y0...y1 { for x in x0...x1 {
            let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
            if dx * dx + dy * dy <= rc * rc { paint(PaintedArea.key(x, y), detail) }
        } }
        paint(PaintedArea.key(cell(cx), cell(cy)), detail)
    }
    /// True where a brush at a detail must leave a cell as it is (key, brush detail, the cell's
    /// detail): a track's line at a higher detail. Called with the lock held.
    var keep: ((Int, Int, Int) -> Bool)?
    private func paint(_ key: Int, _ detail: Int) {
        if detail < 0 { set(key, -1) } else if keep?(key, detail, cells[key] ?? -1) == true { return } else if cells.count < PaintedArea.MAX_CELLS || cells[key] != nil { set(key, detail) }
    }
    /// Dabs every [r]/2 along a straight segment.
    func line(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ r: Double, _ detail: Int) {
        lock.lock(); defer { lock.unlock() }
        lineLocked(ax, ay, bx, by, r, detail)
    }
    private func lineLocked(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ r: Double, _ detail: Int) {
        let raw = ceil(hypot(bx - ax, by - ay) / max(r * 0.5, 1e-9))
        let steps = min(4096, max(1, raw.isFinite ? Int(min(raw, 1e9)) : 4096))
        for i in 1...steps { let t = Double(i) / Double(steps); dabLocked(ax + (bx - ax) * t, ay + (by - ay) * t, r, detail) }
    }
    /// A corridor [halfWidthMeters] either side of a route, as one stroke.
    func corridor(_ points: [Coordinate], _ halfWidthMeters: Double, _ detail: Int) {
        if points.isEmpty { return }
        begin()
        lock.lock()
        var previous: (Double, Double)?
        for p in points {
            let mx = (p.longitude + 180) / 360, my = CameraMath.mercatorY(p.latitude)
            let r = PaintedArea.metersToMercator(halfWidthMeters, p.latitude)
            if let last = previous { lineLocked(last.0, last.1, mx, my, r, detail) } else { dabLocked(mx, my, r, detail) }
            previous = (mx, my)
        }
        lock.unlock()
        end()
    }
    /// Cells the open stroke has changed so far.
    func openKeys() -> Set<Int> { lock.lock(); defer { lock.unlock() }; return open.map { Set($0.keys) } ?? [] }
    /// The cells a corridor would paint, without painting them.
    static func corridorKeys(_ points: [Coordinate], _ halfWidthMeters: Double) -> Set<Int> {
        let a = PaintedArea(); a.corridor(points, halfWidthMeters, 0); return Set(a.snapshot().keys)
    }
    func clear() {
        if isEmpty() { return }
        begin()
        lock.lock(); for k in Array(cells.keys) { set(k, -1) }; lock.unlock()
        end()
    }
    func replace(_ values: [Int: Int]) { lock.lock(); cells = values; strokes.removeAll(); open = nil; revision += 1; lock.unlock() }

    /// Image tiles to download (see [tilesOf]).
    func tiles() -> [TileId] { PaintedArea.tilesOf(snapshot()) }
    func bounds() -> GeoBounds? { PaintedArea.boundsOf(snapshot()) }
    func maxDetail() -> Int { snapshot().values.max().map { PaintedArea.DETAILS[$0] } ?? -1 }
    func encode() -> String { PaintedArea.encode(snapshot()) }

    /// Image tiles to download: every tile from zoom 0 to each cell's detail zoom that
    /// covers a painted cell, ordered coarse to fine (then by x, then y).
    static func tilesOf(_ cells: [Int: Int], _ finest: Int = MAX_DETAIL_ZOOM) -> [TileId] {
        var byZoom = [Set<Int64>](repeating: [], count: MAX_DETAIL_ZOOM + 1)
        for (k, d) in cells {
            let x = k & 0xffff, y = k >> 16, dz = min(DETAILS[d], finest)
            for z in 0...min(dz, CELL_ZOOM) { byZoom[z].insert(pack(x >> (CELL_ZOOM - z), y >> (CELL_ZOOM - z))) }
            if dz > CELL_ZOOM { for z in (CELL_ZOOM + 1)...dz {
                let f = 1 << (z - CELL_ZOOM)
                for dy in 0..<f { for dx in 0..<f { byZoom[z].insert(pack(x * f + dx, y * f + dy)) } }
            } }
        }
        var out: [TileId] = []
        out.reserveCapacity(byZoom.reduce(0) { $0 + $1.count })
        for z in byZoom.indices { for v in byZoom[z].sorted() { out.append(TileId(z, Int(v >> 32), Int(v & 0xffffffff))) } }
        return out
    }
    /// Longitude/latitude bounds of the painted cells, or nil if none.
    static func boundsOf(_ cells: [Int: Int]) -> GeoBounds? {
        if cells.isEmpty { return nil }
        var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
        for k in cells.keys { let x = k & 0xffff, y = k >> 16; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
        let n = Double(GRID)
        return GeoBounds(Double(x0) / n * 360 - 180, CameraMath.latitude(Double(y1 + 1) / n), Double(x1 + 1) / n * 360 - 180, CameraMath.latitude(Double(y0) / n))
    }
    static func key(_ x: Int, _ y: Int) -> Int { (y << 16) | (x & 0xffff) }
    /// An n×n RGBA coverage image of [cells] around (cx, cy) ± half (Mercator 0..1), and its
    /// bounds (west, north, east, south). The image is locked to the cells' grid: a texel is a
    /// whole number of cells (or a cell a whole number of texels) and its window starts on a texel
    /// edge, so a painted shape looks the same at every zoom (sampling between cells made its edges
    /// jump). A texel any part of which is painted is drawn whole, at [alpha], so edges stay sharp
    /// when zoomed out (fading part-painted texels made them look soft); [under] gives the colour
    /// (ARGB, 0 for none) where nothing is painted.
    static func raster(_ cells: [Int: Int], _ cx: Double, _ cy: Double, _ half: Double, _ n: Int, _ alpha: Int,
                       under: ((Double, Double) -> UInt32)? = nil) -> ([UInt8], [Double]) {
        let g = GRID
        var out = [UInt8](repeating: 0, count: n * n * 4)
        let k = Int(ceil(log2(2 * half * Double(g) / Double(n)))).coerceIn(-8, 16)
        let texel = pow(2.0, Double(k)) / Double(g)
        let x0 = Int(floor((cx - half) / texel)), y0 = Int(floor((cy - half) / texel))
        let wx = Double(x0) * texel, wy = Double(y0) * texel, span = Double(n) * texel
        func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
        // Work follows the painted cells, not the image (a large image redrawn texel by texel
        // as the map panned made it stutter).
        let a = UInt8(alpha.coerceIn(1, 255))
        out.withUnsafeMutableBufferPointer { buffer in
            let o = buffer
            func put(_ i: Int, _ d: Int) {
                let c = COLORS[d], j = i * 4
                o[j] = UInt8(c >> 16 & 255); o[j + 1] = UInt8(c >> 8 & 255); o[j + 2] = UInt8(c & 255); o[j + 3] = a
            }
            if k <= 0 {
                let per = 1 << -k
                for (cell, d) in cells where d >= 0 {
                    let c0 = (cell & 0xffff) * per - x0, r0 = (cell >> 16) * per - y0
                    if c0 >= n || r0 >= n || c0 + per <= 0 || r0 + per <= 0 { continue }
                    let ca = max(0, c0), cb = min(n, c0 + per)
                    for row in max(0, r0)..<min(n, r0 + per) { let base = row * n; for col in ca..<cb { put(base + col, d) } }
                }
            } else {
                let per = 1 << k
                var best = [Int: Int]()
                for (cell, d) in cells where d >= 0 {
                    let col = floorDiv(cell & 0xffff, per) - x0, row = floorDiv(cell >> 16, per) - y0
                    if col < 0 || col >= n || row < 0 || row >= n { continue }
                    let i = row * n + col
                    if let b0 = best[i], d <= b0 { continue }
                    best[i] = d; put(i, d)
                }
            }
            guard let under = under else { return }
            for row in 0..<n {
                let my = wy + (Double(row) + 0.5) * texel
                for col in 0..<n {
                    let j = (row * n + col) * 4
                    if o[j + 3] != 0 { continue }
                    let argb = under(wx + (Double(col) + 0.5) * texel, my)
                    if argb == 0 { continue }
                    o[j] = UInt8(argb >> 16 & 255); o[j + 1] = UInt8(argb >> 8 & 255); o[j + 2] = UInt8(argb & 255); o[j + 3] = UInt8(argb >> 24)
                }
            }
        }
        return (out, [wx, wy, wx + span, wy + span])
    }
    private static func pack(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | (Int64(y) & 0xffffffff) }
    static func metersToMercator(_ meters: Double, _ latitude: Double) -> Double { meters / (40_075_016.686 * cos(latitude * .pi / 180)) }
    /// Paint colour index for a stored imagery zoom, or -1 (below Overview).
    static func detailForZoom(_ z: Int) -> Int { DETAILS.lastIndex { $0 <= z } ?? -1 }
    /// Compact text form: per detail, the count and sorted key deltas as varints; gzip;
    /// Base64 (no wraps).
    static func encode(_ cells: [Int: Int]) -> String {
        var raw: [UInt8] = [2]
        func varint(_ value: Int64) { var v = UInt64(bitPattern: value); while v >= 0x80 { raw.append(UInt8(v & 0x7f | 0x80)); v >>= 7 }; raw.append(UInt8(v)) }
        for d in DETAILS.indices {
            let keys = cells.filter { $0.value == d }.keys.map { Int64($0) & 0xffffffff }.sorted()
            varint(Int64(keys.count))
            var last: Int64 = 0
            for k in keys { varint(k - last); last = k }
        }
        return Data(Gzip.compress(raw)).base64EncodedString()
    }
    static func decode(_ text: String) -> [Int: Int]? {
        guard let data = Data(base64Encoded: text), let bytes = Gzip.decompress([UInt8](data)) else { return nil }
        var at = 0
        func varint() -> Int64? {
            var shift = 0, v: UInt64 = 0
            while at < bytes.count {
                let b = bytes[at]; at += 1
                v |= UInt64(b & 0x7f) << UInt64(shift)
                if b < 0x80 { return Int64(bitPattern: v) }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }
        guard !bytes.isEmpty, bytes[0] == 1 || bytes[0] == 2 else { return nil }
        at = 1
        var out: [Int: Int] = [:]
        for d in bytes[0] == 1 ? VERSION_1 : Array(DETAILS.indices) {
            guard let n = varint(), n >= 0, n <= Int64(MAX_CELLS) else { return nil }
            var k: Int64 = 0
            for _ in 0..<Int(n) { guard let step = varint() else { return nil }; k += step; out[Int(k & 0xffffffff)] = d }
        }
        return out
    }
}

/// How detailed the imagery stored on this device is at each place (CacheCoverage.kt),
/// from the disk cache's tiles and saved regions: red (nothing or coarse) through
/// orange and yellow to green (detailed).
final class CacheCoverage {
    /// Texels per side: the renderer's COVERAGE_SIZE.
    static let SIZE = 1024
    private static let STEP = 4
    static let MAX_ZOOM = 19
    /// Zooms at or below this count as "not detailed" (red); [DETAILED] and finer are
    /// green; a continuous hue spectrum in between.
    static let COARSE = 10
    static let DETAILED = 17
    private var tiles = [Set<Int64>](repeating: [], count: MAX_ZOOM + 1)
    private var regions: [([Double], Int)] = []
    private var painted: [Int: Int] = [:]
    private(set) var count = 0
    init() {}
    /// Records a cached imagery tile URL (LINZ aerial / NZ Topo or Esri imagery).
    @discardableResult func addUrl(_ url: String) -> Bool {
        guard let (z, x, y) = CacheCoverage.parse(url), z >= 0 && z <= CacheCoverage.MAX_ZOOM else { return false }
        addTile(z, x, y); return true
    }
    func addTile(_ z: Int, _ x: Int, _ y: Int) {
        if z >= 0 && z <= CacheCoverage.MAX_ZOOM && tiles[z].insert(Int64(x) << 32 | (Int64(y) & 0xffffffff)).inserted { count += 1 }
    }
    /// A saved region: everything inside it is stored down to [zoom].
    func addRegion(_ b: GeoBounds, _ zoom: Int) {
        regions.append(([(b.west + 180) / 360, CameraMath.mercatorY(b.north), (b.east + 180) / 360, CameraMath.mercatorY(b.south)], zoom))
    }
    /// A saved painted area: each cell is stored down to its detail zoom.
    func addCells(_ cells: [Int: Int]) { for (k, d) in cells { let z = PaintedArea.DETAILS[d]; if z > (painted[k] ?? -1) { painted[k] = z } } }
    /// Finest stored imagery zoom at a Mercator point, or -1 if none.
    func level(_ mx: Double, _ my: Double) -> Int {
        var best = -1
        if !painted.isEmpty {
            let n = Double(PaintedArea.GRID), x = Int(floor(mx * n)), y = Int(floor(my * n))
            if x >= 0 && x < PaintedArea.GRID && y >= 0 && y < PaintedArea.GRID, let z = painted[PaintedArea.key(x, y)] { best = z }
        }
        for (b, z) in regions where mx >= b[0] && mx <= b[2] && my >= b[1] && my <= b[3] { best = max(best, z) }
        var z = CacheCoverage.MAX_ZOOM
        while z >= best + 1 {
            if !tiles[z].isEmpty {
                let n = Double(1 << z), key = Int64(floor(mx * n)) << 32 | (Int64(floor(my * n)) & 0xffffffff)
                if tiles[z].contains(key) { return z }
            }
            z -= 1
        }
        return best
    }
    /// SIZE × SIZE straight-alpha RGBA over the square Mercator area centred on
    /// (cx, cy) with half-width [half]; row 0 is the north edge.
    func grid(_ cx: Double, _ cy: Double, _ half: Double) -> [UInt8] {
        let n = CacheCoverage.SIZE
        var out = [UInt8](repeating: 0, count: n * n * 4)
        // Looked up once per STEP × STEP block (as fine as the grid was), copied to each texel.
        let step = CacheCoverage.STEP, blocks = n / step
        for br in 0..<blocks {
            let my = cy - half + (Double(br) + 0.5) / Double(blocks) * 2 * half
            for bc in 0..<blocks {
                let mx = cx - half + (Double(bc) + 0.5) / Double(blocks) * 2 * half
                let c = CacheCoverage.color(level(mx, my))
                for row in br * step..<(br + 1) * step { for col in bc * step..<(bc + 1) * step {
                    let i = (row * n + col) * 4
                    out[i] = UInt8(c >> 16 & 255); out[i + 1] = UInt8(c >> 8 & 255); out[i + 2] = UInt8(c & 255); out[i + 3] = UInt8(c >> 24)
                } }
            }
        }
        return out
    }
    private static let linz = try! NSRegularExpression(pattern: "/v1/tiles/(?:aerial|topo-raster|nz-topo50-new-zealand-mainland-gridless|nz-topo250-new-zealand-mainland-gridless)/WebMercatorQuad/(\\d+)/(\\d+)/(\\d+)\\.")
    private static let esri = try! NSRegularExpression(pattern: "/World_Imagery/MapServer/tile/(\\d+)/(\\d+)/(\\d+)")
    static func parse(_ url: String) -> (Int, Int, Int)? {
        let ns = url as NSString
        func groups(_ r: NSRegularExpression) -> [Int]? {
            guard let m = r.firstMatch(in: url, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return (1...3).compactMap { Int(ns.substring(with: m.range(at: $0))) }
        }
        if let g = groups(linz), g.count == 3 { return (g[0], g[1], g[2]) }
        if let g = groups(esri), g.count == 3 { return (g[0], g[2], g[1]) }
        return nil
    }
    /// ARGB for a stored zoom: hue 0 (red) at COARSE or nothing, 120 (green) at DETAILED.
    static func color(_ level: Int) -> UInt32 {
        let t = level < 0 ? 0.0 : (Double(level - COARSE) / Double(DETAILED - COARSE)).coerceIn(0.0, 1.0)
        let hue = 120 * t, s = 0.85, v = 0.92
        let c = v * s, x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1)), m = v - c
        let (r, g, b) = hue < 60 ? (c, x, 0.0) : (x, c, 0.0)
        let alpha = level < 0 ? 0.55 : 0.5
        func q(_ v: Double) -> UInt32 { UInt32(jroundInt(v * 255)) }
        return q(alpha) << 24 | q(r + m) << 16 | q(g + m) << 8 | q(b + m)
    }
}

/// A Te Araroa offline download (TeAraroaOffline.kt): the map along chosen sections, as
/// a painted region. A band [DETAIL_HALF_METERS] either side of each section's line
/// (and the bypasses beside them) at the chosen detail, and a wider band
/// [OVERVIEW_HALF_METERS] at overview detail around it.
enum TeAraroaOffline {
    /// The details offered along the trail: without Maximum, at which one long leg is over 100,000 tiles.
    static let CHOICES = PaintedArea.CHOICES.filter { PaintedArea.DETAILS[$0] <= 17 }
    static let DETAIL_HALF_METERS = 1_000.0
    static let OVERVIEW_HALF_METERS = 4_000.0
    /// The sections chosen and the bypasses (alternatives) alongside them.
    static func withBypasses(_ d: TeAraroa, _ sections: [TeAraroa.Section]) -> [TeAraroa.Section] {
        let mains = sections.filter { !$0.alternative }
        let beside = d.options.filter { o in mains.contains { s in min(o.to, s.to) - max(o.from, s.from) > 0.3 } }
        var seen = Set<String>()
        return (sections + beside).filter { seen.insert($0.slug).inserted }
    }
    /// Cells to download: overview band first, the detail band over it.
    static func cells(_ d: TeAraroa, _ sections: [TeAraroa.Section], _ detail: Int) -> [Int: Int] {
        let area = PaintedArea()
        let lines = sections.flatMap { d.lines($0) }.filter { $0.count >= 2 }
        for l in lines { area.corridor(l, OVERVIEW_HALF_METERS, 0) }
        for l in lines { area.corridor(l, DETAIL_HALF_METERS, detail.coerceIn(1, PaintedArea.DETAILS.count - 1)) }
        return area.snapshot()
    }
    /// Walking order [from] a section: it and the next [count]-1 main sections.
    static func following(_ d: TeAraroa, _ from: TeAraroa.Section, _ count: Int, _ nobo: Bool) -> [TeAraroa.Section] {
        let order = d.walking(d.mains.sortedBy { $0.from }, nobo)
        guard let start = order.firstIndex(where: { $0.slug == from.slug }) else { return [from] }
        return Array(order[start..<min(order.count, start + count)])
    }
    static func island(_ d: TeAraroa, _ island: String) -> [TeAraroa.Section] {
        d.mains.filter { $0.island.lowercased() == island.lowercased() }.sortedBy { $0.from }
    }
    /// A stretch of the trail between food stops (TeAraroa.carries), southbound km [start]
    /// to [end]; carries of a day or two are joined with the next, so each is a worthwhile
    /// download. Never crosses from one island to the other.
    final class Leg {
        let from: String, to: String, start: Double, end: Double, days: (Double, Double), island: String, sections: [TeAraroa.Section]
        init(_ from: String, _ to: String, _ start: Double, _ end: Double, _ days: (Double, Double), _ island: String, _ sections: [TeAraroa.Section]) {
            self.from = from; self.to = to; self.start = start; self.end = end; self.days = days; self.island = island; self.sections = sections
        }
        var length: Double { end - start }
        var key: String { "\(island):\(Int(start))-\(Int(end))" }
    }
    /// Carries of at most this many days (the longer estimate) join the next.
    static let SHORT_LEG_DAYS = 2.0
    /// The trail as legs between food stops, southbound, from Cape Reinga to Bluff.
    static func legs(_ d: TeAraroa) -> [Leg] {
        // The islands' own ends too (the North Island's at Wellington, the South Island's from
        // Ship Cove): no leg crosses Cook Strait, and none spans the ferry.
        let niEnd = d.mains.filter { $0.island.lowercased() == "ni" }.map { $0.to }.max()
        let siStart = d.mains.filter { $0.island.lowercased() == "si" }.map { $0.from }.min()
        var ends: [(Double, String)] = [(0.0, "Cape Reinga")]
        func add(_ km: Double, _ name: String) { if km - ends.last!.0 >= 0.5 && d.total - km >= 0.5 { ends.append((km, name)) } }
        for s in d.stops.filter({ $0.onTrail }).sortedBy({ $0.km }) {
            if let ni = niEnd, let si = siStart {
                if s.km > ni - 0.5 && ends.last!.0 < ni - 0.5 { add(ni, "Wellington"); add(si, "Ship Cove") }
                if s.km > ni - 0.5 && s.km < si + 0.5 { continue }
            }
            add(s.km, s.name)
        }
        ends.append((d.total, "Bluff"))
        func island(_ a: Double, _ b: Double) -> String {
            let m = (a + b) / 2
            let s = d.mains.first { m >= $0.from && m <= $0.to } ?? d.mains.min { min(abs($0.from - m), abs($0.to - m)) < min(abs($1.from - m), abs($1.to - m)) }
            return s?.island.uppercased() ?? "NI"
        }
        func leg(_ a: (Double, String), _ b: (Double, String), _ isl: String) -> Leg {
            Leg(a.1, b.1, a.0, b.0, d.days(a.0, b.0), isl, d.mains.filter { min(b.0, $0.to) - max(a.0, $0.from) > 0.3 }.sortedBy { $0.from })
        }
        var out: [Leg] = []
        var start = ends[0], startIsland = island(ends[0].0, ends[1].0)
        for i in 1..<ends.count {
            let end = ends[i], next: (Double, String)? = i + 1 < ends.count ? ends[i + 1] : nil
            if let ni = niEnd, let si = siStart, start.0 >= ni - 0.5 && end.0 <= si + 0.5 && si - ni > 0.5 {
                start = end; if let n = next { startIsland = island(end.0, n.0) }; continue
            }
            let current = leg(start, end, startIsland)
            let nextIsland = next.map { island(end.0, $0.0) }
            // Long enough, the last one, or the next stretch is on the other island: a leg ends here.
            if current.days.1 > SHORT_LEG_DAYS || next == nil || nextIsland != startIsland {
                out.append(current); start = end; if let n = nextIsland { startIsland = n }
            }
        }
        // A short last stretch of an island joins the one before it.
        var merged: [Leg] = []
        for l in out {
            if let prev = merged.last, prev.island == l.island && l.days.1 <= SHORT_LEG_DAYS { merged[merged.count - 1] = leg((prev.start, prev.from), (l.end, l.to), prev.island) }
            else { merged.append(l) }
        }
        // The South Island's trail starts at Ship Cove (its km follow straight on from Wellington's).
        if let first = merged.firstIndex(where: { $0.island == "SI" }), merged[first].from != "Ship Cove" {
            let l = merged[first]; merged[first] = Leg("Ship Cove", l.to, l.start, l.end, l.days, l.island, l.sections)
        }
        return merged
    }
    /// The trail line along [leg] (the parts of its sections between its ends).
    static func legLine(_ d: TeAraroa, _ leg: Leg) -> [Coordinate] {
        var out: [Coordinate] = []
        for s in leg.sections {
            let line = d.line(s); if line.count < 2 || s.to <= s.from { continue }
            let f0 = ((max(leg.start, s.from) - s.from) / (s.to - s.from)).coerceIn(0.0, 1.0), f1 = ((min(leg.end, s.to) - s.from) / (s.to - s.from)).coerceIn(0.0, 1.0)
            if f1 > f0 { out += slice(line, f0, f1) }
        }
        return out
    }
    /// The part of [line] from fraction [f0] to [f1] of its length.
    static func slice(_ line: [Coordinate], _ f0: Double, _ f1: Double) -> [Coordinate] {
        var cum = [Double](repeating: 0, count: line.count)
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], k = cos((a.latitude + b.latitude) / 2 * .pi / 180)
            cum[i] = cum[i - 1] + hypot((b.longitude - a.longitude) * k, b.latitude - a.latitude)
        }
        let total = cum.last!; if total <= 0 { return line }
        func at(_ t: Double) -> Coordinate {
            let target = t * total; var i = 1
            while i < line.count - 1 && cum[i] < target { i += 1 }
            let span = cum[i] - cum[i - 1], f = span > 0 ? (target - cum[i - 1]) / span : 0, a = line[i - 1], b = line[i]
            return Coordinate(a.longitude + (b.longitude - a.longitude) * f, a.latitude + (b.latitude - a.latitude) * f)
        }
        let inner = line.indices.filter { cum[$0] > f0 * total && cum[$0] < f1 * total }.map { line[$0] }
        return [at(f0)] + inner + [at(f1)]
    }
    /// The bypasses (options) beside [legs].
    static func legBypasses(_ d: TeAraroa, _ legs: [Leg]) -> [TeAraroa.Section] {
        d.options.filter { o in legs.contains { l in min(o.to, l.end) - max(o.from, l.start) > 0.3 } }
    }
    /// Cells to download along [legs]: overview band first, the detail band over it.
    static func legCells(_ d: TeAraroa, _ legs: [Leg], _ detail: Int) -> [Int: Int] {
        let area = PaintedArea()
        let lines = legs.map { legLine(d, $0) }.filter { $0.count >= 2 } + legBypasses(d, legs).flatMap { d.lines($0) }.filter { $0.count >= 2 }
        for l in lines { area.corridor(l, OVERVIEW_HALF_METERS, 0) }
        for l in lines { area.corridor(l, DETAIL_HALF_METERS, detail.coerceIn(1, PaintedArea.DETAILS.count - 1)) }
        return area.snapshot()
    }
    static func legTiles(_ d: TeAraroa, _ legs: [Leg], _ detail: Int) -> Int { PaintedArea.tilesOf(legCells(d, legs, detail)).count }
    /// [legs] (in order) split into consecutive parts that each fit one download.
    static func legParts(_ d: TeAraroa, _ legs: [Leg], _ detail: Int, _ limit: Int) -> [[Leg]] {
        if legs.isEmpty { return [] }
        if legTiles(d, legs, detail) <= limit { return [legs] }
        var out: [[Leg]] = [], group: [Leg] = []
        for l in legs {
            let trial = group + [l]
            if !group.isEmpty && legTiles(d, trial, detail) > limit { out.append(group); group = [l] } else { group = trial }
        }
        if !group.isEmpty { out.append(group) }
        return out
    }
}

/// The offline region frame's page shapes (RegionFrame.kt's companion).
enum PageFrame {
    /// Paper sizes in millimetres, as the Capacitor app (in order).
    static let PAPER: [(String, (Double, Double))] = [("A5", (148.0, 210.0)), ("A4", (210.0, 297.0)), ("A3", (297.0, 420.0)), ("Letter", (215.9, 279.4)), ("Legal", (215.9, 355.6))]
    static func paper(_ size: String) -> (Double, Double) { PAPER.first { $0.0 == size }?.1 ?? (210.0, 297.0) }
    /// The page's shape (the PDF map fills the page), 84% of the available space.
    /// Fractions [left, top, right, bottom].
    static func pageFrame(_ size: String, _ landscape: Bool, _ width: Double, _ height: Double) -> [Double] {
        let p = paper(size)
        var w = p.0 * 72 / 25.4, h = p.1 * 72 / 25.4
        if landscape { swap(&w, &h) }
        let ratio = w / h, frameW = min(width * 0.84, height * 0.84 * ratio), frameH = frameW / ratio
        return [0.5 - frameW / width / 2, 0.5 - frameH / height / 2, 0.5 + frameW / width / 2, 0.5 + frameH / height / 2]
    }
}
