import UIKit

/// The app's colours and basic controls (NativeUi.kt): Android's paper, ink and orange,
/// light and dark following the phone. Sizes are Android's (1 dp = 1 pt).
enum NativeUi {
    static func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) -> UIColor {
        UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
    /// An Android ARGB colour.
    static func argb(_ v: Int32) -> UIColor {
        let u = UInt32(bitPattern: v)
        return rgb(Int((u >> 16) & 255), Int((u >> 8) & 255), Int(u & 255), Int(u >> 24))
    }
    private static func dynamic(_ light: UIColor, _ dark: UIColor) -> UIColor { UIColor { $0.userInterfaceStyle == .dark ? dark : light } }
    static let paper = dynamic(rgb(250, 250, 250), rgb(24, 25, 28))
    static let ink = dynamic(rgb(34, 37, 42), rgb(230, 232, 235))
    static let muted = dynamic(rgb(98, 103, 111), rgb(154, 160, 168))
    /// The accent (signal red): ticks, progress, highlights.
    static let orange = rgb(224, 62, 45)
    static let line = dynamic(rgb(216, 219, 224), rgb(60, 64, 71))
    /// Buttons, fields and map controls.
    static let surface = dynamic(.white, rgb(36, 38, 42))
    /// Chips, tabs, the search field and thumbnails.
    static let chip = dynamic(rgb(236, 238, 241), rgb(44, 47, 52))
    /// Notes over the map (status, credits, hints).
    static let glass = dynamic(rgb(255, 255, 255, 235), rgb(28, 29, 32, 235))
    /// Text on a filled (ink) control.
    static let onInk = dynamic(.white, rgb(22, 23, 26))
    /// Orange text links.
    static let link = dynamic(rgb(194, 51, 31), rgb(240, 103, 90))
    /// A link on an ink card (tips): the card is pale in the dark theme.
    static let tipLink = dynamic(rgb(240, 160, 112), rgb(178, 46, 28))
    /// Green text links (DOC alerts, resets).
    static let greenLink = dynamic(rgb(58, 110, 76), rgb(126, 196, 146))
    static let hint = dynamic(rgb(138, 143, 151), rgb(128, 134, 142))
    static let detail = dynamic(rgb(123, 128, 136), rgb(150, 156, 164))
    /// The drag handle on bottom bars.
    static let grip = dynamic(rgb(141, 145, 152), rgb(110, 115, 123))

    /// The phone's text size (Settings > Display > Text Size), up to a quarter larger: the sheets' rows
    /// and buttons hold that; the accessibility sizes past it did not fit. Read once at launch.
    static let textScale: CGFloat = min(1.25, max(1, UIFontMetrics(forTextStyle: .body).scaledValue(for: 100) / 100))

    /// Android's typeface, Roboto (bundled in Fonts/, SIL Open Font License), so text measures
    /// and looks as on Android; the system font only if a file is missing.
    static func font(_ size: CGFloat, bold: Bool = false) -> UIFont {
        let s = size * textScale
        return UIFont(name: bold ? "Roboto-Bold" : "Roboto-Regular", size: s) ?? .systemFont(ofSize: s, weight: bold ? .bold : .regular)
    }
    /// Android's Button text: medium weight (its textAppearanceButton), not regular.
    static func buttonFont(_ size: CGFloat) -> UIFont { let s = size * textScale; return UIFont(name: "Roboto-Medium", size: s) ?? .systemFont(ofSize: s, weight: .medium) }
    static func text(_ value: String, _ size: CGFloat = 13, color: UIColor = ink, bold: Bool = false) -> UILabel {
        let l = UILabel(); l.text = value; l.font = font(size, bold: bold); l.textColor = color; l.numberOfLines = 0
        return l
    }
    static func heading(_ value: String) -> UILabel { text(value, 19, bold: true) }
    /// Android's rounded button: white (or ink when [primary]) with a thin line, 44 tall.
    static func button(_ title: String, primary: Bool = false, _ action: @escaping () -> Void) -> UIButton {
        let b = ActionButton(type: .system)
        b.setTitle(title, for: .normal); b.titleLabel?.font = buttonFont(12)
        b.setTitleColor(primary ? onInk : ink, for: .normal)
        b.backgroundColor = primary ? ink : surface
        b.layer.cornerRadius = 7; b.layer.borderWidth = 1; b.layer.borderColor = line.cgColor
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 9, bottom: 0, right: 9)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.action = action
        return b
    }
    /// A thin chevron (back, previous or next): crisper and better placed than a "‹" character.
    static func chevron(_ left: Bool, _ size: CGFloat = 13) -> UIImage? {
        UIImage(systemName: left ? "chevron.left" : "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }
    /// Back: a dark arrow, with a page's name only where one is given (Te Araroa's sections).
    static func back(_ b: UIButton, _ title: String, to page: String = "") {
        b.setTitle(title, for: .normal); b.titleLabel?.font = buttonFont(14); b.setTitleColor(ink, for: .normal)
        b.setImage(UIImage(systemName: "arrow.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal); b.tintColor = ink
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: title.isEmpty ? 10 : 16)
        b.titleEdgeInsets = UIEdgeInsets(top: 0, left: title.isEmpty ? 0 : 6, bottom: 0, right: title.isEmpty ? 0 : -6)
        b.titleLabel?.lineBreakMode = .byTruncatingTail; b.accessibilityLabel = "Back" + ((page.isEmpty ? title : page).isEmpty ? "" : " to \(page.isEmpty ? title : page)")
    }
    /// When, in a few words: "just now", "5 min ago", "3 h ago" (within a day), "yesterday",
    /// "3 days ago" (within a week), "2 Nov", "2 Mar 2025".
    static func ago(_ millis: Int64, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        let cal = Calendar.current
        let then = Date(timeIntervalSince1970: Double(millis) / 1000), today = Date(timeIntervalSince1970: Double(now) / 1000)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: then), to: cal.startOfDay(for: today)).day ?? 0
        let minutes = Int((now - millis) / 60_000)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 24 * 60 && days <= 1 { return "\(minutes / 60) h ago" }
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        if days < 7 { return "\(days) days ago" }
        let f = DateFormatter(); f.locale = .current
        f.setLocalizedDateFormatFromTemplate(cal.component(.year, from: then) == cal.component(.year, from: today) ? "dMMM" : "dMMMyyyy")
        return f.string(from: then)
    }
    /// The empty lists' line icons.
    enum EmptyIcon { case route, map }
    /// An empty list's note: a grey line icon, a title, a line on what goes here and a button to start.
    static func emptyState(_ icon: EmptyIcon, _ title: String, _ body: String, _ action: String, _ start: @escaping () -> Void) -> UIView {
        let art = DrawnView { c, b in
            let u = b.width / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.minX + x * u, y: b.minY + y * u) }
            c.setStrokeColor(dynamic(rgb(163, 170, 177), rgb(120, 126, 134)).cgColor); c.setLineWidth(1.6 * u); c.setLineCap(.round); c.setLineJoin(.round)
            switch icon {
            case .route:
                c.strokeEllipse(in: CGRect(x: b.minX + 3 * u, y: b.minY + 16 * u, width: 4 * u, height: 4 * u))
                c.strokeEllipse(in: CGRect(x: b.minX + 17 * u, y: b.minY + 4 * u, width: 4 * u, height: 4 * u))
                c.move(to: p(7, 18)); c.addLine(to: p(13, 18))
                c.addArc(center: p(13, 15), radius: 3 * u, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
                c.addLine(to: p(11, 12))
                c.addArc(center: p(11, 9), radius: 3 * u, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
                c.addLine(to: p(17, 6))
            case .map:
                c.addLines(between: [p(3, 6), p(9, 4), p(15, 6), p(21, 4), p(21, 18), p(15, 20), p(9, 18), p(3, 20)]); c.closePath()
                c.move(to: p(9, 4)); c.addLine(to: p(9, 18)); c.move(to: p(15, 6)); c.addLine(to: p(15, 20))
            }
            c.strokePath()
        }
        art.isAccessibilityElement = false
        let heading = text(title, 14.5, bold: true); heading.textAlignment = .center
        let note = text(body, 12.5, color: muted); note.textAlignment = .center
        let button = self.button("＋  " + action, start); button.titleLabel?.font = font(12.5, bold: true)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        let stack = UIStackView(arrangedSubviews: [art, heading, note, button]); stack.axis = .vertical; stack.alignment = .center
        stack.setCustomSpacing(10, after: art); stack.setCustomSpacing(5, after: heading); stack.setCustomSpacing(14, after: note)
        art.widthAnchor.constraint(equalToConstant: 40).isActive = true; art.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let wrap = UIView(); wrap.pin(stack, top: 26, leading: 10, bottom: 16, trailing: 10)
        for l in [heading, note] { l.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return wrap
    }
    static func column(spacing: CGFloat = 0) -> UIStackView {
        let s = UIStackView(); s.axis = .vertical; s.spacing = spacing; s.alignment = .fill
        return s
    }
    static func row(spacing: CGFloat = 0) -> UIStackView {
        let s = UIStackView(); s.axis = .horizontal; s.spacing = spacing; s.alignment = .center
        return s
    }
    static func space(_ height: CGFloat) -> UIView { let v = UIView(); v.heightAnchor.constraint(equalToConstant: height).isActive = true; return v }
    static func divider() -> UIView {
        let wrap = UIView(), lineView = UIView()
        lineView.backgroundColor = line; lineView.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(lineView)
        NSLayoutConstraint.activate([lineView.leadingAnchor.constraint(equalTo: wrap.leadingAnchor), lineView.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                                     lineView.heightAnchor.constraint(equalToConstant: 1), lineView.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 10),
                                     lineView.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -10)])
        return wrap
    }
}

