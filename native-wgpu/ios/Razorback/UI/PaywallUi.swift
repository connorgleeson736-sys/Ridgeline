import UIKit

/// The paywall (PaywallUi.kt; the whole app is a subscription): a 3D map at the top, what the
/// app does, the plans with the App Store's prices (yearly first, with its free trial), the
/// button, and the terms Apple requires beside it, with Terms of Use and Privacy links.
final class PaywallUi: UIView {
    var onBuy: (SubscriptionPlans.Plan) -> Void = { _ in }
    var onRestore: () -> Void = {}
    var onRetry: () -> Void = {}
    /// On screen and not fading out.
    var showing: Bool { superview != nil && !hiding }
    /// Covers the map, or has just begun to leave it.
    var onCover: (Bool) -> Void = { _ in }
    private var hiding = false

    static let overlap: CGFloat = 96
    static let privacy = "https://razorbackmaps.co.nz/about/#privacy"
    /// Apple's standard licence agreement (the App Store's Terms of Use for apps).
    static let terms = "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"

    private var plans: [SubscriptionPlans.Plan]?
    private var selected = 0
    private var failed = false
    /// A purchase or restore is with the App Store: the buttons wait, and say so.
    private var busy = false
    private var restoreButton: UIButton?

    private let scroll = UIScrollView()
    private let hero = UIImageView(image: UIImage(named: "paywall_hero"))
    private var heroHeight: NSLayoutConstraint!
    private let content = NativeUi.column()
    private let planBox = NativeUi.column(spacing: 10)
    private let note = NativeUi.text("", 13, color: NativeUi.link)
    private let button = ActionButton(type: .custom)
    /// Every plan's terms laid on top of each other, only the selected one shown: the box is
    /// as tall as the longest, so picking another plan doesn't move the page.
    private let termsBox = UIView()
    /// The map's foot fading into the page (light or dark).
    private let fade = GradientView([])

