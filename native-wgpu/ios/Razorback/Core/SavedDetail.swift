import Foundation

/// How deep the saved regions go at each place, from their metadata alone (no database
/// reads): a wanted tile finer than that is drawn from its saved ancestor at once, instead of
/// the coarse backdrop while its network request fails (seconds with a weak signal, up to
/// the request timeout). Regions hold imagery to their detail zoom (NZ Topo to 17) and,
/// with a photo map, the elevation under every tile (TileLoader.downloadRegion).
/// (SavedDetail.kt)
struct SavedDetail {
    enum Kind { case aerial, topo, elevation }
    /// One region: its box (Mercator 0..1: west, north, east, south) or painted cells, and
    /// the finest zoom it keeps of each kind.
    struct Area { let box: [Double]?; let cells: [Int: Int]?; let zooms: [Kind: Int] }
    let areas: [Area]
    static let none = SavedDetail(areas: [])
    var isEmpty: Bool { areas.isEmpty }
    /// The finest zoom of [kind] saved over the tile's centre, or -1. A geometry tile at
    /// zoom z reads elevation at z - 1 (DemSampling.terrainSourceZoom), so elevation saved
    /// to zoom d holds terrain tiles to d + 1.
    func finest(_ z: Int, _ x: Int, _ y: Int, _ kind: Kind) -> Int {
        let n = Double(1 << z), mx = (Double(x) + 0.5) / n, my = (Double(y) + 0.5) / n
        var best = -1
        for a in areas {
            guard let zoom = a.zooms[kind], zoom > best else { continue }
            var d = -1
            if let cells = a.cells {
                let g = Double(PaintedArea.GRID)
                if let c = cells[PaintedArea.key(Int(floor(mx * g)), Int(floor(my * g)))] {
                    d = min(zoom, PaintedArea.DETAILS[c] + (kind == .elevation ? 1 : 0))
                }
            } else if let b = a.box, mx >= b[0], mx <= b[2], my >= b[1], my <= b[3] { d = zoom }
            best = max(best, d)
        }
        return best
    }
    /// The saved ancestor to draw in place of tile [z]/[x]/[y] of [kind], or nil when the
    /// tile itself is saved or nothing is saved there.
    func standIn(_ z: Int, _ x: Int, _ y: Int, _ kind: Kind) -> TileId? {
        let d = finest(z, x, y, kind)
        if d < 0 || d >= z { return nil }
        let s = z - d
        return TileId(d, x >> s, y >> s)
    }
    /// One saved region as the download keeps it: [bases] its maps' names (MapSettings.Base),
    /// [topo] NZ Topo with a photo map (nil: as [overlays], older regions).
    static func area(bounds: GeoBounds, zoom: Int, bases: [String], overlays: Bool, topo: Bool?, cells: String?) -> Area? {
        let set = Set(bases)
        let photo = set.contains { $0 != "TOPO" }
        var zooms: [Kind: Int] = [:]
        // Esri's satellite map left the apps: those regions' photos are not the aerial map's.
        if set.contains("LINZ") { zooms[.aerial] = zoom }
        if set.contains("TOPO") || photo && (topo ?? overlays) { zooms[.topo] = min(zoom, TOPO_MAX_ZOOM) }
        if photo { zooms[.elevation] = min(zoom, PaintedArea.ELEVATION_ZOOM) + 1 }
        if zooms.isEmpty { return nil }
        if let c = cells, let decoded = PaintedArea.decode(c) { return Area(box: nil, cells: decoded, zooms: zooms) }
        func my(_ lat: Double) -> Double { (1 - asinh(tan(lat * .pi / 180)) / .pi) / 2 }
        return Area(box: [(bounds.west + 180) / 360, my(bounds.north), (bounds.east + 180) / 360, my(bounds.south)], cells: nil, zooms: zooms)
    }
}
