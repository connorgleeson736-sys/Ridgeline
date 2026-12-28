import CoreLocation
import UIKit

/// The location button and the dot on the map (LocationUi.kt): where you are, how sure the GPS
/// is, and which way the phone faces. The first tap turns it on and the map follows you; move
/// the map and it stays where you put it; tap again to come back. Press and hold turns it off.
final class LocationUi: NSObject, CLLocationManagerDelegate {
    private unowned let terrain: TerrainView
    private let manager = CLLocationManager()
    /// Turned on (it stays on while the app is away; the GPS itself rests until the return).
    private var on = false
    private var following = false
    private var asked = false
    private var last: CLLocation?
    private var glideUntil = 0.0
    /// The zoom last centred at, until the map is moved by hand.
    private var aimed: Double?
    private var slow: DispatchWorkItem?
    /// The dot, laid over the map where the renderer says the point is.
    let view = LocationView()
    private(set) lazy var button: ActionButton = {
        let b = MapControls.iconButton("Show my location", MapControls.locateIcon({ [weak self] in self?.on == true ? LocationView.BLUE : NativeUi.ink }, filled: { [weak self] in self?.following == true })) { [weak self] in self?.tapped() }
        b.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held(_:))))
        return b
    }()
    init(_ terrain: TerrainView) {
        self.terrain = terrain
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 1
        manager.headingFilter = 2
        terrain.onSettle = { [weak self] in self?.settled() }
        terrain.onMe = { [weak self] at in
            guard let self = self else { return }
            self.view.place(at, CGFloat(terrain.pixelScaleValue)); self.watch()
        }
        let centre = NotificationCenter.default
        centre.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in if self?.on == true { self?.rest() } }
        centre.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in if self?.on == true { self?.listen() } }
    }
    private func tapped() {
        if !on { locate(); return }
        following = true; show()
        if let l = last { centre(l, near: true) }
    }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, on else { return }
        stop(); Popups.toast("Location off", long: false)
    }
    private func show() {
        button.isSelected = on; button.subviews.forEach { $0.setNeedsDisplay() }
        button.accessibilityLabel = !on ? "Show my location" : following ? "Following my location. Press and hold to turn off." : "Centre on my location. Press and hold to turn off."
    }
    private func locate() {
        switch manager.authorizationStatus {
        case .notDetermined: asked = true; manager.requestWhenInUseAuthorization(); return
        case .denied, .restricted: Popups.toast("Allow location for Razorback Maps in Settings to locate yourself.", long: true); return
        default: break
        }
        on = true; following = true; last = nil; show()
        if let recent = manager.location, -recent.timestamp.timeIntervalSinceNow < 60, recent.horizontalAccuracy < 100 { found(recent) }
        guard on else { return }
        listen()
        if last == nil {
            slow?.cancel()
            let w = DispatchWorkItem { [weak self] in if let s = self, s.on, s.last == nil { Popups.toast("Still looking for your location. It is quicker outside, with location services on.", long: true) } }
            slow = w; DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
        }
    }
    private func listen() {
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }
    private func rest() { slow?.cancel(); manager.stopUpdatingLocation(); manager.stopUpdatingHeading() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        // Allowed after the button asked: locate now.
        case .authorizedWhenInUse, .authorizedAlways: if asked && !on { asked = false; locate() }
        case .denied, .restricted: asked = false; if on { stop() }
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { if let l = locations.last { found(l) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    private func found(_ location: CLLocation) {
        guard on, location.horizontalAccuracy >= 0, let p = Coordinate.valid(location.coordinate.longitude, location.coordinate.latitude) else { return }
        if !p.inNewZealand() { stop(); Popups.toast("Your location is outside the New Zealand map area.", long: true); return }
        if let l = last, !LocationRules.better(l.horizontalAccuracy, location.horizontalAccuracy, location.timestamp.timeIntervalSince(l.timestamp)) { return }
        let first = last == nil
        slow?.cancel(); last = location
        view.accuracy = location.horizontalAccuracy; view.latitude = p.latitude
        // Not camera(): a new position far from the last is not the map having been moved.
        terrain.me(p); turnView()
        if following && !terrain.gestures.active { centre(location, near: first) }
        show()
    }
    /// The map onto [at]; [near]: no farther out than a walk's view of it.
    private func centre(_ at: CLLocation, near: Bool, to: Double? = nil) {
        let pose = terrain.pose, zoom = to ?? (near ? min(max(pose.zoom, 13), terrain.gestures.maxZoom) : pose.zoom)
        glideUntil = CACurrentMediaTime() + 0.75; aimed = zoom
        terrain.glide(to: pose.copy(longitude: at.coordinate.longitude, latitude: at.coordinate.latitude, zoom: zoom))
    }
    /// Follows no longer once the map is somewhere else (panned, or a route or hut opened).
    private func watch() {
        if terrain.gestures.active { aimed = nil } else if terrain.gliding || CACurrentMediaTime() < glideUntil { return }
        guard following, let at = last else { return }
        if off(at) > LocationRules.LEFT { following = false; show() }
    }
    /// The ground's height came in after centring (from high country down to a valley, the centre
    /// moves by kilometres): onto the location again, not taken for the map having been moved.
    private func settled() {
        guard following, let at = last, !terrain.gestures.active, !terrain.gliding else { return }
        let zoom = aimed ?? terrain.pose.zoom
        if off(at) < LocationRules.LEFT / 3 && abs(zoom - terrain.pose.zoom) < 0.05 { return }
        centre(at, near: false, to: zoom)
    }
    /// How far the middle of the map is from [at], in points on a level map.
    private func off(_ at: CLLocation) -> Double {
        let pose = terrain.pose, world = 512 * pow(2, pose.zoom)
        return hypot((at.coordinate.longitude - pose.longitude) / 360 * world, (CameraMath.mercatorY(at.coordinate.latitude) - CameraMath.mercatorY(pose.latitude)) * world)
    }
    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard on, newHeading.headingAccuracy >= 0 else { return }
        // Measured from the top of the phone as it is held.
        let turned: CLDeviceOrientation
        switch terrain.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft?: turned = .landscapeRight
        case .landscapeRight?: turned = .landscapeLeft
        case .portraitUpsideDown?: turned = .portraitUpsideDown
        default: turned = .portrait
        }
        if manager.headingOrientation != turned { manager.headingOrientation = turned }
        view.heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    }
    /// The camera moved.
    func camera() {
        guard on, !terrain.settling else { return }
        turnView(); watch()
    }
    private func turnView() { let p = terrain.pose; view.turn(Double(p.bearing), Double(p.pitch), p.zoom) }
    func stop() {
        on = false; following = false; last = nil; rest(); terrain.me(nil); view.heading = nil; show()
    }
}

