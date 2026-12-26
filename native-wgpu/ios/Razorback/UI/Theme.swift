import UIKit

/// Layers > Advanced > Theme (MainActivity.dark on Android): 0 automatic (the phone's
/// dark mode), 1 light, 2 dark. The app's colours are dynamic, so it applies at once; the
/// map's sky follows (TerrainView: night in dark mode).
enum Theme {
    private static let preferences = UserDefaults(suiteName: "display") ?? .standard
    static var choice: Int {
        get { preferences.integer(forKey: "theme").coerceIn(0, 2) }
        set { preferences.set(newValue.coerceIn(0, 2), forKey: "theme") }
    }
    static func apply(_ window: UIWindow?) {
        window?.overrideUserInterfaceStyle = choice == 1 ? .light : choice == 2 ? .dark : .unspecified
    }
}