/// A button running a closure (Android's setOnClickListener).
class ActionButton: UIButton {
    var action: () -> Void = {} { didSet { removeTarget(self, action: #selector(run), for: .touchUpInside); addTarget(self, action: #selector(run), for: .touchUpInside) } }
    @objc private func run() { action() }
    /// Visible touch feedback on every control (Android's ripple).
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

/// Android's checkbox: an ink-outlined square, filled with a tick when checked.
final class CheckBox: UIControl {
    var isChecked = false { didSet { setNeedsDisplay(); accessibilityValue = isChecked ? "checked" : "not checked" } }
    var onChange: (Bool) -> Void = { _ in }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; isAccessibilityElement = true; accessibilityTraits = .button
        addTarget(self, action: #selector(tap), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize { CGSize(width: 48, height: 42) }
    @objc private func tap() { toggle() }
    func toggle() { isChecked.toggle(); onChange(isChecked) }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); setNeedsDisplay() }
    override func draw(_ rect: CGRect) {
        let box = CGRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        let path = UIBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), cornerRadius: 2)
        NativeUi.ink.setStroke(); NativeUi.ink.setFill()
        if isChecked {
            path.fill()
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: box.minX + 4, y: box.midY)); tick.addLine(to: CGPoint(x: box.minX + 7.5, y: box.maxY - 4.5)); tick.addLine(to: CGPoint(x: box.maxX - 3.5, y: box.minY + 4.5))
            tick.lineWidth = 2; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NativeUi.onInk.setStroke(); tick.stroke()
        } else { path.lineWidth = 2; path.stroke() }
    }
}