    init() {
        super.init(frame: .zero)
        backgroundColor = NativeUi.paper
        hero.contentMode = .scaleAspectFill; hero.clipsToBounds = true; hero.isAccessibilityElement = false
        fade.isUserInteractionEnabled = false
        if let g = fade.layer as? CAGradientLayer { g.startPoint = CGPoint(x: 0.5, y: 0); g.endPoint = CGPoint(x: 0.5, y: 1) }
        hero.pin(fade, top: 0, leading: 0, bottom: 0, trailing: 0)

        // The logo and name.
        let logo = UIImageView(image: UIImage(named: "paywall_logo")); logo.layer.cornerRadius = 16; logo.clipsToBounds = true; logo.isAccessibilityElement = false
        logo.widthAnchor.constraint(equalToConstant: 64).isActive = true; logo.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let name = NativeUi.text("Razorback Maps", 26, bold: true); name.numberOfLines = 1
        let brand = NativeUi.row(spacing: 14); brand.alignment = .center
        brand.addArrangedSubview(logo); brand.addArrangedSubview(name)
        content.addArrangedSubview(brand)
        content.setCustomSpacing(20, after: brand)
        for (kind, words) in [(0, "3D topo maps of all of Aotearoa New Zealand"), (1, "Offline maps for when there's no signal"),
                              (2, "Every DOC track, hut and route, with elevation"), (3, "Mountain weather, avalanche danger and Te Araroa")] {
            let row = NativeUi.row(spacing: 12); row.alignment = .top
            let icon = PaywallUi.icon(kind); icon.widthAnchor.constraint(equalToConstant: 22).isActive = true; icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            row.addArrangedSubview(icon); row.addArrangedSubview(NativeUi.text(words, 15))
            content.addArrangedSubview(row); content.setCustomSpacing(11, after: row)
        }
        content.addArrangedSubview(NativeUi.space(8))
        content.addArrangedSubview(planBox)
        note.textAlignment = .center; note.isHidden = true
        content.addArrangedSubview(note)
        content.setCustomSpacing(8, after: planBox); content.setCustomSpacing(8, after: note)
        button.titleLabel?.font = NativeUi.font(17, bold: true); button.setTitleColor(.white, for: .normal)
        button.backgroundColor = NativeUi.orange; button.layer.cornerRadius = 14
        button.heightAnchor.constraint(equalToConstant: 54).isActive = true
        button.action = { [weak self] in self?.press() }
        content.addArrangedSubview(button)
        content.setCustomSpacing(10, after: button)
        content.addArrangedSubview(termsBox)
        let links = NativeUi.row(spacing: 4); links.alignment = .center
        for (words, action) in [("Restore purchase", { [weak self] in self?.setNote(nil); self?.onRestore() }),
                                ("Terms of Use", { PaywallUi.open(PaywallUi.terms) }),
                                ("Privacy", { PaywallUi.open(PaywallUi.privacy) })] as [(String, () -> Void)] {
            let b = ActionButton(type: .custom); b.setTitle(words, for: .normal); b.setTitleColor(NativeUi.ink, for: .normal)
            b.titleLabel?.font = NativeUi.buttonFont(13); b.contentEdgeInsets = UIEdgeInsets(top: 10, left: 9, bottom: 10, right: 9); b.action = action
            links.addArrangedSubview(b)
            if words == "Restore purchase" { restoreButton = b }
        }
        let linksWrap = UIView(); linksWrap.addSubview(links); links.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([links.topAnchor.constraint(equalTo: linksWrap.topAnchor, constant: 2), links.bottomAnchor.constraint(equalTo: linksWrap.bottomAnchor),
                                     links.centerXAnchor.constraint(equalTo: linksWrap.centerXAnchor)])
        content.addArrangedSubview(linksWrap)

        // The map above, the content overlapping its faded foot; the content sits at the foot
        // of the screen, the map filling what it leaves (at least 220 pt).
        scroll.showsVerticalScrollIndicator = false; scroll.alwaysBounceVertical = false; scroll.contentInsetAdjustmentBehavior = .never
        pin(scroll, top: 0, leading: 0, bottom: 0, trailing: 0)
        let column = UIView()
        scroll.addSubview(column); column.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(hero); hero.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(content); content.translatesAutoresizingMaskIntoConstraints = false
        heroHeight = hero.heightAnchor.constraint(equalToConstant: 300)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            hero.topAnchor.constraint(equalTo: column.topAnchor), hero.leadingAnchor.constraint(equalTo: column.leadingAnchor), hero.trailingAnchor.constraint(equalTo: column.trailingAnchor), heroHeight,
            content.topAnchor.constraint(equalTo: hero.bottomAnchor, constant: -PaywallUi.overlap),
            content.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: 24), content.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: -24),
            content.bottomAnchor.constraint(equalTo: column.bottomAnchor, constant: -22),
        ])
        render()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Layer colours (CGColor) don't follow light and dark by themselves: set again on a change.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { render() }
    }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { render() } }
    private func cg(_ c: UIColor) -> CGColor { c.resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = content.systemLayoutSizeFitting(CGSize(width: bounds.width - 48, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let want = max(220, bounds.height - safeAreaInsets.bottom - h - 22 + PaywallUi.overlap)
        if bounds.height > 0, abs(heroHeight.constant - want) > 0.5 { heroHeight.constant = want; setNeedsLayout() }
    }

    func show(in root: UIView) {
        if showing { return }
        defer { onCover(true) }
        // Shown again during the hide's fade: the fade stops, and its completion leaves the view.
        hiding = false; layer.removeAllAnimations(); alpha = 1
        if superview != nil { root.bringSubviewToFront(self); return }
        root.pin(self, top: 0, leading: 0, bottom: 0, trailing: 0)
        // In front of every bar and panel.
        layer.zPosition = 1000; root.bringSubviewToFront(self)
    }
    func hide() {
        guard showing else { return }
        hiding = true; onCover(false)
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in
            guard self.hiding else { return }
            self.hiding = false; self.removeFromSuperview(); self.alpha = 1
        }
    }

    /// The App Store's plans (nil: they couldn't be loaded).
    func setPlans(_ list: [SubscriptionPlans.Plan]?) {
        failed = list == nil; plans = list
        if let l = list { selected = l.firstIndex { $0.id == SubscriptionPlans.yearly } ?? 0 }
        render()
    }
    func setNote(_ text: String?) { note.text = text; note.isHidden = text?.isEmpty ?? true }
    func setBusy(_ on: Bool) {
        if busy == on { return }
        busy = on; restoreButton?.isEnabled = !on; restoreButton?.alpha = on ? 0.5 : 1
        render()
    }

    private func press() {
        if busy { return }
        if let l = plans, selected < l.count { onBuy(l[selected]) }
        else if failed { failed = false; setNote(nil); render(); onRetry() }
    }

    private func render() {
        let paper = NativeUi.paper.resolvedColor(with: traitCollection)
        (fade.layer as? CAGradientLayer)?.colors = [UIColor.black.withAlphaComponent(0.2), .clear, .clear, paper.withAlphaComponent(0.6), paper].map { $0.cgColor }
        planBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        termsBox.subviews.forEach { $0.removeFromSuperview() }
        if let list = plans {
            let save = SubscriptionPlans.saving(list)
            for (i, p) in list.enumerated() {
                planBox.addArrangedSubview(row(p, i == selected, p.id == SubscriptionPlans.yearly ? save.map { "SAVE \($0)%" } : nil) { [weak self] in if self?.busy == false { self?.selected = i; self?.render() } })
            }
            button.setTitle(busy ? "Opening the App Store…" : selected < list.count ? list[selected].button : "Subscribe", for: .normal); button.alpha = busy ? 0.6 : 1
            for (i, p) in list.enumerated() {
                let t = NativeUi.text(p.terms, 12, color: NativeUi.muted); t.textAlignment = .center
                t.alpha = i == selected ? 1 : 0; t.isAccessibilityElement = i == selected
                termsBox.addSubview(t); t.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([t.topAnchor.constraint(equalTo: termsBox.topAnchor), t.leadingAnchor.constraint(equalTo: termsBox.leadingAnchor),
                                             t.trailingAnchor.constraint(equalTo: termsBox.trailingAnchor), t.bottomAnchor.constraint(lessThanOrEqualTo: termsBox.bottomAnchor)])
            }
        } else if failed {
            let l = NativeUi.text("Prices couldn't load. Check your connection and try again.", 14, color: NativeUi.muted); l.textAlignment = .center
            let wrap = UIView(); wrap.pin(l, top: 18, leading: 0, bottom: 18, trailing: 0); planBox.addArrangedSubview(wrap)
            button.setTitle("Try again", for: .normal); button.alpha = 1
        } else {
            let spin = UIActivityIndicatorView(style: .medium); spin.startAnimating()
            let wrap = UIView(); wrap.addSubview(spin); spin.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([spin.centerXAnchor.constraint(equalTo: wrap.centerXAnchor), spin.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 24), spin.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -24)])
            planBox.addArrangedSubview(wrap)
            button.setTitle("Loading prices…", for: .normal); button.alpha = 0.6
        }
        setNeedsLayout()
    }

    private func row(_ p: SubscriptionPlans.Plan, _ on: Bool, _ badge: String?, _ pick: @escaping () -> Void) -> UIView {
        let box = TapRow(pick)
        // The border on a view behind the content (a layer's own border is drawn over its
        // subviews, and would cross the badge).
        let frame = UIView(); frame.isUserInteractionEnabled = false
        frame.backgroundColor = NativeUi.surface; frame.layer.cornerRadius = 14
        frame.layer.borderWidth = on ? 2 : 1.5; frame.layer.borderColor = cg(on ? NativeUi.orange : NativeUi.line)
        box.pin(frame, top: 0, leading: 0, bottom: 0, trailing: 0)
        box.isAccessibilityElement = true; box.accessibilityLabel = "\(p.name), \(p.price), \(p.detail)"; box.accessibilityTraits = on ? [.button, .selected] : .button
        box.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        let radio = DrawnView { c, b in
            c.setStrokeColor((on ? NativeUi.orange : NativeUi.line).resolvedColor(with: UITraitCollection.current).cgColor)
            let w: CGFloat = on ? 6 : 2; c.setLineWidth(w); c.strokeEllipse(in: b.insetBy(dx: w / 2, dy: w / 2))
        }
        radio.backgroundColor = .clear; radio.widthAnchor.constraint(equalToConstant: 20).isActive = true; radio.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let left = NativeUi.column(spacing: 2)
        left.addArrangedSubview(NativeUi.text(p.name, 16, bold: true)); left.addArrangedSubview(NativeUi.text(p.detail, 13, color: NativeUi.muted))
        let right = NativeUi.column(spacing: 2); right.alignment = .trailing
        right.addArrangedSubview(NativeUi.text(p.price, 16, bold: true))
        if let m = p.perMonth { right.addArrangedSubview(NativeUi.text(m, 12.5, color: NativeUi.muted)) }
        right.setContentHuggingPriority(.required, for: .horizontal); right.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = NativeUi.row(spacing: 12); line.alignment = .center; line.isUserInteractionEnabled = false
        line.addArrangedSubview(radio); line.addArrangedSubview(left); line.addArrangedSubview(right)
        box.pin(line, top: 12, leading: 16, bottom: 12, trailing: 16)
        guard let badge = badge else { return box }
        let tag = PaddedLabel(); tag.text = badge; tag.font = NativeUi.font(11.5, bold: true); tag.textColor = .white
        tag.backgroundColor = NativeUi.orange; tag.layer.cornerRadius = 8; tag.clipsToBounds = true
        tag.insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8); tag.isAccessibilityElement = false
        box.clipsToBounds = false; box.addSubview(tag); tag.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([tag.centerYAnchor.constraint(equalTo: box.topAnchor), tag.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14)])
        return box
    }

    private static func open(_ url: String) { if let u = URL(string: url) { UIApplication.shared.open(u) } }

    /// The feature list's line icons (24-unit box, the accent colour).
    private static func icon(_ kind: Int) -> UIView {
        let v = DrawnView { c, b in
            let u = b.width / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.minX + x * u, y: b.minY + y * u) }
            c.setStrokeColor(NativeUi.orange.cgColor); c.setLineWidth(2); c.setLineCap(.round); c.setLineJoin(.round)
            switch kind {
            case 0: c.addLines(between: [p(2, 20), p(9, 8), p(13, 14), p(16, 10), p(22, 20)]); c.closePath()
            case 1: c.move(to: p(12, 4)); c.addLine(to: p(12, 15)); c.addLines(between: [p(7, 10), p(12, 15), p(17, 10)]); c.move(to: p(5, 20)); c.addLine(to: p(19, 20))
            case 2: c.addLines(between: [p(3, 11), p(12, 4), p(21, 11), p(21, 20), p(3, 20)]); c.closePath(); c.addLines(between: [p(9, 20), p(9, 14), p(15, 14), p(15, 20)])
            default:
                c.addArc(center: p(7, 13), radius: 4 * u, startAngle: .pi / 2, endAngle: 1.5 * .pi, clockwise: false)
                c.addArc(center: p(11.5, 9), radius: 5 * u, startAngle: .pi * 1.11, endAngle: .pi * 1.94, clockwise: false)
                c.addArc(center: p(17, 13.5), radius: 3.5 * u, startAngle: 1.5 * .pi, endAngle: .pi / 2, clockwise: false)
                c.closePath()
            }
            c.strokePath()
        }
        v.backgroundColor = .clear; v.isAccessibilityElement = false
        return v
    }
}
