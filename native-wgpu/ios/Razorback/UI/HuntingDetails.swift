import UIKit

/// Details for the hunting permit areas under a tap (HuntingDetails.kt): name, permit
/// area and type, size, and DOC's page for the permit. DOC's data is a guide only.
enum HuntingDetails {
    static func show(_ host: UIView, _ areas: [HuntingAreas.Area]) {
        if areas.isEmpty { return }
        let content = NativeUi.column()
        for (i, a) in areas.enumerated() {
            if i > 0 { content.addArrangedSubview(NativeUi.divider()) }
            content.addArrangedSubview(NativeUi.text(a.name.isBlank ? "Hunting permit area" : a.name, 15, bold: true))
            let facts = [a.type == "Ordinary" ? "Hunting permit area" : a.type, a.permitArea, a.hectares > 0 ? Dialog.grouped(a.hectares) + " ha" : ""].filter { !$0.isBlank }
            let f = NativeUi.text(facts.joined(separator: "\n"), 13, color: NativeUi.muted)
            let wrap = UIView(); wrap.pin(f, top: 2, leading: 0, bottom: 4, trailing: 0)
            content.addArrangedSubview(wrap)
            if a.webPage.hasPrefix("https://") {
                let b = ActionButton(type: .custom)
                b.setTitle("Permit and conditions on the DOC website ↗", for: .normal); b.titleLabel?.font = NativeUi.font(13.5); b.setTitleColor(NativeUi.link, for: .normal)
                b.contentHorizontalAlignment = .leading; b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
                let page = a.webPage
                b.action = { if let u = URL(string: page) { UIApplication.shared.open(u) } }
                content.addArrangedSubview(b)
            }
        }
        let fine = NativeUi.text("Department of Conservation data (CC BY 4.0), shown live from DOC. A guide only, not legal boundaries. You need a DOC hunting permit.", 11, color: NativeUi.muted)
        let wrap = UIView(); wrap.pin(fine, top: 10, leading: 0, bottom: 0, trailing: 0)
        content.addArrangedSubview(wrap)
        Dialog.show(host, content)
    }
}

/// Android's AlertDialog with a custom view: a card over a dimmed screen, scrolling,
/// with "Close" at the bottom right.
enum Dialog {
    static func grouped(_ v: Double) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0; f.groupingSeparator = ","; f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: v.rounded())) ?? String(Int(v))
    }
    static func show(_ host: UIView, _ content: UIView, close: String = "Close") {
        guard let window = host.window else { return }
        let dim = UIControl(); dim.backgroundColor = UIColor(white: 0, alpha: 0.32)
        window.pin(dim, top: 0, leading: 0, bottom: 0, trailing: 0)
        let card = UIView(); card.backgroundColor = NativeUi.paper; card.layer.cornerRadius = 16; card.elevate(12)
        let scroll = UIScrollView()
        scroll.pin(content, top: 8, leading: 20, bottom: 4, trailing: 20)
        content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -40).isActive = true
        let height = scroll.heightAnchor.constraint(equalTo: content.heightAnchor, constant: 12); height.priority = .defaultHigh; height.isActive = true
        let button = ActionButton(type: .system); button.setTitle(close, for: .normal); button.titleLabel?.font = NativeUi.font(14, bold: true); button.setTitleColor(NativeUi.ink, for: .normal)
        button.action = { UIView.animate(withDuration: 0.15, animations: { dim.alpha = 0 }) { _ in dim.removeFromSuperview() } }
        card.pin(scroll, top: 16, leading: 0, trailing: 0)
        card.pin(button, bottom: 8, trailing: 16, height: 44)
        NSLayoutConstraint.activate([scroll.bottomAnchor.constraint(equalTo: button.topAnchor, constant: -4)])
        dim.addSubview(card); card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([card.centerXAnchor.constraint(equalTo: dim.centerXAnchor), card.centerYAnchor.constraint(equalTo: dim.centerYAnchor),
                                     card.widthAnchor.constraint(equalTo: dim.widthAnchor, constant: -48),
                                     card.heightAnchor.constraint(lessThanOrEqualTo: dim.safeAreaLayoutGuide.heightAnchor, constant: -48)])
        dim.alpha = 0
        UIView.animate(withDuration: 0.15) { dim.alpha = 1 }
    }
}
