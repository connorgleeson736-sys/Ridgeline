import UIKit

/// One-off hints (Tips.kt): each is shown once, at the moment it helps, then never again
/// ("Got it", or doing the thing it describes, puts it away for good).
enum Tips {
    static let route = "route", press = "press"
    /// Days the app has been opened on, before the press-and-hold tip shows.
    private static let pressAfterDays = 3
    private static let prefs = UserDefaults(suiteName: "tips") ?? .standard
    private static weak var showing: UIView?
    private static var showingKey = ""
    static func seen(_ key: String) -> Bool { prefs.bool(forKey: key) }
    /// Puts a tip away without showing it (the person already did what it describes).
    static func done(_ key: String) { if !seen(key) { prefs.set(true, forKey: key) }; if showing != nil && showingKey == key { hide() } }
    /// Counts the days the app is opened on (for the press-and-hold tip).
    static func opened() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date()); var days = prefs.stringArray(forKey: "days") ?? []
        if !days.contains(today) && days.count < pressAfterDays { days.append(today); prefs.set(days, forKey: "days") }
    }
    static var pressDue: Bool { !seen(press) && (prefs.stringArray(forKey: "days") ?? []).count >= pressAfterDays }
    /// Forgets that a tip was shown (the screenshot tests' "-tip press").
    static func reset(_ key: String) { prefs.removeObject(forKey: key) }
    /// Shows tip [key] once in [host]: [top] pt below its top, or centred when nil.
    static func once(_ host: UIView, _ key: String, _ title: String, _ body: String, top: CGFloat?) {
        if seen(key) || showing != nil { return }
        prefs.set(true, forKey: key)
        let card = UIControl(); card.backgroundColor = NativeUi.ink; card.layer.cornerRadius = 12; card.elevate(12)
        let heading = NativeUi.text(title, 13.5, color: NativeUi.onInk, bold: true)
        let words = NativeUi.text(body, 13, color: NativeUi.onInk)
        let ok = NativeUi.text("Got it", 13.5, color: NativeUi.tipLink, bold: true); ok.textAlignment = .right
        let stack = UIStackView(arrangedSubviews: [heading, words, ok]); stack.axis = .vertical; stack.isUserInteractionEnabled = false
        stack.setCustomSpacing(2, after: heading); stack.setCustomSpacing(8, after: words)
        card.pin(stack, top: 11, leading: 14, bottom: 11, trailing: 14)
        card.isAccessibilityElement = true; card.accessibilityLabel = "\(title). \(body)"; card.accessibilityHint = "Hides this tip"; card.accessibilityTraits = .button
        card.addAction(UIAction { _ in hide() }, for: .touchUpInside)
        host.addSubview(card); card.translatesAutoresizingMaskIntoConstraints = false
        let width = card.widthAnchor.constraint(equalToConstant: 280); width.priority = .defaultHigh
        var c = [width, card.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -48), card.centerXAnchor.constraint(equalTo: host.centerXAnchor)]
        if let top = top { c.append(card.topAnchor.constraint(equalTo: host.topAnchor, constant: top)) } else { c.append(card.centerYAnchor.constraint(equalTo: host.centerYAnchor)) }
        NSLayoutConstraint.activate(c)
        showing = card; showingKey = key
        card.alpha = 0; card.transform = CGAffineTransform(translationX: 0, y: 6)
        UIView.animate(withDuration: 0.22) { card.alpha = 1; card.transform = .identity }
    }
    /// Puts [key]'s tip away if it is the one showing.
    static func hide(_ key: String) { if showing != nil && showingKey == key { hide() } }
    static func hide() {
        guard let v = showing else { return }
        showing = nil
        UIView.animate(withDuration: 0.16, animations: { v.alpha = 0 }) { _ in v.removeFromSuperview() }
    }
}
