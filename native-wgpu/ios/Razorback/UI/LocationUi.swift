import CoreLocation
import UIKit

/// The foreground location toggle (LocationUi.kt): one recentre on the first fix,
/// later fixes move the dot; tapped again it stops.
final class LocationUi: NSObject, CLLocationManagerDelegate {
    private unowned let terrain: TerrainView
    private let manager = CLLocationManager()
    private var waiting = false, firstFix = true
    private var iconColor: UIColor = NativeUi.ink
    private var timeout: DispatchWorkItem?
    private(set) lazy var button: ActionButton = MapControls.iconButton("Show GPS location", MapControls.locateIcon { [weak self] in self?.iconColor ?? NativeUi.ink }) { [weak self] in
        guard let self = self else { return }
        if self.waiting { self.stop() } else { self.locate() }
    }
    init(_ terrain: TerrainView) {
        self.terrain = terrain
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
    }
    private func redraw() { button.subviews.forEach { $0.setNeedsDisplay() } }
    private func locate() {
        switch manager.authorizationStatus {
        case .notDetermined: asked = true; manager.requestWhenInUseAuthorization(); return
        case .denied, .restricted: Toast.show(terrain, "Allow location for Razorback Maps in Settings to locate yourself."); return
        default: break
        }
        if !CLLocationManager.locationServicesEnabled() { Toast.show(terrain, "Enable location services to locate yourself."); return }
        waiting = true; firstFix = true; iconColor = NativeUi.rgb(39, 122, 212); button.isSelected = true; redraw()
        if let recent = manager.location, -recent.timestamp.timeIntervalSinceNow < 60, recent.horizontalAccuracy >= 0, recent.horizontalAccuracy < 100 { found(recent) }
        manager.startUpdatingLocation()
        if firstFix {
            let t = DispatchWorkItem { [weak self] in self?.stop(); if let v = self?.terrain { Toast.show(v, "No location fix yet. Check location services and try again.") } }
            timeout = t; DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: t)
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Allowed after the button asked: locate now (Android's permission result).
        if asked && !waiting && (manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways) { asked = false; locate() }
    }
    private var asked = false
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { if let l = locations.last { found(l) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    private func found(_ location: CLLocation) {
        if !waiting { return }
        timeout?.cancel()
        let p = Coordinate(location.coordinate.longitude, location.coordinate.latitude)
        if p.inNewZealand() {
            terrain.locationPoint(p)
            if firstFix { firstFix = false; terrain.goTo(p, 13) }
            button.accessibilityLabel = "Stop GPS location · accuracy about \(Int(location.horizontalAccuracy)) m"
        } else { stop(); Toast.show(terrain, "Your location is outside the New Zealand map area.") }
    }
    func stop() {
        waiting = false; firstFix = true; iconColor = NativeUi.ink; button.isSelected = false; redraw()
        button.accessibilityLabel = "Show GPS location"; terrain.locationPoint(nil); timeout?.cancel(); manager.stopUpdatingLocation()
    }
}

/// Android's Toast: a short note near the bottom of the screen that fades away.
enum Toast {
    static func show(_ view: UIView, _ text: String, long: Bool = true) {
        guard let host = view.window ?? view.superview else { return }
        let label = PaddedLabel(); label.text = text; label.font = NativeUi.font(14); label.textColor = .white; label.numberOfLines = 0; label.textAlignment = .center
        label.backgroundColor = UIColor(white: 0.2, alpha: 0.92); label.layer.cornerRadius = 18; label.clipsToBounds = true
        host.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: host.centerXAnchor), label.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -64),
                                     label.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -48)])
        label.alpha = 0
        UIView.animate(withDuration: 0.2) { label.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: long ? 3.5 : 2, options: []) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
    }
}
/// A label with padding (Android's TextView padding).
final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override var intrinsicContentSize: CGSize { let s = super.intrinsicContentSize; return CGSize(width: s.width + insets.left + insets.right, height: s.height + insets.top + insets.bottom) }
    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines n: Int) -> CGRect {
        let r = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: n)
        return r.inset(by: UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right))
    }
}
