import Foundation

/// NZ Topo is LINZ's two printed maps: Topo250 (1:250,000) and Topo50 (1:50,000)
/// (TopoLayers.kt). LINZ's combined topo-raster switches at its zoom-13 tiles; each
/// map is also served on its own at every zoom, so the map zoom where Topo50 takes
/// over can be chosen (MapSettings.State.topoSwitch).
enum TopoLayers {
    static let TOPO50 = "nz-topo50-new-zealand-mainland-gridless"
    static let TOPO250 = "nz-topo250-new-zealand-mainland-gridless"
    /// LINZ's combined map: what regions saved before the choice hold.
    static let COMBINED = "topo-raster"
    /// LINZ's own switch: Topo50 from its zoom-13 tiles.
    static let LINZ_FIRST_TOPO50 = 13
    static let MIN_SWITCH: Float = 8
    static let MAX_SWITCH: Float = 15
    /// The tile zoom the app asks for at map zoom [zoom]: one map pixel per screen
    /// pixel (256-pixel tiles at [density]), as TileLoader plans NZ Topo.
    private static func tileZoom(_ zoom: Double, _ density: Double) -> Double { zoom + 1 + log2(max(density, 1.0)) }
    /// Kotlin's Math.round (floor of x + 0.5).
    private static func round(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
    /// The map zoom where LINZ's own switch falls on this screen (one decimal).
    static func defaultSwitch(_ density: Double) -> Float { Float(round((Double(LINZ_FIRST_TOPO50) - 0.5 - 1 - log2(max(density, 1.0))) * 10)) / 10 }
    /// First tile zoom drawn from Topo50 for a chosen switch (NaN: LINZ's own).
    static func firstTopo50(_ switchZoom: Float, _ density: Double) -> Int {
        !switchZoom.isFinite ? LINZ_FIRST_TOPO50 : round(tileZoom(Double(switchZoom), density))
    }
    /// The LINZ tile set for a Topo tile at zoom [z]. [low50]: the view is at Topo50's zooms,
    /// so its coarser tiles (distant ground when tilted, the backdrop shown while new ground
    /// loads) are Topo50 too, never a patch of Topo250.
    static func layer(_ z: Int, _ switchZoom: Float, _ density: Double, low50: Bool = false) -> String { low50 || z >= firstTopo50(switchZoom, density) ? TOPO50 : TOPO250 }
}
