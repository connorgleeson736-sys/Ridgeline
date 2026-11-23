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
    private var trackSheet: TrackSheet!
    private var trackLine: [Coordinate]?, trackPart: [Coordinate]?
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
        mapHost.pin(scale, leading: 12, bottom: 14, width: 102, height: 20)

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

        // Taps: a name or hut dot opens its summary; else the line under the tap.
        trackSheet = TrackSheet(root, terrain.loader)
        trackSheet.attach()
        wireTrackSheet(attribution: attribution, info: info)
        terrain.gestures.onTap = { [weak self] x, y in self?.mapTap(x, y) }
        terrain.onTeAraroa = { [weak self] t in self?.trackSheet.teAraroa = t }

        terrain.onStyle = { [weak self] after in self?.perspective.set(after.threeD) }
        terrain.onCamera = { [weak self] in self?.updateChrome() }
        updateChrome()
    }
    private func wireTrackSheet(attribution: UIView, info: UIView) {
        let sheet = trackSheet!, terrain = self.terrain, scale = self.scale
        sheet.onLine = { [weak self] line, part in self?.highlightTrack(line, part) }
        sheet.onPoint = { terrain.inspect($0) }
        sheet.onRange = { _ in }
        sheet.onFit = { line in DispatchQueue.main.async { terrain.focus(line, animate: true) } }
        // The scale bar, "i" and credits ride on the sheet's top edge; the map's centre
        // of perspective moves to the map above it.
        sheet.onCover = { cover in
            for v in [scale, info, attribution] { v.transform = CGAffineTransform(translationX: 0, y: -cover) }
            terrain.cover(Int(Double(cover) * terrain.pixelScaleValue))
        }
        sheet.onInset = { terrain.bottomInset = Int(Double($0) * terrain.pixelScaleValue) }
        if let layers = terrain.layers {
            sheet.mapLine = { name, at, cb in layers.trackLine(name, at, cb) }
            sheet.walkRoute = { guid, page, cb in layers.walkRoute(guid, page, cb) }
            sheet.alongLine = { corridor, cb in layers.alongLine(corridor, cb) }
            sheet.walkOptions = { guid, legs, starts, walk, time, doc, cb in layers.walkOptions(guid, legs, starts, walk, time, doc, cb) }
            sheet.extendWalk = { line, target, cb in layers.extendWalk(line, target, cb) }
            sheet.closeWalk = { line, target, way, cb in layers.closeWalk(line, target, way, cb) }
            sheet.followWalk = { sections, walk, distance, time, doc, current, cb in layers.followWalk(sections, walk, distance, time, doc, current, cb) }
            sheet.walkInfo = { layers.walkInfo($0) }
        }
        sheet.saveRoute = { [weak self] _, _ in
            guard let self = self else { return }
            Toast.show(self.terrain, "Saving routes comes with the route planner, next in the iPhone app.")
        }
        if let t = terrain.teAraroa { sheet.teAraroa = t }
    }
    /// A tapped track drawn over the map while its summary is open: [part] brighter, the rest dimmed.
    private func highlightTrack(_ points: [Coordinate]?, _ part: [Coordinate]?) {
        let p = part.flatMap { $0.count >= 2 ? $0 : nil }
        trackLine = points.flatMap { $0.count >= 2 ? $0 : nil }; trackPart = p
        var paths: [([Coordinate], Int32, Int32)] = []
        if let l = trackLine { paths.append((DocTracks.simplify(l), p != nil ? Int32(bitPattern: 0x96FFD678) : Int32(bitPattern: 0xFFFFC94A), -1)) }
        if let l = p { paths.append((DocTracks.simplify(l), Int32(bitPattern: 0xFFFFC94A), -1)) }
        terrain.routes(paths)
    }
    /// A tap on the map (MainActivity's onIdleTap): a track, hut or trail name or dot,
    /// else the track or walk line under it, else Te Araroa's line, else hunting areas.
    private func mapTap(_ x: Double, _ y: Double) {
        guard let layers = terrain.layers else { return }
        layersUi.dismiss()
        let label = layers.labelAt(x, y)
        let at = label.map { MapLayerRules.lonLat($0.point) }
        let hut = label == nil ? layers.hutAt(x, y) : nil
        let ta: String? = label.flatMap { $0.key.hasPrefix("te-araroa") ? $0.key : nil }
        let taIndex = ta.flatMap { Int($0.components(separatedBy: ":").last ?? "") }
        let sheet = trackSheet!
        if let t = ta, t.hasPrefix(MapLayerRules.TA_NAME + ":") { sheet.showTeAraroa(); return }
        if let t = ta, let i = taIndex {
            if t.hasPrefix(MapLayerRules.TA_STOP) { sheet.showTaStop(i); return }
            if t.hasPrefix(MapLayerRules.TA_SHOP) { sheet.showTaShop(i); return }
            if t.hasPrefix(MapLayerRules.TA_PLACE) { sheet.showTaPlace(i); return }
        }
        if let h = hut { sheet.showHut(h.0, h.1); return }
        if let l = label, let at = at {
            if l.key.hasPrefix(TopographyStyle.HUT_LABELS + ":") { sheet.showHut(l.text, at); return }
            if !l.ref.isEmpty && !l.section { sheet.showWalk(l.ref, l.text, at); return }
            let name = l.text.hasSuffix(" (mapped closed)") ? String(l.text.dropLast(16)) : l.text
            sheet.show(name, at, l.section ? l.ref : nil); return
        }
        guard let hit = terrain.pick(x, y) else { return }
        let tapped = Coordinate(hit.0, hit.1), zoom = terrain.pose.zoom
        let hunting = { [weak self] in
            guard let self = self, self.terrain.loader.settings.hunting else { return }
            layers.huntingAt(hit.0, hit.1) { areas in HuntingDetails.show(self.terrain, areas) }
        }
        func tracks(_ orElse: @escaping () -> Void) {
            layers.trackAt(hit.0, hit.1, zoom) { track in
                guard let t = track else { orElse(); return }
                if t.walk { sheet.showWalk(t.ref, t.name, tapped) }
                else { sheet.show(t.name.hasSuffix(" (mapped closed)") ? String(t.name.dropLast(16)) : t.name, tapped, t.section ? t.ref : nil) }
            }
        }
        if sheet.inTeAraroa { layers.teAraroaAt(hit.0, hit.1, zoom) { slug in if let s = slug { sheet.showTaSection(s) } else { tracks(hunting) } } }
        else { tracks { layers.teAraroaAt(hit.0, hit.1, zoom) { slug in if let s = slug { sheet.showTaSection(s) } else { hunting() } } } }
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
