import Foundation

/// The card's map, drawn by the app (CardMapImage) and shown by the card: a file in the folder
/// the two share (their App Group). Nil where there is none: the card then shows its graph.
enum CardFiles {
    static let group = "group.nz.razorbackmaps.app"
    static let folder: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("card", isDirectory: true)
    static func map(_ name: String) -> URL? { folder?.appendingPathComponent(name) }
    /// The figures beside the Lock Screen's map, and the card's height (iOS allows 160 points).
    static let figures = 128.0, height = 160.0
}
