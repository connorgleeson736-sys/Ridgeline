import UIKit

/// The route bar (NativeSheet.kt). Two stops, as every bottom bar moves (SheetMotion): compact
/// (stats and tools) and expanded (the chart too). It slides to a stop, a fling carries it on,
/// and pulled down firmly from compact it closes. The map keeps its size: the bar lies over it
/// and the map's controls ride its top edge.
final class NativeSheet: NSObject {
    /// Compact stop: grip, stats and tools.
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
    private let close = ActionButton(type: .system)
    /// The route's "Saving…" / "✓ Saved": small, before the × while the bar is low; at the right
    /// end of the name box ([raisedStatus]) when it is raised.
    let status = NativeUi.text("", 12)
    /// Holds [status] inside the name box (its right view) while raised.
    private let statusBox = UIView()
    /// The name box [status] moves into while the bar is raised.
    weak var raisedStatus: UITextField? { didSet { placeHeader() } }
    private let backArrow = ActionButton(type: .custom)
    private var titleStart: NSLayoutConstraint?
    private var onBack: (() -> Void)?
    /// Shows Back to [again] while this route is up (cleared when the sheet closes).
    func backTo(_ again: @escaping () -> Void) { onBack = again; placeBack() }
    private func placeBack() {
        backArrow.isHidden = onBack == nil
        titleStart?.constant = onBack == nil ? 16 : 44
    }
    /// The route's name at the start of the grip row while the sheet is low (the name box
    /// shows it when raised). A tap on it raises the sheet, like the grip.
    private let title = NativeUi.text("", 16)
    private var titled = false
    private var lowConstraints: [NSLayoutConstraint] = []
    private let skirt = UIView()
    /// 0 compact, 1 expanded.
    private var level = 0
    private var startLevel = 0
    private var dragging = false
    private var visible = false
    private var heightConstraint: NSLayoutConstraint?
    private let follower = SlideFollower()
    var onSnap: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Height of the map the sheet covers now, following it while it moves (0 when hidden).
    var onCover: (CGFloat) -> Void = { _ in }
    /// Height of the map the sheet covers at its stop (0 when hidden), for framing.
    var onInset: (CGFloat) -> Void = { _ in }
    /// Height the compact stop must show below the grip (stats and tools), when known.
    var compactContent: () -> CGFloat = { 0 }

