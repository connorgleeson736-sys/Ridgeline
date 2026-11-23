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
    static func plan(_ b: GeoBounds, _ mapWidthPt: Double, _ maxZoom: Int, dpi: Double = DPI, maxTiles: Int = 480, maxPixels: Int = 12_000_000) throws -> Plan {
        let x0 = (b.west + 180) / 360, x1 = (b.east + 180) / 360, y0 = CameraMath.mercatorY(b.north), y1 = CameraMath.mercatorY(b.south)
        guard x1 > x0 && y1 > y0 else { throw Failure(description: "Choose an area on the map.") }
        let aspect = (y1 - y0) / (x1 - x0), wanted = mapWidthPt / 72 * dpi
        func count(_ z: Int) -> Int { let n = Double(1 << z); return (Int(floor(x1 * n)) - Int(floor(x0 * n)) + 1) * (Int(floor(y1 * n)) - Int(floor(y0 * n)) + 1) }
        var z = Int(ceil(log2(wanted / ((x1 - x0) * 256)))).coerceIn(0, maxZoom)
        while z > 0 && count(z) > maxTiles { z -= 1 }
        var width = min(wanted, (x1 - x0) * 256 * Double(1 << z))
        if width * width * aspect > Double(maxPixels) { width = (Double(maxPixels) / aspect).squareRoot() }
        let w = max(1, jroundInt(width)), h = max(1, jroundInt(width * aspect))
        let n = 1 << z
        var tiles: [TileId] = []
        let ty0 = Int(floor(y0 * Double(n))), ty1 = min(Int(floor(y1 * Double(n))), n - 1)
        let tx0 = Int(floor(x0 * Double(n))), tx1 = min(Int(floor(x1 * Double(n))), n - 1)
        if ty0 <= ty1 && tx0 <= tx1 { for y in ty0...ty1 { for x in tx0...tx1 { tiles.append(TileId(z, x, y)) } } }
        return Plan(zoom: z, width: w, height: h, tiles: tiles, x0: x0, y0: y0, x1: x1, y1: y1)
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
