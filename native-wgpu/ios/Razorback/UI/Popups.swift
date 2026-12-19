import UIKit

/// The app's own menus, dialogs and messages (Popups.kt), in its colours and shapes, in place of
/// UIKit's (UIAlertController, action sheets): a rounded card beside the button for a menu, a
/// rounded card in the middle for a dialog, a small dark pill at the top for a message.
enum Popups {
    /// One menu choice; [danger] shows it in red below a line (Delete); [note] is a small
    /// heading that is not a choice (Download failed at 62%).
    /// [icon] draws a 22 pt symbol before the label; [divider] draws a line above it.
    struct Item {
        let label: String; let danger: Bool; let note: Bool; let action: () -> Void
        var icon: ((CGContext, CGRect) -> Void)? = nil; var divider = false; var description: String? = nil
        init(_ label: String, danger: Bool = false, note: Bool = false, _ action: @escaping () -> Void = {}) {
            self.label = label; self.danger = danger; self.note = note; self.action = action
        }
        init(_ label: String, icon: @escaping (CGContext, CGRect) -> Void, divider: Bool = false, description: String? = nil, _ action: @escaping () -> Void) {
            self.label = label; self.danger = false; self.note = false; self.action = action
            self.icon = icon; self.divider = divider; self.description = description
        }
    }
    enum Kind { case plain, primary, danger }
    /// A button at the foot of a dialog.
    struct Button {
        let label: String; let kind: Kind; let action: () -> Void
        init(_ label: String, _ kind: Kind = .plain, _ action: @escaping () -> Void = {}) { self.label = label; self.kind = kind; self.action = action }
    }
    /// An open dialog: [dismiss] closes it; [title] and [message] can change while it is open.
    final class Handle {
        let title: UILabel, message: UILabel
        fileprivate weak var cover: UIView?
        fileprivate init(_ cover: UIView, _ title: UILabel, _ message: UILabel) { self.cover = cover; self.title = title; self.message = message }
        func dismiss() { Popups.close(cover) }
    }

    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
    }

    /// A full-screen layer over everything; a tap on it outside [card] closes it (when allowed).
    private final class Cover: UIView {
        var card: UIView?; var cancelable = true; var onClose: () -> Void = {}
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard cancelable, let t = touches.first, let card else { return }
            if !card.frame.contains(t.location(in: self)) { Popups.close(self) }
        }
        override func accessibilityPerformEscape() -> Bool { if cancelable { Popups.close(self) }; return cancelable }
    }
    fileprivate static func close(_ cover: UIView?) {
        guard let cover, cover.superview != nil else { return }
        cover.endEditing(true)
        (cover as? Cover)?.onClose()
        UIView.animate(withDuration: 0.15, animations: { cover.alpha = 0 }) { _ in cover.removeFromSuperview() }
    }
    private static func cover(dim: Bool) -> Cover? {
        guard let w = window else { return nil }
        let c = Cover(frame: w.bounds)
        c.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        c.backgroundColor = dim ? UIColor.black.withAlphaComponent(0.32) : .clear
        c.accessibilityViewIsModal = true
        w.addSubview(c)
        return c
    }
    private static func card(_ radius: CGFloat, _ colour: UIColor) -> UIStackView {
        let s = NativeUi.column()
        s.backgroundColor = colour; s.layer.cornerRadius = radius; s.isLayoutMarginsRelativeArrangement = true
        s.layer.shadowColor = UIColor.black.cgColor; s.layer.shadowOpacity = 0.25; s.layer.shadowRadius = 14; s.layer.shadowOffset = CGSize(width: 0, height: 6)
        return s
    }
    private static func lineView() -> UIView {
        let v = UIView(); v.backgroundColor = NativeUi.line
        v.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
        return v
    }

    /// A menu beside [anchor]: a rounded card of choices; a tap outside closes it.
    static func menu(_ anchor: UIView, _ items: [Item], alignStart: Bool = false) {
        guard let c = cover(dim: false), let w = c.window else { return }
        let card = card(13, NativeUi.surface)
        card.layoutMargins = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        var lined = false
        for item in items {
            if item.note {
                let l = NativeUi.text(item.label, 13, color: NativeUi.orange, bold: true)
                let wrap = UIView(); wrap.pin(l, top: 8, leading: 18, bottom: 8, trailing: 22)
                card.addArrangedSubview(wrap); card.addArrangedSubview(lineView()); card.setCustomSpacing(4, after: card.arrangedSubviews.last!)
                continue
            }
            if item.danger && !lined && !card.arrangedSubviews.isEmpty {
                lined = true
                let spacer = UIView(); spacer.pin(lineView(), top: 4, leading: 0, bottom: 4, trailing: 0); card.addArrangedSubview(spacer)
            }
            if item.divider && !card.arrangedSubviews.isEmpty {
                let spacer = UIView(); spacer.pin(lineView(), top: 4, leading: 0, bottom: 4, trailing: 0); card.addArrangedSubview(spacer)
            }
            let b = ActionButton(type: .system)
            b.setTitle(item.label, for: .normal); b.titleLabel?.font = NativeUi.font(15); b.contentHorizontalAlignment = .leading
            if let d = item.description { b.accessibilityLabel = d }
            if let draw = item.icon {
                let icon = DrawnView(draw); icon.isUserInteractionEnabled = false
                b.pin(icon, leading: 16, width: 22, height: 22); icon.centerYAnchor.constraint(equalTo: b.centerYAnchor).isActive = true
                b.titleEdgeInsets = UIEdgeInsets(top: 0, left: 34, bottom: 0, right: -34)
            }
            b.setTitleColor(item.danger ? NativeUi.orange : NativeUi.ink, for: .normal)
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: item.icon == nil ? 18 : 16, bottom: 0, right: item.icon == nil ? 22 : 56)
            b.heightAnchor.constraint(equalToConstant: 46).isActive = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
            b.action = { [weak c] in close(c); item.action() }
            card.addArrangedSubview(b)
        }
        c.card = card; c.addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = true
        let size = card.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        // Below the button, or above it when there is no room below; its right edge on the button's.
        let at = anchor.convert(anchor.bounds, to: w)
        let below = at.maxY + size.height + 12 < w.bounds.height - w.safeAreaInsets.bottom
        let x = max(8, min(alignStart ? at.minX : at.maxX - size.width, w.bounds.width - size.width - 8))
        let y = below ? at.maxY : max(w.safeAreaInsets.top + 8, at.minY - size.height)
        // Placed by constraints and sized by its content (a fixed frame from the estimate can be
        // taller than the rows, and the divider row then stretches into a grey band).
        card.translatesAutoresizingMaskIntoConstraints = false
        card.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: x).isActive = true
        if below { card.topAnchor.constraint(equalTo: c.topAnchor, constant: y).isActive = true }
        else { card.bottomAnchor.constraint(equalTo: c.topAnchor, constant: at.minY).isActive = true }
        c.alpha = 0; UIView.animate(withDuration: 0.12) { c.alpha = 1 }
        UIAccessibility.post(notification: .screenChanged, argument: card.arrangedSubviews.first)
    }

    /// A dialog: a rounded card in the middle with a [title], a [message] and/or a [view], and its
    /// [buttons] at the foot (the last one to the right).
    @discardableResult
    static func dialog(_ title: String?, message: String? = nil, view: UIView? = nil, buttons: [Button] = [Button("Close")],
                       cancelable: Bool = true, scroll: Bool = false) -> Handle? {
        guard let c = cover(dim: true) else { return nil }
        c.cancelable = cancelable
        let card = card(18, NativeUi.paper)
        card.layoutMargins = UIEdgeInsets(top: 18, left: 20, bottom: 12, right: 20)
        let heading = NativeUi.text(title ?? "", 17, bold: true); heading.isHidden = (title ?? "").isEmpty
        heading.accessibilityTraits = .header
        card.addArrangedSubview(heading); card.setCustomSpacing(8, after: heading)
        let words = NativeUi.text(message ?? "", 14.5); words.isHidden = (message ?? "").isEmpty
        card.addArrangedSubview(words); card.setCustomSpacing(6, after: words)
        if let view {
            view.removeFromSuperview()
            if scroll {
                let sv = UIScrollView(); sv.alwaysBounceVertical = true
                sv.pin(view, top: 0, leading: 0, bottom: 0, trailing: 0)
                view.widthAnchor.constraint(equalTo: sv.widthAnchor).isActive = true
                let h = sv.heightAnchor.constraint(equalTo: view.heightAnchor); h.priority = .defaultLow; h.isActive = true
                card.addArrangedSubview(sv)
            } else { card.addArrangedSubview(view) }
        }
        let handle = Handle(c, heading, words)
        if !buttons.isEmpty {
            let row = NativeUi.row(spacing: 8)
            row.addArrangedSubview(UIView())
            for b in buttons {
                let filled = b.kind != .plain
                let v = ActionButton(type: .system)
                v.setTitle(b.label, for: .normal); v.titleLabel?.font = NativeUi.font(14.5, bold: filled)
                v.setTitleColor(b.kind == .primary ? NativeUi.onInk : filled ? .white : NativeUi.ink, for: .normal)
                v.backgroundColor = b.kind == .primary ? NativeUi.ink : b.kind == .danger ? NativeUi.orange : .clear
                // Three buttons (Keep editing, Save draft, Discard) did not fit at 16 a side and
                // a label was cut in the middle ("Di…rd"): narrower sides, and never cut.
                let side: CGFloat = buttons.count >= 3 ? 11 : 16
                v.layer.cornerRadius = 10; v.contentEdgeInsets = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
                v.titleLabel?.lineBreakMode = .byClipping; v.titleLabel?.adjustsFontSizeToFitWidth = true; v.titleLabel?.minimumScaleFactor = 0.8
                v.setContentCompressionResistancePriority(.required, for: .horizontal)
                v.heightAnchor.constraint(equalToConstant: 42).isActive = true
                v.action = { [weak c] in close(c); b.action() }
                row.addArrangedSubview(v)
            }
            let wrap = UIView(); wrap.pin(row, top: 10, leading: 0, bottom: 0, trailing: 0)
            card.addArrangedSubview(wrap)
        }
        c.card = card
        c.pin(card, centerX: true)
        card.widthAnchor.constraint(equalToConstant: min(c.bounds.width - 40, 400)).isActive = true
        let mid = card.centerYAnchor.constraint(equalTo: c.centerYAnchor); mid.priority = .defaultHigh; mid.isActive = true
        card.bottomAnchor.constraint(lessThanOrEqualTo: c.keyboardLayoutGuide.topAnchor, constant: -16).isActive = true
        card.topAnchor.constraint(greaterThanOrEqualTo: c.safeAreaLayoutGuide.topAnchor, constant: 16).isActive = true
        if scroll { card.heightAnchor.constraint(lessThanOrEqualTo: c.heightAnchor, multiplier: 0.7).isActive = true }
        c.alpha = 0; UIView.animate(withDuration: 0.15) { c.alpha = 1 }
        UIAccessibility.post(notification: .screenChanged, argument: heading.isHidden ? words : heading)
        return handle
    }
    /// "Delete X?" and the like: Cancel and [action] (red when [danger]).
    static func confirm(_ message: String, _ action: String, danger: Bool = false, _ run: @escaping () -> Void) {
        dialog(nil, message: message, buttons: [Button("Cancel"), Button(action, danger ? .danger : .primary, run)])
    }
    /// A name to type: [initial] selected, at most [max] characters; [save] with the trimmed text.
    static func input(_ title: String, _ initial: String, max: Int, _ save: @escaping (String) -> Void) {
        let field = LimitedField(max)
        field.text = initial; field.font = NativeUi.font(15); field.textColor = NativeUi.ink
        field.backgroundColor = NativeUi.surface; field.layer.cornerRadius = 10
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true
        field.clearButtonMode = .whileEditing; field.returnKeyType = .done
        var handle: Handle?
        let done = { let t = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { save(t) } }
        field.onReturn = { handle?.dismiss(); done() }
        handle = dialog(title, view: field, buttons: [Button("Cancel"), Button("Save", .primary, done)])
        DispatchQueue.main.async { field.becomeFirstResponder(); field.selectAll(nil) }
    }
    /// One of [items] ([selected] marked); a tap chooses it and closes. [notes]: a line under each.
    static func choose(_ title: String, _ items: [String], selected: Int = -1, notes: [String]? = nil, _ chosen: @escaping (Int) -> Void) {
        let list = NativeUi.column()
        var handle: Handle?
        for (i, item) in items.enumerated() {
            let row = ActionButton(type: .custom)
            let words = NativeUi.column(spacing: 1); words.isUserInteractionEnabled = false
            words.addArrangedSubview(NativeUi.text(item, 15, bold: i == selected))
            if let n = notes?[safe: i] { words.addArrangedSubview(NativeUi.text(n, 12, color: NativeUi.detail)) }
            let tick = NativeUi.text(i == selected ? "✓" : "", 16, color: NativeUi.orange, bold: true)
            row.pin(words, top: 8, leading: 0, bottom: 8, trailing: 28); row.pin(tick, trailing: 0, width: 24)
            tick.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
            row.accessibilityLabel = item + (i == selected ? ", selected" : ""); row.isAccessibilityElement = true
            row.action = { handle?.dismiss(); chosen(i) }
            list.addArrangedSubview(row)
            if i < items.count - 1 { list.addArrangedSubview(lineView()) }
        }
        handle = dialog(title, view: list, buttons: [Button("Cancel")], scroll: items.count > 8)
    }
    /// Several of [items], ticked or not; [done] with the ticks when Done is pressed.
    static func tick(_ title: String, _ items: [String], notes: [String]?, ticked: [Bool], _ done: @escaping ([Bool]) -> Void) {
        let list = NativeUi.column()
        var on = ticked
        for (i, item) in items.enumerated() {
            let box = UILabel(); box.textAlignment = .center; box.font = NativeUi.font(14, bold: true); box.textColor = .white
            box.layer.cornerRadius = 6; box.layer.borderWidth = 2; box.clipsToBounds = true
            let row = ActionButton(type: .custom)
            func style() {
                box.text = on[i] ? "✓" : ""; box.backgroundColor = on[i] ? NativeUi.orange : .clear
                box.layer.borderColor = (on[i] ? NativeUi.orange : NativeUi.line).cgColor
                row.accessibilityValue = on[i] ? "ticked" : "not ticked"
            }
            style()
            let words = NativeUi.column(spacing: 1); words.isUserInteractionEnabled = false
            words.addArrangedSubview(NativeUi.text(item, 15))
            if let n = notes?[safe: i] { words.addArrangedSubview(NativeUi.text(n, 12, color: NativeUi.detail)) }
            row.pin(box, leading: 0, width: 22, height: 22); box.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
            row.pin(words, top: 8, leading: 36, bottom: 8, trailing: 0)
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
            row.isAccessibilityElement = true; row.accessibilityLabel = item
            row.action = { on[i].toggle(); style() }
            list.addArrangedSubview(row)
        }
        dialog(title, view: list, buttons: [Button("Cancel"), Button("Done", .primary) { done(on) }])
    }

    // ---- Messages: a column at the top of the map that messages, hints and the download
    // chip share; each new one goes under the last, so several stack instead of covering. ----
    private static let stackTag = 0x5_7AC4
    private static let toastTag = 0x7_0A57
    /// The top column, created on first use (over the map, under dialogs and menus).
    static func stack() -> UIStackView? {
        guard let w = window, let host = w.rootViewController?.view else { return nil }
        if let s = host.viewWithTag(stackTag) as? UIStackView { host.bringSubviewToFront(s); return s }
        let s = UIStackView(); s.axis = .vertical; s.alignment = .center; s.spacing = 8; s.tag = stackTag
        s.isUserInteractionEnabled = true
        // Clear of the buttons in the top corners (kea and Locate at the left, Layers at the right).
        host.pin(s, leading: 62, trailing: 52, guide: nil)
        s.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 62).isActive = true  // Android: 62 dp
        return s
    }
    /// Adds [view] to the top column; [first]: above what is there (the download chip).
    static func add(_ view: UIView, first: Bool = false) {
        guard let s = stack() else { return }
        view.removeFromSuperview()
        if first { s.insertArrangedSubview(view, at: 0) } else { s.addArrangedSubview(view) }
    }
    /// A short message: a small dark pill at the top, gone after a moment. At most three at once.
    static func toast(_ text: String, long: Bool = false) {
        guard let s = stack() else { return }
        let shown = s.arrangedSubviews.filter { $0.tag == toastTag }
        if shown.count >= 3 { shown.first?.removeFromSuperview() }
        let label = PaddedLabel(); label.insets = UIEdgeInsets(top: 7, left: 13, bottom: 7, right: 13); label.text = text; label.font = NativeUi.font(12.5); label.textColor = NativeUi.ink
        label.textAlignment = .center; label.numberOfLines = 4
        // In the app's light or dark theme (a light pill by day, a dark one at night).
        label.backgroundColor = NativeUi.glass; label.layer.cornerRadius = 15; label.clipsToBounds = true
        label.tag = toastTag; label.alpha = 0; label.isUserInteractionEnabled = false
        s.addArrangedSubview(label)
        UIView.animate(withDuration: 0.18) { label.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + (long ? 3.5 : 2.0)) {
            UIView.animate(withDuration: 0.25, animations: { label.alpha = 0 }) { _ in label.removeFromSuperview() }
        }
    }
}

/// A text field holding at most [max] characters, with Android's 12 × 10 padding.
final class LimitedField: UITextField, UITextFieldDelegate {
    let max: Int
    var onReturn: () -> Void = {}
    init(_ max: Int) { self.max = max; super.init(frame: .zero); delegate = self }
    required init?(coder: NSCoder) { fatalError() }
    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 12, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 12, dy: 0) }
    func textField(_ f: UITextField, shouldChangeCharactersIn range: NSRange, replacementString s: String) -> Bool {
        ((f.text ?? "") as NSString).replacingCharacters(in: range, with: s).count <= max
    }
    func textFieldShouldReturn(_ f: UITextField) -> Bool { onReturn(); return false }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