    init(_ root: UIView) {
        self.root = root
        super.init()
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.elevate(12); panel.isHidden = true
        skirt.backgroundColor = NativeUi.paper
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        // The handle sits at the top; the name, status and × share the row below it.
        grip.pin(bar, top: 6, width: 32, height: 4, centerX: true)
        close.setTitle("×", for: .normal); close.titleLabel?.font = NativeUi.buttonFont(19); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close route"; close.action = { [weak self] in self?.onClose() }
        grip.pin(close, bottom: 0, trailing: 0, width: 46, height: NativeSheet.ROW_DP)
        grip.isAccessibilityElement = true; grip.accessibilityTraits = .button
        panel.pin(grip, top: 0, leading: 0, trailing: 0, height: NativeSheet.GRIP_DP)
        status.numberOfLines = 1; status.isHidden = true; status.isUserInteractionEnabled = false
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.numberOfLines = 1; title.lineBreakMode = .byTruncatingTail; title.isHidden = true; title.isUserInteractionEnabled = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview(title)
        let titleStart = title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16); titleStart.isActive = true; self.titleStart = titleStart
        // Back (top left of the grip row) to the offline page this route was opened over.
        NativeUi.back(backArrow, "", to: "offline maps"); backArrow.isHidden = true
        backArrow.action = { [weak self] in guard let self = self else { return }; let back = self.onBack; self.onBack = nil; self.placeBack(); back?() }
        grip.pin(backArrow, leading: 0, bottom: 0, height: NativeSheet.ROW_DP)
        title.centerYAnchor.constraint(equalTo: close.centerYAnchor).isActive = true
        title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor).isActive = true
        let scroll = UIScrollView(); scroll.showsVerticalScrollIndicator = false
        scroll.pin(content, top: 0, leading: 16, bottom: 8, trailing: 16)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32).isActive = true
        // The content fills at least the sheet (its chart and spacer share the room).
        let fill = content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.heightAnchor, constant: -8); fill.priority = .defaultHigh; fill.isActive = true
        panel.pin(scroll, leading: 0, bottom: 0, trailing: 0); scroll.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
        panel.pin(skirt, leading: 0, trailing: 0, height: 120); skirt.topAnchor.constraint(equalTo: panel.bottomAnchor).isActive = true
        grip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapGrip(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:))); pan.delegate = self
        panel.addGestureRecognizer(pan)
        placeHeader()
    }
    func attach() {
        root.pin(panel, leading: 0, bottom: 0, trailing: 0, guide: root.safeAreaLayoutGuide)
        heightConstraint = panel.heightAnchor.constraint(equalToConstant: NativeSheet.COMPACT_DP); heightConstraint?.isActive = true
    }
    private func inner() -> CGFloat { let h = root.safeAreaLayoutGuide.layoutFrame.height; return h > 0 ? h : UIScreen.main.bounds.height }
    /// Heights shown at the compact and expanded stops.
    private func stops() -> [CGFloat] {
        let h = inner()
        // At least the stats and tools as laid out, at most half the screen.
        let compact = min(max(NativeSheet.COMPACT_DP, NativeSheet.GRIP_DP + compactContent()), (h * 0.5).rounded())
        return [compact, min(h - 80, max(compact + 80, (h * 0.64).rounded()))]
    }
    private func laidOut() -> CGFloat { heightConstraint?.constant ?? NativeSheet.COMPACT_DP }
    private func drawnShift() -> CGFloat { (panel.layer.presentation() ?? panel.layer).affineTransform().ty }
    private func shown() -> CGFloat { panel.isHidden ? 0 : max(0, laidOut() - drawnShift()) }
    private func height(_ h: CGFloat) { if heightConstraint?.constant != h { heightConstraint?.constant = h; root.layoutIfNeeded() } }
    private func shift(_ ty: CGFloat) { panel.transform = CGAffineTransform(translationX: 0, y: ty) }
    private func coverNow(_ ty: CGFloat) { onCover(panel.isHidden ? 0 : max(0, laidOut() - ty)) }
    func expanded() -> Bool { level == 1 }
    /// Applies the current stop again (map size and cover).
    func refresh() { settle(level, animate: false) }
    func show(_ value: Bool) {
        if visible == value { return }
        visible = value
        if value {
            // Slides up from below the screen to compact.
            panel.layer.removeAllAnimations(); level = 0
            let st = stops(); height(st[0]); shift(st[0]); panel.isHidden = false
            root.bringSubviewToFront(panel); for v in root.subviews where v is PassThroughView || v.tag == NativeSheet.FRONT { root.bringSubviewToFront(v) }
            onSnap(false); placeHeader(); settle(0)
        } else {
            onBack = nil; placeBack(); onInset(0)
            SheetMotion.slide(panel, to: laidOut() + 12, duration: SheetMotion.closeTime, follower: follower, follow: { [weak self] ty in self?.coverNow(ty) }) { [weak self] in
                guard let self = self, !self.visible else { return }
                self.follower.stop(); self.panel.isHidden = true; self.onCover(0)
            }
        }
    }
    /// Views with this tag stay in front of the sheet (the menus).
    static let FRONT = 7301
    func settle(_ next: Int, animate: Bool = true) {
        level = next.coerceIn(0, 1)
        guard visible else { return }
        let st = stops(), target = st[level], from = shown()
        onInset(target)
        grip.accessibilityLabel = "Resize route panel · " + (level == 1 ? "expanded" : "compact")
        placeHeader()
        panel.layer.removeAllAnimations()
        func go(_ ty: CGFloat, _ end: (() -> Void)? = nil) {
            if !animate { follower.stop(); shift(ty); coverNow(ty); end?(); return }
            SheetMotion.slide(panel, to: ty, follower: follower, follow: { [weak self] t in self?.coverNow(t) }, end: end)
        }
        if level == 1 {
            // Up to expanded: laid out tall at once (the chart shows), slid up from where it was.
            height(st[1]); onSnap(true); shift(st[1] - from); go(0)
        } else if laidOut() > st[0] && from > st[0] + 1 {
            // Down from expanded: slid down while still tall, then laid out compact.
            go(laidOut() - target) { [weak self] in
                guard let self = self, !self.dragging, self.level < 1 else { return }
                self.height(st[0]); self.shift(0); self.onSnap(false); self.coverNow(0)
            }
        } else {
            // Compact: laid out compact, slid into place.
            height(st[0]); onSnap(false); shift(st[0] - from); go(0)
        }
    }
    /// Tapping the low sheet's name: renames the route.
    var onRename: (() -> Void)?
    @objc private func tapGrip(_ g: UITapGestureRecognizer) {
        // A tap on the low name (pencil included) renames; elsewhere on the grip row it resizes.
        if let rename = onRename, !title.isHidden {
            let p = g.location(in: panel), f = title.frame
            let used = min(f.width, title.intrinsicContentSize.width)
            if p.y >= f.minY - 6 && p.y <= f.maxY + 6 && p.x >= f.minX - 8 && p.x <= f.minX + used + 12 { rename(); return }
        }
        settle(1 - level)
    }
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let st = stops()
        switch g.state {
        case .began:
            // Caught mid-slide: it stays where it is drawn. Laid out tall while dragged.
            let now = shown()
            dragging = true; startLevel = level; follower.stop(); panel.layer.removeAllAnimations()
            height(st[1]); shift(st[1] - now)
        case .changed:
            let ty = (st[1] - (st[startLevel] - g.translation(in: root).y)).coerceIn(0, st[1])
            shift(ty); coverNow(ty)
        case .ended, .cancelled, .failed:
            if !dragging { return }
            dragging = false
            if g.state != .ended { settle(level); return }
            let i = SheetMotion.release(st, shown: shown(), speed: -g.velocity(in: root).y, moved: -g.translation(in: root).y, level: startLevel, closable: true)
            if i < 0 { onClose() } else { settle(i) }
        default: break
        }
    }
    /// The status changed (its width): the header makes room again.
    func statusChanged() { placeHeader() }
    /// Low (compact): name at the start, status small before the ×. Raised: the
    /// status at the right end of the name box (the name box has the name).
    private func placeHeader() {
        let low = titled && level < 1
        if title.isHidden == low { title.isHidden = !low }
        if !low, let box = raisedStatus {
            NSLayoutConstraint.deactivate(lowConstraints); lowConstraints = []
            if status.superview !== statusBox { status.removeFromSuperview(); status.translatesAutoresizingMaskIntoConstraints = true; statusBox.addSubview(status) }
            let size = status.isHidden ? .zero : status.sizeThatFits(CGSize(width: 200, height: 40))
            statusBox.frame = CGRect(x: 0, y: 0, width: status.isHidden ? 0 : size.width + 16, height: 40)
            status.frame = CGRect(x: 6, y: (40 - size.height) / 2, width: size.width, height: size.height)
            if box.rightView !== statusBox { box.rightView = statusBox; box.rightViewMode = .always } else { box.setNeedsLayout() }
        } else {
            raisedStatus?.rightView = nil
            if status.superview !== panel || lowConstraints.isEmpty {
                status.removeFromSuperview(); panel.pin(status)
                NSLayoutConstraint.deactivate(lowConstraints)
                lowConstraints = [status.centerYAnchor.constraint(equalTo: close.centerYAnchor),
                                  status.trailingAnchor.constraint(equalTo: close.leadingAnchor),
                                  title.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -8)]
                NSLayoutConstraint.activate(lowConstraints)
            }
        }
        grip.accessibilityLabel = low ? "\(titleName ?? ""). Resize route panel · compact" : "Resize route panel · " + (level == 1 ? "expanded" : "compact")
    }
    private var titleName: String?
    /// Sets the low sheet's name, with a pencil to show a tap renames it; blank or the
    /// default shows a grey "Untitled route".
    func setTitle(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let untitled = trimmed.isEmpty || trimmed == "Untitled route"
        let text = untitled ? "Untitled route" : trimmed
        if titleName != text {
            titleName = text
            let s = NSMutableAttributedString(string: text, attributes: [.font: NativeUi.font(16, bold: !untitled), .foregroundColor: untitled ? NativeUi.muted : NativeUi.ink])
            s.append(NSAttributedString(string: "  ✎", attributes: [.font: NativeUi.font(16), .foregroundColor: NativeUi.muted]))
            title.attributedText = s
        }
        titled = true; placeHeader()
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
