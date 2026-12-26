import Foundation

/// The maps a painted area saves (the Paint tab's Maps row; PaintMaps.kt): LINZ aerial,
/// NZ Topo or both, always in that order. LINZ stands for the photo map.
enum PaintMaps {
    typealias Base = MapSettings.Base
    static let ALL: [Base] = [.LINZ, .TOPO]
    /// Until the user picks: the map on show. Over the photos NZ Topo is saved too, unless it was last unticked.
    static func following(_ shown: Base, _ topoToo: Bool) -> [Base] { shown == .TOPO ? [.TOPO] : topoToo ? ALL : [.LINZ] }
    /// Those a saved region holds: its [basemap], and NZ Topo with it.
    static func of(_ basemap: Base, _ topo: Bool) -> [Base] { following(basemap, topo) }
    /// The map to show once [maps] are picked in place of [before]: a newly ticked aerial shows
    /// (unticking everything but NZ Topo had hidden it), else the map on show if it is one of them.
    static func show(_ now: Base, _ before: [Base], _ maps: [Base]) -> Base {
        if now == .TOPO && maps.contains(.LINZ) && !before.contains(.LINZ) { return .LINZ }
        return maps.contains(photo(now)) ? now : maps[0]
    }
    /// [maps] with the map on show, which is always saved.
    static func with(_ maps: [Base], _ shown: Base) -> [Base] { ALL.filter { maps.contains($0) || $0 == photo(shown) } }
    private static func photo(_ b: Base) -> Base { b == .TOPO ? .TOPO : .LINZ }
    /// Short, for the row beside the Line | Brush switch.
    static func name(_ maps: [Base]) -> String { maps.count > 1 ? "Aerial + Topo" : maps.contains(.TOPO) ? "NZ Topo" : "Aerial" }
    static func encode(_ maps: [Base]) -> String { maps.map { $0.rawValue }.joined(separator: ",") }
    static func decode(_ text: String?) -> [Base]? {
        let names = (text ?? "").components(separatedBy: ",")
        let maps = ALL.filter { names.contains($0.rawValue) }
        return maps.isEmpty ? nil : maps
    }
}
