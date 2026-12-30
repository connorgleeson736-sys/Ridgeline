import Foundation

/// A print-resolution map for PDFs (PrintMap.kt's plan), stitched from the map's own
/// tiles (NZ Topo, LINZ aerial or satellite) instead of a screen capture.
enum PrintPlan {
    static let DPI = 200.0
    struct Plan { let zoom: Int; let width: Int; let height: Int; let tiles: [TileId]; let x0: Double; let y0: Double; let x1: Double; let y1: Double }
    struct Failure: Error, CustomStringConvertible { let description: String }
    /// Pixels for a map [mapWidthPt] points wide at [dpi], and the tile zoom whose 256 px
    /// tiles reach that resolution (at most [maxZoom] and [maxTiles] tiles). Never finer
    /// than the tiles themselves.
    /// [native]: the map at its tiles' own size (no resizing, so lines stay crisp: [dpi] or more).
    static func plan(_ b: GeoBounds, _ mapWidthPt: Double, _ maxZoom: Int, dpi: Double = DPI, maxTiles: Int = 480, maxPixels: Int = 12_000_000, native: Bool = false) throws -> Plan {
        let x0 = (b.west + 180) / 360, x1 = (b.east + 180) / 360, y0 = CameraMath.mercatorY(b.north), y1 = CameraMath.mercatorY(b.south)
        guard x1 > x0 && y1 > y0 else { throw Failure(description: "Choose an area on the map.") }
        let aspect = (y1 - y0) / (x1 - x0), wanted = mapWidthPt / 72 * dpi
        func count(_ z: Int) -> Int { let n = Double(1 << z); return (Int(floor(x1 * n)) - Int(floor(x0 * n)) + 1) * (Int(floor(y1 * n)) - Int(floor(y0 * n)) + 1) }
        var z = Int(ceil(log2(wanted / ((x1 - x0) * 256)))).coerceIn(0, maxZoom)
        while z > 0 && count(z) > maxTiles { z -= 1 }
        var width = native ? (x1 - x0) * 256 * Double(1 << z) : min(wanted, (x1 - x0) * 256 * Double(1 << z))
        if width * width * aspect > Double(maxPixels) { width = (Double(maxPixels) / aspect).squareRoot() }
        let w = max(1, jroundInt(width)), h = max(1, jroundInt(width * aspect))
        let n = 1 << z
        var tiles: [TileId] = []
        let ty0 = Int(floor(y0 * Double(n))), ty1 = min(Int(floor(y1 * Double(n))), n - 1)
        let tx0 = Int(floor(x0 * Double(n))), tx1 = min(Int(floor(x1 * Double(n))), n - 1)
        if ty0 <= ty1 && tx0 <= tx1 { for y in ty0...ty1 { for x in tx0...tx1 { tiles.append(TileId(z, x, y)) } } }
        return Plan(zoom: z, width: w, height: h, tiles: tiles, x0: x0, y0: y0, x1: x1, y1: y1)
    }
    /// Saved PDFs: 400 dpi, so the map stays sharp when zoomed in on (never finer than the tiles).
    static let PDF_DPI = 400.0
    /// Tiles per side of one rendered piece of a PDF map (about 2048 px).
    static let CHUNK_TILES = 8
    /// Pixels each piece reaches over its right and bottom neighbours, so no seam shows between them.
    static let OVERLAP = 2
    /// A piece of a plan's map: pixels [left, right) × [top, bottom) and the tiles under them.
    struct Chunk { let left: Int; let top: Int; let right: Int; let bottom: Int; let tiles: [TileId]
        var width: Int { right - left }; var height: Int { bottom - top } }
    /// [plan]'s map in tile-aligned pieces of at most [per]² tiles (plus OVERLAP pixels), so
    /// a very large map is drawn and stored a piece at a time (PrintMap.chunks).
    static func chunks(_ plan: Plan, per: Int = CHUNK_TILES) -> [Chunk] {
        guard let first = plan.tiles.first else { return [] }
        let n = Double(1 << plan.zoom)
        var tx0 = first.x, tx1 = first.x, ty0 = first.y, ty1 = first.y
        for t in plan.tiles { tx0 = min(tx0, t.x); tx1 = max(tx1, t.x); ty0 = min(ty0, t.y); ty1 = max(ty1, t.y) }
        func px(_ x: Int) -> Int { jroundInt((Double(x) / n - plan.x0) / (plan.x1 - plan.x0) * Double(plan.width)).coerceIn(0, plan.width) }
        func py(_ y: Int) -> Int { jroundInt((Double(y) / n - plan.y0) / (plan.y1 - plan.y0) * Double(plan.height)).coerceIn(0, plan.height) }
        func tileX(_ p: Double) -> Int { Int(floor((plan.x0 + p / Double(plan.width) * (plan.x1 - plan.x0)) * n)) }
        func tileY(_ p: Double) -> Int { Int(floor((plan.y0 + p / Double(plan.height) * (plan.y1 - plan.y0)) * n)) }
        var out: [Chunk] = []
        for cy in stride(from: ty0, through: ty1, by: per) {
            for cx in stride(from: tx0, through: tx1, by: per) {
                let left = cx == tx0 ? 0 : px(cx), top = cy == ty0 ? 0 : py(cy)
                let right = min(plan.width, (cx + per > tx1 ? plan.width : px(cx + per)) + OVERLAP)
                let bottom = min(plan.height, (cy + per > ty1 ? plan.height : py(cy + per)) + OVERLAP)
                if right <= left || bottom <= top { continue }
                let xs = tileX(Double(left))...tileX(Double(right) - 1e-6), ys = tileY(Double(top))...tileY(Double(bottom) - 1e-6)
                out.append(Chunk(left: left, top: top, right: right, bottom: bottom, tiles: plan.tiles.filter { xs.contains($0.x) && ys.contains($0.y) }))
            }
        }
        return out
    }
    /// Page size in points for a paper name, portrait or landscape.
    static func pageSize(_ paper: String, _ landscape: Bool) -> (Int, Int) {
        let p = PageFrame.paper(paper)
        let w = jroundInt(p.0 * 72 / 25.4), h = jroundInt(p.1 * 72 / 25.4)
        return landscape ? (h, w) : (w, h)
    }
    /// A 1, 2 or 5 × 10ⁿ distance (km) that fits in [maxKm].
    static func scaleKm(_ maxKm: Double) -> Double {
        if maxKm <= 0 || !maxKm.isFinite { return 0 }
        let p = pow(10.0, floor(log10(maxKm))), d = maxKm / p
        return p * (d >= 5 ? 5 : d >= 2 ? 2 : 1)
    }
    static func attribution(_ base: MapSettings.Base) -> String { base == .SATELLITE ? "Esri World Imagery" : "LINZ · CC BY 4.0" }
    /// The framed area as printed: centre (Mercator), width and height (Mercator units
    /// along the frame), bearing (degrees, as the map was turned) and width in metres.
    struct Frame { let cx: Double; let cy: Double; let width: Double; let height: Double; let bearing: Double; let widthMeters: Double }
}