/// The location dot, drawn over the map: a circle as wide as the GPS is unsure, a beam the way
/// the phone points, and the dot.
final class LocationView: UIView {
    static let BLUE = NativeUi.rgb(39, 122, 212)
    var accuracy = 0.0 { didSet { if accuracy != oldValue { setNeedsDisplay() } } }
    var latitude = -43.0
    var heading: Double? { didSet { if heading != oldValue && !isHidden { setNeedsDisplay() } } }
    private var at = CGPoint.zero, bearing = 0.0, pitch = 0.0, zoom = 12.0
    init() { super.init(frame: .zero); backgroundColor = .clear; isOpaque = false; contentMode = .redraw; isUserInteractionEnabled = false; isAccessibilityElement = false; isHidden = true }
    required init?(coder: NSCoder) { fatalError() }
    /// [v]: x, y (pixels) and whether the point is in view.
    func place(_ v: [Float], _ scale: CGFloat) {
        let shown = v.count >= 3 && v[2] > 0
        if isHidden == shown { isHidden = !shown }
        if shown { at = CGPoint(x: CGFloat(v[0]) / scale, y: CGFloat(v[1]) / scale); setNeedsDisplay() }
    }
    func turn(_ bearing: Double, _ pitch: Double, _ zoom: Double) {
        if self.bearing == bearing && self.pitch == pitch && self.zoom == zoom { return }
        self.bearing = bearing; self.pitch = pitch; self.zoom = zoom
        if !isHidden { setNeedsDisplay() }
    }
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        // Laid on the ground: flattened as the map is tilted.
        let flat = CGFloat(max(0.25, cos(pitch * .pi / 180)))
        let metres = 40_075_016.7 * cos(latitude * .pi / 180) / (512 * pow(2, zoom)), r = CGFloat(min(accuracy / metres, 3000))
        c.saveGState(); c.translateBy(x: at.x, y: at.y); c.scaleBy(x: 1, y: flat)
        if r > 12 {
            let circle = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
            c.setFillColor(LocationView.BLUE.withAlphaComponent(0.15).cgColor); c.fillEllipse(in: circle)
            c.setStrokeColor(LocationView.BLUE.withAlphaComponent(0.5).cgColor); c.setLineWidth(1.2); c.strokeEllipse(in: circle)
        }
        if let h = heading {
            let reach: CGFloat = 46
            c.saveGState(); c.rotate(by: CGFloat((h - bearing) * .pi / 180))
            c.move(to: .zero); c.addArc(center: .zero, radius: reach, startAngle: -.pi * 2 / 3, endAngle: -.pi / 3, clockwise: false); c.closePath(); c.clip()
            let colours = [LocationView.BLUE.withAlphaComponent(0.82).cgColor, LocationView.BLUE.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: [0, 1]) { c.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: reach, options: []) }
            c.restoreGState()
        }
        c.restoreGState()
        func dot(_ radius: CGFloat, _ colour: UIColor, _ dy: CGFloat = 0) { c.setFillColor(colour.cgColor); c.fillEllipse(in: CGRect(x: at.x - radius, y: at.y + dy - radius, width: 2 * radius, height: 2 * radius)) }
        dot(10.5, UIColor(white: 0, alpha: 0.25), 1); dot(10, .white); dot(7, LocationView.BLUE)
    }
}

/// Android's Toast, now the app's own message (Popups.toast): a dark pill at the top of the
/// map; several stack under each other.
enum Toast {
    static func show(_ view: UIView, _ text: String, long: Bool = true) { Popups.toast(text, long: long) }
}
/// A label with padding (Android's TextView padding).
final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines n: Int) -> CGRect {
        let r = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: n)
        return r.inset(by: UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right))
    }
}
