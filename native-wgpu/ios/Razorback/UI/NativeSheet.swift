import UIKit

/// The route sheet (NativeSheet.kt): two stops (compact: stats and tools; expanded:
/// the chart too). Dragging moves it over the map, which keeps its size; the map's
/// controls ride on its top edge. Drags start on the grip or the top of the sheet.
final class NativeSheet: NSObject {
    /// Compact (lowest) stop: grip, stats and tools.
    static let COMPACT_DP: CGFloat = 116
    /// Top of the sheet that drags it: grip, route name and stats.
    static let DRAG_ZONE_DP: CGFloat = 114
    static let GRIP_DP: CGFloat = 28
    private unowned let root: UIView
    let panel = UIView()
    let content = NativeUi.column()
    private let grip = UIView()
    /// Small text at the start of the grip row (the route's "Saving…" / "✓ Saved"), as the offline
    /// pages put their title there: seen whether the sheet is low or raised.
    let status = NativeUi.text("", 12)
    private let skirt = UIView()
    private var index = 0
    private var startHeight: CGFloat = 0
    private var dragging = false
    private var visible = false
    private var heightConstraint: NSLayoutConstraint?
    var onSnap: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Height of the map the sheet covers now, following it while dragged (0 when hidden).
    var onCover: (CGFloat) -> Void = { _ in }
    /// Height of the map the sheet covers at its stop (0 when hidden), for framing.
    var onInset: (CGFloat) -> Void = { _ in }
    /// Height the compact stop must show below the grip (stats and tools), when known.
    var compactContent: () -> CGFloat = { 0 }

    init(_ root: UIView) {
        self.root = root
        super.init()
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.elevate(8); panel.isHidden = true
        skirt.backgroundColor = NativeUi.paper
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        grip.pin(bar, width: 32, height: 4, centerX: true); bar.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        let close = ActionButton(type: .system); close.setTitle("×", for: .normal); close.titleLabel?.font = NativeUi.buttonFont(19); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close route"; close.action = { [weak self] in self?.onClose() }
        grip.pin(close, top: 0, bottom: 0, trailing: 0, width: 46)
        grip.isAccessibilityElement = true; grip.accessibilityTraits = .button
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: NativeSheet.GRIP_DP)
        status.numberOfLines = 1; status.isHidden = true; status.isUserInteractionEnabled = false
        panel.pin(status, leading: 16); status.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        status.trailingAnchor.constraint(lessThanOrEqualTo: grip.centerXAnchor, constant: -24).isActive = true
        let scroll = UIScrollView(); scroll.showsVerticalScrollIndicator = false
        scroll.pin(content, top: 0, leading: 16, bottom: 8, trailing: 16)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32).isActive = true
        // The content fills at least the sheet (its chart and spacer share the room).
        let fill = content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.heightAnchor, constant: -8); fill.priority = .defaultHigh; fill.isActive = true
        panel.pin(scroll, leading: 0, bottom: 0, trailing: 0); scroll.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
        panel.pin(skirt, leading: 0, trailing: 0, height: 120); skirt.topAnchor.constraint(equalTo: panel.bottomAnchor).isActive = true
        grip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapGrip)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:))); pan.delegate = self
        panel.addGestureRecognizer(pan)
    }
    func attach() {
        root.pin(panel, leading: 0, bottom: 0, trailing: 0, guide: root.safeAreaLayoutGuide)
        heightConstraint = panel.heightAnchor.constraint(equalToConstant: NativeSheet.COMPACT_DP); heightConstraint?.isActive = true
    }
    private func inner() -> CGFloat { let h = root.safeAreaLayoutGuide.layoutFrame.height; return h > 0 ? h : UIScreen.main.bounds.height }
    private func stops() -> (CGFloat, CGFloat) {
        let h = inner()
        // At least the stats and tools as laid out, at most half the screen.
        let compact = min(max(NativeSheet.COMPACT_DP, NativeSheet.GRIP_DP + compactContent()), (h * 0.5).rounded())
        return (compact, min(h - 80, max(compact + 80, (h * 0.64).rounded())))
    }
    func expanded() -> Bool { index == 1 }
    /// Applies the current stop again (map size and cover).
    func refresh() { settle(index) }
    func show(_ value: Bool) {
        if visible == value { return }
        visible = value; panel.isHidden = !value
        if value { root.bringSubviewToFront(panel); for v in root.subviews where v is PassThroughView || v.tag == NativeSheet.FRONT { root.bringSubviewToFront(v) } }
        settle(index)
    }
    /// Views with this tag stay in front of the sheet (the menus).
    static let FRONT = 7301
    func settle(_ next: Int) {
        index = next.coerceIn(0, 1); panel.transform = .identity
        let h = visible ? (index == 0 ? stops().0 : stops().1) : 0
        if visible && heightConstraint?.constant != h { heightConstraint?.constant = h }
        onCover(h); onInset(h)
        grip.accessibilityLabel = "Resize route panel · " + (index == 1 ? "expanded" : "compact")
        onSnap(index == 1)
    }
    @objc private func tapGrip() { settle(1 - index) }
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let (low, high) = stops()
        switch g.state {
        case .began:
            dragging = true; startHeight = heightConstraint?.constant ?? low
            heightConstraint?.constant = high; root.layoutIfNeeded()
            panel.transform = CGAffineTransform(translationX: 0, y: high - startHeight)
        case .changed:
            let h = (startHeight - g.translation(in: root).y).coerceIn(low, high)
            panel.transform = CGAffineTransform(translationX: 0, y: high - h); onCover(h)
        case .ended, .cancelled, .failed:
            if !dragging { return }
            dragging = false
            let delta = -g.translation(in: root).y, h = high - panel.transform.ty
            var next = abs(h - low) < abs(h - high) ? 0 : 1
            if abs(delta) > 32 && next == index { next = (index + (delta > 0 ? 1 : -1)).coerceIn(0, 1) }
            settle(g.state == .ended ? next : index)
        default: break
        }
    }
}

extension NativeSheet: UIGestureRecognizerDelegate {
    /// Vertical drags that start on the top of the sheet (grip, name and stats) move it.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer else { return true }
        let y = pan.location(in: panel).y, v = pan.velocity(in: panel)
        return y < NativeSheet.DRAG_ZONE_DP && abs(v.y) > abs(v.x)
    }
}
