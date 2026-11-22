import UIKit

/// The main screen (MainActivity): the map and its controls.
final class MapViewController: UIViewController {
    /// The bundled data: Android's assets folder, copied into the app as "assets".
    static let assets = FolderAssets(Bundle.main.bundleURL.appendingPathComponent("assets"))
    private let terrain = TerrainView(MapViewController.assets)
    override func loadView() {
        view = terrain
        terrain.accessibilityIdentifier = "map"
    }
    override var prefersStatusBarHidden: Bool { false }
}
