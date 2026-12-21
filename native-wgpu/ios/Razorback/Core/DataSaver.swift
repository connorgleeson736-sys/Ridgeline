import Foundation

/// Saving mobile data (DataSaver.kt): what is held back on mobile data or a phone's hotspot.
/// The map in view keeps its full detail.
enum DataSaver {
    /// A download with at least this much to fetch asks before it uses mobile data (MB).
    static let ASK_MIB = 25.0
    /// The answer to "download now, or wait for Wi-Fi?".
    enum Choice { case now, wifi }
    /// [on]: the app's switch; [system]: the phone's own Low Data Mode, on any network.
    static func saving(on: Bool, system: Bool, metered: Bool) -> Bool { system || on && metered }
    /// Whether a download with [leftMib] to go waits: until it is answered, or for Wi-Fi.
    static func holds(metered: Bool, choice: Choice?, leftMib: Double) -> Bool {
        if !metered { return false }
        switch choice {
        case .now?: return false
        case .wifi?: return true
        case nil: return leftMib >= ASK_MIB
        }
    }
    /// Map tiles only: the weather, avalanche danger and DOC's pages are always asked for anew.
    static func tile(_ url: String) -> Bool { TILES.contains { url.hasPrefix($0) } }
    private static let TILES = ["https://basemaps.linz.govt.nz/v1/tiles/", "https://services.arcgisonline.com/", "https://ibasemaps-api.arcgis.com/"]
}
