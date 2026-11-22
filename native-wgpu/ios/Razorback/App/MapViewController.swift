import UIKit

/// The main screen (MainActivity): the map and its controls.
final class MapViewController: UIViewController {
    private let terrain = TerrainView()
    override func loadView() {
        view = terrain
        terrain.accessibilityIdentifier = "map"
    }
    override var prefersStatusBarHidden: Bool { false }
}
