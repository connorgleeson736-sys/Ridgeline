import UIKit

/// The route bar (NativeSheet.kt). Three stops, as every bottom bar moves (SheetMotion): peek
/// (the name row only), compact (stats and tools) and expanded (the chart too). It slides to a
/// stop and a fling carries it on; only the × closes it. The map keeps its size: the bar lies over it
/// and the map's controls ride its top edge.
final class NativeSheet: NSObject {
    /// Compact stop: grip, stats and tools.
    static let COMPACT_DP: CGFloat = 132
    /// The map left above the full-height stop.
    static let TALL_GAP: CGFloat = 56
    /// Top of the sheet that drags it: grip, route name and stats.
    static let DRAG_ZONE_DP: CGFloat = 130
    /// The handle sits as far down as on every bar (centred in their 28 pt grip row).
    static let HANDLE_TOP: CGFloat = 12
    /// Grip row: the handle above a ROW_DP row of name, status and ×.
    static let GRIP_DP: CGFloat = 44
    static let ROW_DP: CGFloat = 28
    /// An aside's gap from the bar's right edge: clear of the ×'s 46 pt column.
    static let ASIDE_END: CGFloat = 52
    private unowned let root: UIView
    let panel = UIView()
    let content = NativeUi.column()
    private let grip = UIView()
    private let close = ActionButton(type: .system)
    /// The route's "Saving…" / "✓ Saved": small, before the × on the grip row.
    let status = NativeUi.text("", 12)
    private let backArrow = ActionButton(type: .custom)
    private var titleStart: NSLayoutConstraint?
    private var onBack: (() -> Void)?
    /// Shows Back to [again] while this route is up (cleared when the sheet closes).
    func backTo(_ again: @escaping () -> Void) { backTo("offline maps", again) }
    /// Back to [again], read out as "Back to [page]".
    func backTo(_ page: String, _ again: @escaping () -> Void) { onBack = again; backArrow.accessibilityLabel = "Back to \(page)"; placeBack() }
    /// What the bar holds, in its controls' spoken names ("Close route").
    private let what: String
    private func placeBack() {
        backArrow.isHidden = onBack == nil
        titleStart?.constant = onBack == nil ? 16 : 44
    }
    /// The route's name at the start of the grip row, at both stops. A tap on it renames.
    private let title = NativeUi.text("", 16)
    private var titled = false
    private var closeLow: NSLayoutConstraint?, closeHigh: NSLayoutConstraint?
    private var asideView: UIView?
    /// A control at the end of the name row (Compare's "Line up starts"). With one, the × moves
    /// up beside the handle, as on the track bar, and the control takes its place.
    func aside(_ v: UIView?) {
        asideView?.removeFromSuperview(); asideView = v
        closeLow?.isActive = v == nil; closeHigh?.isActive = v != nil
        guard let v = v else { return }
        // Its own height (a switch squeezed to the row looks odd), centred on the name row, and
        // left of the ×'s column so the two keep apart.
        v.removeFromSuperview(); v.translatesAutoresizingMaskIntoConstraints = false; grip.addSubview(v)
        NSLayoutConstraint.activate([v.centerYAnchor.constraint(equalTo: grip.bottomAnchor, constant: -NativeSheet.ROW_DP / 2),
                                     v.trailingAnchor.constraint(equalTo: grip.trailingAnchor, constant: -NativeSheet.ASIDE_END)])
        title.trailingAnchor.constraint(lessThanOrEqualTo: v.leadingAnchor, constant: -8).isActive = true
    }
    private var lowConstraints: [NSLayoutConstraint] = []
    private let skirt = UIView()
    private weak var scroll: UIScrollView?
    /// 0 peek, 1 compact, 2 expanded (3 full height, with `tallStop`).
    private var level = 1
    /// A fourth stop near the top of the screen (the compare bar: room for its list and search over the keyboard).
    var tallStop = false
    private var topLevel: Int { tallStop ? 3 : 2 }
    private var startLevel = 1
    private var dragging = false
    private var visible = false
    private var heightConstraint: NSLayoutConstraint?
    private let follower = SlideFollower()
    var onSnap: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Each settle: the stop it goes to (0 peek … 3 full height).
    var onLevel: (Int) -> Void = { _ in }
    /// Height of the map the sheet covers now, following it while it moves (0 when hidden).
    var onCover: (CGFloat) -> Void = { _ in }
    /// Height of the map the sheet covers at its stop (0 when hidden), for framing.
    var onInset: (CGFloat) -> Void = { _ in }
    /// Height the compact stop must show below the grip (stats and tools), when known.
    var compactContent: () -> CGFloat = { 0 }
    /// While drawing: the height below the grip the lowest stop keeps (the tools row); nil: the handle strip only.
    var peekContent: () -> CGFloat? = { nil }
    /// While drawing: the view kept at the lowest stop (the tools row), raised to just under the
    /// handle; everything else (the name, the stats) fades away there.
    var peekView: () -> UIView? = { nil }
    private var scrollTop: NSLayoutConstraint?
    /// How far the content rises at the lowest stop while drawing: the name row's height.
    private static let PEEK_RAISE: CGFloat = GRIP_DP - 18
    func lowered() -> Bool { level == 0 }

