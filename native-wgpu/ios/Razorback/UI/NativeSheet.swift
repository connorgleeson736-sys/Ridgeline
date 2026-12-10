import UIKit

/// The route sheet (NativeSheet.kt): two stops (compact: stats and tools; expanded:
/// the chart too). Dragging moves it over the map, which keeps its size; the map's
/// controls ride on its top edge. Drags start on the grip or the top of the sheet.
final class NativeSheet: NSObject {
    /// Compact (lowest) stop: grip, stats and tools.
    static let COMPACT_DP: CGFloat = 124
    /// Top of the sheet that drags it: grip, route name and stats.
    static let DRAG_ZONE_DP: CGFloat = 122
    /// Grip row: the handle above a ROW_DP row of name, status and ×.
    static let GRIP_DP: CGFloat = 36
    static let ROW_DP: CGFloat = 28
    private unowned let root: UIView
    let panel = UIView()
    let content = NativeUi.column()
    private let grip = UIView()
    /// Small text at the start of the grip row (the route's "Saving…" / "✓ Saved"), as the offline
    /// pages put their title there: seen whether the sheet is low or raised.
    let status = NativeUi.text("", 12)
    /// The route's name at the start of the grip row while the sheet is low (the name box
    /// shows it when raised). A tap on it raises the sheet, like the grip.
    private let title = NativeUi.text("", 16)
    private var titled = false
    private var statusStart: [NSLayoutConstraint] = [], statusEnd: [NSLayoutConstraint] = []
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
        // The handle sits at the top; the name, status and × share the row below it.
        grip.pin(bar, top: 6, width: 32, height: 4, centerX: true)
        let close = ActionButton(type: .system); close.setTitle("×", for: .normal); close.titleLabel?.font = NativeUi.buttonFont(19); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close route"; close.action = { [weak self] in self?.onClose() }
        grip.pin(close, bottom: 0, trailing: 0, width: 46, height: NativeSheet.ROW_DP)
        grip.isAccessibilityElement = true; grip.accessibilityTraits = .button
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: NativeSheet.GRIP_DP)
        status.numberOfLines = 1; status.isHidden = true; status.isUserInteractionEnabled = false
        title.numberOfLines = 1; title.lineBreakMode = .byTruncatingTail; title.isHidden = true; title.isUserInteractionEnabled = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        panel.pin(title, leading: 16); title.centerYAnchor.constraint(equalTo: close.centerYAnchor).isActive = true
        panel.pin(status); status.centerYAnchor.constraint(equalTo: close.centerYAnchor).isActive = true
        // Raised: status at the start. Low: the name at the start, status small before the ×.
        statusStart = [status.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
                       status.trailingAnchor.constraint(lessThanOrEqualTo: grip.centerXAnchor, constant: -24)]
        statusEnd = [status.trailingAnchor.constraint(equalTo: close.leadingAnchor),
                     title.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -8)]
        let titleEnd = title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor); titleEnd.isActive = true
        NSLayoutConstraint.activate(statusStart)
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
        placeHeader()
        onSnap(index == 1)
    }
    /// Sets the low sheet's name; blank or the default shows a grey "Untitled route".
    func setTitle(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let untitled = trimmed.isEmpty || trimmed == "Untitled route"
        let text = untitled ? "Untitled route" : trimmed
        if title.text != text { title.text = text }
        title.textColor = untitled ? NativeUi.muted : NativeUi.ink
        title.font = NativeUi.font(16, bold: !untitled)
        titled = true; placeHeader()
    }
    private func placeHeader() {
        let low = titled && index == 0
        if title.isHidden == low { title.isHidden = !low }
        if low { NSLayoutConstraint.deactivate(statusStart); NSLayoutConstraint.activate(statusEnd) }
        else { NSLayoutConstraint.deactivate(statusEnd); NSLayoutConstraint.activate(statusStart) }
        grip.accessibilityLabel = low ? "\(title.text ?? ""). Resize route panel · compact" : "Resize route panel · " + (index == 1 ? "expanded" : "compact")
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