/// A small circular progress ring: a pale track and an accent arc that fills clockwise.
final class ProgressRing: UIView {
    var fraction: CGFloat = 0 { didSet { let c = min(1, max(0, fraction)); if c != fraction { fraction = c }; if oldValue != fraction { setNeedsDisplay() } } }
    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .clear; isOpaque = false }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        let box = bounds.insetBy(dx: 2.5, dy: 2.5)
        let track = UIBezierPath(ovalIn: box); track.lineWidth = 3; NativeUi.line.setStroke(); track.stroke()
        guard fraction > 0 else { return }
        let c = CGPoint(x: box.midX, y: box.midY), r = min(box.width, box.height) / 2
        let arc = UIBezierPath(arcCenter: c, radius: r, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * fraction, clockwise: true)
        arc.lineWidth = 3; arc.lineCapStyle = .round; NativeUi.orange.setStroke(); arc.stroke()
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); setNeedsDisplay() }
}

/// A view drawn by a closure (Android's custom Drawables).
final class DrawnView: UIView {
    private let paint: (CGContext, CGRect) -> Void
    init(_ paint: @escaping (CGContext, CGRect) -> Void) { self.paint = paint; super.init(frame: .zero); backgroundColor = .clear; isOpaque = false }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) { if let c = UIGraphicsGetCurrentContext() { paint(c, bounds) } }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); setNeedsDisplay() }
}