    init(_ root: UIView, what: String = "route") {
        self.root = root; self.what = what
        super.init()
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.elevate(12); panel.isHidden = true
        skirt.backgroundColor = NativeUi.paper
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        // The handle sits at the top; the name, status and × share the row below it.
        grip.pin(bar, top: NativeSheet.HANDLE_TOP, width: 32, height: 4, centerX: true)
        close.setTitle("×", for: .normal); close.titleLabel?.font = NativeUi.buttonFont(19); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close \(what)"; close.action = { [weak self] in self?.onClose() }
        grip.pin(close, trailing: 0, width: 46, height: NativeSheet.ROW_DP)
        closeLow = close.bottomAnchor.constraint(equalTo: grip.bottomAnchor); closeLow?.isActive = true
        closeHigh = close.topAnchor.constraint(equalTo: grip.topAnchor)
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
        title.centerYAnchor.constraint(equalTo: grip.bottomAnchor, constant: -NativeSheet.ROW_DP / 2).isActive = true
        title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor).isActive = true
        let scroll = UIScrollView(); scroll.showsVerticalScrollIndicator = false
        scroll.pin(content, top: 0, leading: 16, bottom: 8, trailing: 16)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32).isActive = true
        // The content fills at least the sheet (its chart and spacer share the room).
        let fill = content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.heightAnchor, constant: -8); fill.priority = .defaultHigh; fill.isActive = true
        panel.pin(scroll, leading: 0, bottom: 0, trailing: 0)
        let top = scroll.topAnchor.constraint(equalTo: grip.bottomAnchor); top.isActive = true; scrollTop = top; self.scroll = scroll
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
    /// Heights shown at the peek, compact and expanded stops.
    private func stops() -> [CGFloat] {
        let h = inner()
        // At least the stats and tools as laid out, at most half the screen.
        let compact = min(max(NativeSheet.COMPACT_DP, NativeSheet.GRIP_DP + compactContent()), (h * 0.5).rounded())
        let expanded = min(h - 80, max(compact + 80, (h * 0.64).rounded()))
        let peek = peekContent().map { NativeSheet.GRIP_DP - NativeSheet.PEEK_RAISE + $0 } ?? SheetMotion.strip
        return tallStop ? [peek, compact, expanded, max(expanded + 24, h - NativeSheet.TALL_GAP)] : [peek, compact, expanded]
    }
    private func laidOut() -> CGFloat { heightConstraint?.constant ?? NativeSheet.COMPACT_DP }
    private func drawnShift() -> CGFloat { (panel.layer.presentation() ?? panel.layer).affineTransform().ty }
    private func shown() -> CGFloat { panel.isHidden ? 0 : max(0, laidOut() - drawnShift()) }
    private func height(_ h: CGFloat) { if heightConstraint?.constant != h { heightConstraint?.constant = h; root.layoutIfNeeded() } }
    private func shift(_ ty: CGFloat) { panel.transform = CGAffineTransform(translationX: 0, y: ty) }
    private func coverNow(_ ty: CGFloat) { onCover(panel.isHidden ? 0 : max(0, laidOut() - ty)) }
    func expanded() -> Bool { level >= 2 }
    /// Back to the top of the bar's content.
    func scrollToTop() { scroll?.setContentOffset(.zero, animated: true) }
    /// Height shown at the current stop, once settled.
    func restHeight() -> CGFloat { stops()[level.coerceIn(0, stops().count - 1)] }
    /// At the full-height stop (`tallStop`).
    func tall() -> Bool { tallStop && level == 3 }
    /// Applies the current stop again (map size and cover).
    func refresh() { settle(level, animate: false) }
    func show(_ value: Bool) {
        if visible == value { return }
        visible = value
        if value {
            // Slides up from below the screen to compact.
            panel.layer.removeAllAnimations(); level = 1
            let st = stops(); height(st[1]); shift(st[1]); panel.isHidden = false
            root.bringSubviewToFront(panel); for v in root.subviews where v is PassThroughView || v.tag == NativeSheet.FRONT { root.bringSubviewToFront(v) }
            onSnap(false); placeHeader(); settle(1)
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
        level = next.coerceIn(0, topLevel)
        guard visible else { return }
        onLevel(level)
        let st = stops(), target = st[level], from = shown()
        onInset(target)
        placeHeader()
        lowStop(level == 0)
        panel.layer.removeAllAnimations()
        func go(_ ty: CGFloat, _ end: (() -> Void)? = nil) {
            if !animate { follower.stop(); shift(ty); coverNow(ty); end?(); return }
            SheetMotion.slide(panel, to: ty, follower: follower, follow: { [weak self] t in self?.coverNow(t) }, end: end)
        }
        // Below expanded the bar is laid out compact; the peek is compact slid down to the name row.
        // Expanded and full height are laid out at their own height.
        let lay = level >= 2 ? st[level] : st[1]
        let rest = lay - target, now = level
        if laidOut() > lay && from > target + 1 {
            // Down from a taller stop: slid down while still tall, then laid out at this stop.
            go(laidOut() - target) { [weak self] in
                guard let self = self, !self.dragging, self.level == now || (now < 2 && self.level < 2) else { return }
                self.height(lay); self.shift(rest); self.onSnap(self.level >= 2); self.coverNow(rest)
            }
        } else if level >= 2 {
            // Up to expanded: laid out tall at once (the chart shows), slid up from where it was.
            height(lay); onSnap(true); shift(lay - from); go(0)
        } else {
            // Compact or peek: laid out compact, slid into place.
            height(lay); onSnap(false); shift(lay - from); go(rest)
        }
    }
    /// The lowest stop shows no text: the handle only, or while drawing the tools row alone,
    /// raised to just under the handle. (Below the stop the sheet runs on under the home bar,
    /// where the name and stats would otherwise show.)
    private func lowStop(_ low: Bool) {
        SheetMotion.stripHeader([close, title, status, backArrow] + (asideView.map { [$0] } ?? []), hidden: low)
        let keep = peekContent() != nil ? peekView() : nil
        if let k = keep { SheetMotion.stripHeader(content.arrangedSubviews.filter { $0 !== k }, hidden: low); if let s = scroll { SheetMotion.stripHeader([s], hidden: false) } }
        else { if let s = scroll { SheetMotion.stripHeader([s], hidden: low) }; SheetMotion.stripHeader(content.arrangedSubviews, hidden: false) }
        let raise = low && keep != nil ? -NativeSheet.PEEK_RAISE : 0
        if scrollTop?.constant != raise {
            scrollTop?.constant = raise
            if panel.window != nil { UIView.animate(withDuration: SheetMotion.slideTime) { self.panel.layoutIfNeeded() } }
        }
    }
    /// Tapping the low sheet's name: renames the route.
    var onRename: (() -> Void)?
    @objc private func tapGrip(_ g: UITapGestureRecognizer) {
        // A tap on the name renames; elsewhere on the grip row it resizes.
        if renameAt(g.location(in: panel)) { return }
        settle(level == 1 ? 2 : 1)
    }
    /// Renames when [p] (in the panel) is on the name: its whole row's height, from just left
    /// of it to a little past its end (at least 120 pt, so a short name is easy to hit), never
    /// over the ×. A finger that moves a little while tapping starts the drag instead of the
    /// tap, so the drag's end asks here too (pan below).
    private func renameAt(_ p: CGPoint) -> Bool {
        guard let rename = onRename, !title.isHidden, level > 0 else { return false }
        let f = title.frame, used = min(f.width, title.intrinsicContentSize.width)
        let end = min(max(f.minX + used + 16, f.minX + 120), close.frame.minX)
        guard abs(p.y - f.midY) <= NativeSheet.ROW_DP / 2, p.x >= f.minX - 10, p.x <= end else { return false }
        rename(); return true
    }
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let st = stops()
        switch g.state {
        case .began:
            // Caught mid-slide: it stays where it is drawn. Laid out tall while dragged.
            let now = shown()
            dragging = true; startLevel = level; follower.stop(); panel.layer.removeAllAnimations()
            // Pulled up from the lowest stop: the name and stats come back as it rises.
            if level == 0 { lowStop(false) }
            let top = st[st.count - 1]; height(top); shift(top - now)
        case .changed:
            let top = st[st.count - 1]
            let ty = (top - (st[startLevel] - g.translation(in: root).y)).coerceIn(0, top - st[0])
            shift(ty); coverNow(ty)
        case .ended, .cancelled, .failed:
            if !dragging { return }
            dragging = false
            if g.state != .ended { settle(level); return }
            // Hardly moved: a tap on the name that the drag caught first.
            let t = g.translation(in: root)
            if hypot(t.x, t.y) < 10 && renameAt(g.location(in: panel)) { settle(startLevel); return }
            settle(SheetMotion.release(st, shown: shown(), speed: -g.velocity(in: root).y, moved: -g.translation(in: root).y, level: startLevel, closable: false))
        default: break
        }
    }
    /// The status changed (its width): the header makes room again.
    func statusChanged() { placeHeader() }
    /// The same at both stops: name at the start, status small before the ×.
    private func placeHeader() {
        if title.isHidden == titled { title.isHidden = !titled }
        if status.superview !== panel || lowConstraints.isEmpty {
            status.removeFromSuperview(); panel.pin(status)
            NSLayoutConstraint.deactivate(lowConstraints)
            lowConstraints = [status.centerYAnchor.constraint(equalTo: close.centerYAnchor),
                              status.trailingAnchor.constraint(equalTo: close.leadingAnchor),
                              title.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -8)]
            NSLayoutConstraint.activate(lowConstraints)
        }
        grip.accessibilityLabel = (titled ? "\(titleName ?? ""). " : "") + "Resize \(what) panel · " + (level == 3 ? "full height" : level == 2 ? "expanded" : level == 1 ? "compact" : "lowered")
    }
    private var titleName: String?
    /// Sets the name; blank or the default shows a grey "Untitled route".
    func setTitle(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let untitled = trimmed.isEmpty || trimmed == "Untitled route"
        let text = untitled ? "Untitled route" : trimmed
        if titleName != text {
            titleName = text
            let s = NSMutableAttributedString(string: text, attributes: [.font: NativeUi.font(16, bold: !untitled), .foregroundColor: untitled ? NativeUi.muted : NativeUi.ink])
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
