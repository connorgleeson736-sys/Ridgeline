import UIKit

/// The main screen (MainActivity): the map within the safe area on the app's paper
/// background, with Android's chrome in the same places and sizes: the kea launcher and
/// locate button (top left), 2D/3D switch, compass and layers (top right), status notes
/// (top centre), scale bar (bottom left) and the "i" credits (bottom right).
final class MapViewController: UIViewController {
    /// The bundled data: Android's assets folder, copied into the app as "assets".
    static let assets = FolderAssets(Bundle.main.bundleURL.appendingPathComponent("assets"))
    private let terrain = TerrainView(MapViewController.assets)
    private var layersUi: LayersUi!
    private var location: LocationUi!
    private let scale = MapControls.Scale()
    private var compass: MapControls.Compass!
    private var perspective: MapControls.Perspective!
    private let status = PaddedLabel()
    private var scaleAt = 0.0
    private var settleScale: DispatchWorkItem?

    override func loadView() {
        let root = RootView()
        root.backgroundColor = NativeUi.paper
        view = root
        let mapHost = UIView()
        root.pin(mapHost, top: 0, leading: 0, bottom: 0, trailing: 0, guide: root.safeAreaLayoutGuide)
        mapHost.pin(terrain, top: 0, leading: 0, bottom: 0, trailing: 0)
        terrain.accessibilityIdentifier = "map"
        layersUi = LayersUi(root, terrain)
        root.touchDown = { [weak self] p in self?.layersUi.touchDown(p) }
        location = LocationUi(terrain)

        // Status notes at the top of the map.
        status.text = "Loading map…"; status.font = NativeUi.font(11); status.textColor = NativeUi.ink
        status.backgroundColor = NativeUi.glass; status.layer.cornerRadius = 14; status.clipsToBounds = true
        status.insets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        mapHost.pin(status, top: 62, centerX: true)
        terrain.onStatus = { [weak self] message in self?.status.text = message; self?.status.isHidden = message.isEmpty }

        // Credits: the "i" toggles them.
        let attribution = UITextView()
        attribution.isEditable = false; attribution.isScrollEnabled = false; attribution.backgroundColor = NativeUi.glass
        attribution.layer.cornerRadius = 12; attribution.textContainerInset = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        attribution.attributedText = MapViewController.credits(); attribution.linkTextAttributes = [.foregroundColor: NativeUi.ink, .underlineStyle: NSUnderlineStyle.single.rawValue]
        attribution.isHidden = true
        mapHost.pin(attribution, bottom: 8, trailing: 44)
        attribution.leadingAnchor.constraint(greaterThanOrEqualTo: mapHost.leadingAnchor, constant: 60).isActive = true
        let info = MapControls.iconButton("Show map attribution", MapControls.infoIcon) { attribution.isHidden.toggle() }
        info.backgroundColor = .clear; info.layer.shadowOpacity = 0
        mapHost.pin(info, bottom: 6, trailing: 6, width: 36, height: 36)
        mapHost.pin(scale, bottom: 14, leading: 12, width: 102, height: 20)

        // Kea launcher and locate (top left); 2D/3D, compass and layers (top right).
        let launcher = MapControls.logo(MapViewController.assets) { [weak self] in
            guard let self = self else { return }
            self.layersUi.dismiss()
            Toast.show(self.terrain, "The route planner is coming to the iPhone app next.")
        }
        mapHost.pin(launcher, top: 10, leading: 10, width: 44, height: 44)
        mapHost.pin(location.button, top: 62, leading: 10, width: 44, height: 44)
        let settings = terrain.loader.mapSettings
        perspective = MapControls.Perspective { enabled in
            settings.change { var s = $0; s.threeD = enabled; if enabled && s.base == .TOPO { s.base = s.lastPhoto }; return s }
        }
        perspective.set(settings.state.threeD)
        mapHost.pin(perspective, top: 10, trailing: 54, height: 34)
        compass = MapControls.Compass { [weak self] in self?.terrain.northUp() }
        mapHost.pin(compass, top: 10, trailing: 10, width: 34, height: 34)
        let layersButton = MapControls.iconButton("Map layers", size: 20, MapControls.layersIcon) { [weak self] in self?.layersUi.show() }
        mapHost.pin(layersButton, top: 52, trailing: 10, width: 34, height: 34)

        terrain.onStyle = { [weak self] after in self?.perspective.set(after.threeD) }
        terrain.onCamera = { [weak self] in self?.updateChrome() }
        updateChrome()
    }
    /// The compass follows the bearing; the scale bar updates at most 4 times a second
    /// while moving, plus once when the camera settles.
    private func updateChrome() {
        compass.bearing = terrain.pose.bearing
        let now = CACurrentMediaTime()
        settleScale?.cancel()
        if !terrain.gestures.active || now - scaleAt >= 0.25 { scaleAt = now; scale.update(terrain.pose) }
        let settle = DispatchWorkItem { [weak self] in guard let self = self else { return }; self.scaleAt = CACurrentMediaTime(); self.scale.update(self.terrain.pose) }
        settleScale = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: settle)
    }
    private static func credits() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let font = NativeUi.font(10)
        func add(_ text: String, _ url: String? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NativeUi.ink]
            if let u = url { a[.link] = URL(string: u) }
            out.append(NSAttributedString(string: text, attributes: a))
        }
        add("LINZ imagery, elevation & topography · CC BY 4.0 & contributors", "https://www.linz.govt.nz/data/linz-data/linz-basemaps/data-attribution"); add("\nImagery gaps: ")
        add("Esri World Imagery & contributors", "https://www.arcgis.com/home/item.html?id=10df2279f9684e4a9f6a7f08febac2a9"); add("\nHunting areas, tracks & huts: ")
        add("Department of Conservation · CC BY 4.0", "https://www.doc.govt.nz/about-us/our-policies-and-profile/copyright/")
        return out
    }
    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .default }
}

/// The screen's root: reports every touch-down first (the layers panel closes on a
/// touch outside it, which still reaches what was touched).
final class RootView: UIView {
    var touchDown: (CGPoint) -> Void = { _ in }
    private var lastEvent: TimeInterval = -1
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let e = event, e.type == .touches, e.timestamp != lastEvent { lastEvent = e.timestamp; touchDown(point) }
        return super.hitTest(point, with: event)
    }
}