extension UIView {
    /// Adds [child] pinned by the given edges (Android's FrameLayout gravity and margins).
    @discardableResult func pin(_ child: UIView, top: CGFloat? = nil, leading: CGFloat? = nil, bottom: CGFloat? = nil, trailing: CGFloat? = nil,
                                width: CGFloat? = nil, height: CGFloat? = nil, centerX: Bool = false, guide: UILayoutGuide? = nil) -> UIView {
        child.translatesAutoresizingMaskIntoConstraints = false
        if child.superview !== self { addSubview(child) }
        let g = guide
        var c: [NSLayoutConstraint] = []
        if let v = top { c.append(child.topAnchor.constraint(equalTo: g?.topAnchor ?? topAnchor, constant: v)) }
        if let v = leading { c.append(child.leadingAnchor.constraint(equalTo: g?.leadingAnchor ?? leadingAnchor, constant: v)) }
        if let v = bottom { c.append(child.bottomAnchor.constraint(equalTo: g?.bottomAnchor ?? bottomAnchor, constant: -v)) }
        if let v = trailing { c.append(child.trailingAnchor.constraint(equalTo: g?.trailingAnchor ?? trailingAnchor, constant: -v)) }
        if let v = width { c.append(child.widthAnchor.constraint(equalToConstant: v)) }
        if let v = height { c.append(child.heightAnchor.constraint(equalToConstant: v)) }
        if centerX { c.append(child.centerXAnchor.constraint(equalTo: g?.centerXAnchor ?? centerXAnchor)) }
        NSLayoutConstraint.activate(c)
        return child
    }
    /// Android's elevation: a soft shadow under the control.
    func elevate(_ dp: CGFloat) {
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.22
        layer.shadowRadius = dp; layer.shadowOffset = CGSize(width: 0, height: dp * 0.5)
    }
}

/// Reports a view's vertical slide (its on-screen transform, as drawn) on every frame of an
/// animation, as Android's animator update listeners do: the map follows a bar as it
/// slides instead of jumping to where it will stop.
final class SlideFollower: NSObject {
    private var link: CADisplayLink?
    private var end: CFTimeInterval = 0
    private weak var view: UIView?
    private var report: (CGFloat) -> Void = { _ in }
    func follow(_ view: UIView, for duration: TimeInterval, _ report: @escaping (CGFloat) -> Void) {
        link?.invalidate()
        self.view = view; self.report = report; end = CACurrentMediaTime() + duration + 0.03
        let l = CADisplayLink(target: self, selector: #selector(tick)); l.add(to: .main, forMode: .common); link = l
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func tick() {
        guard let v = view else { stop(); return }
        if CACurrentMediaTime() >= end { stop(); report(v.transform.ty); return }
        report((v.layer.presentation() ?? v.layer).affineTransform().ty)
    }
}
