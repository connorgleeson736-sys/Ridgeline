import UIKit
import CryptoKit

/// Te Araroa's pages in the summary sheet (TrackSheet.kt): the whole trail (Sections,
/// Food, Bypasses), a section with its neighbours, food and notes, a food stop, a shop,
/// a place to stay; and the live alerts (the Trust's and DOC's), kept for offline.
extension TrackSheet {
    private func km(_ v: Double) -> String { TeAraroa.km(v) }
    private func kmIn(_ d: TeAraroa, _ v: Double) -> Double { d.kmIn(v, nobo) }
    private func kmRange(_ d: TeAraroa, _ a: Double, _ b: Double) -> String { let x = kmIn(d, a), y = kmIn(d, b); return "km \(km(min(x, y)))–\(km(max(x, y)))" }
    func shortName(_ n: String) -> String { n.count <= 24 ? n : "Back" }
    private static func lookup(_ table: [(String, String)], _ key: String) -> String? { table.first { $0.0 == key }?.1 }
    /// Frames the map round a point (about [half] degrees each way), unless going back.
    private func fitPoint(_ p: Coordinate, _ half: Double) {
        if keepView { keepView = false; return }
        onFit([Coordinate(p.longitude - half, p.latitude - half * 0.7), Coordinate(p.longitude + half, p.latitude + half * 0.7)])
    }
    func label(_ text: String, _ size: CGFloat = 13.5, _ color: UIColor = NativeUi.ink, bold: Bool = false) -> UILabel { NativeUi.text(text, size, color: color, bold: bold) }
    private func dot(_ colour: Int32, _ edge: UIColor = .white) -> UIView {
        let v = UIView(); v.backgroundColor = NativeUi.argb(colour); v.layer.cornerRadius = 6; v.layer.borderWidth = 2; v.layer.borderColor = edge.cgColor
        v.widthAnchor.constraint(equalToConstant: 12).isActive = true; v.heightAnchor.constraint(equalToConstant: 12).isActive = true
        return v
    }
    /// A list row: optional dot, title and detail, a value on the right.
    private func row(_ title: String, _ detail: String = "", _ right: String = "", colour: Int32? = nil, edge: UIColor = .white, number: String = "", food: String? = nil, _ action: @escaping () -> Void) -> UIView {
        let r = TapRow(action); r.accessibilityLabel = title; r.isAccessibilityElement = true
        let line = NativeUi.row(spacing: 0)
        if !number.isEmpty { let n = label(number, 12.5, NativeUi.muted); n.textAlignment = .right; n.widthAnchor.constraint(equalToConstant: 26).isActive = true; line.addArrangedSubview(n); line.setCustomSpacing(10, after: n) }
        if let f = food { let d = FoodIcons.view(f, 20); line.addArrangedSubview(d); line.setCustomSpacing(10, after: d) }
        else if let c = colour { let d = dot(c, edge); line.addArrangedSubview(d); line.setCustomSpacing(12, after: d) }
        let text = NativeUi.column()
        let t = label(title, 14, bold: true); t.numberOfLines = 2; text.addArrangedSubview(t)
        if !detail.isEmpty { let d = label(detail, 12, NativeUi.muted); d.numberOfLines = 2; text.addArrangedSubview(d) }
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(text)
        if !right.isEmpty { let v = label(right, 12.5, NativeUi.muted); v.numberOfLines = 1; line.setCustomSpacing(8, after: text); line.addArrangedSubview(v) }
        r.pin(line, top: 9, leading: 0, bottom: 9, trailing: 0)
        return r
    }
    /// Text with tappable names in orange (each runs its action).
    func links(_ parts: [Any], size: CGFloat = 13.5, color: UIColor = NativeUi.ink) -> UIView {
        let view = LinkText(); view.set(parts, size, color)
        return view
    }
    private func add(_ box: UIStackView, _ v: UIView, top: CGFloat = 0) {
        if top == 0 { box.addArrangedSubview(v); return }
        let w = UIView(); w.pin(v, top: top, leading: 0, bottom: 0, trailing: 0); box.addArrangedSubview(w)
    }
    /// Southbound | Northbound, beside the title; changing it redraws the page in place.
    private func directionSwitch() {
        aside.subviews.forEach { $0.removeFromSuperview() }
        let pill = NativeUi.row(spacing: 0); pill.backgroundColor = NativeUi.chip; pill.layer.cornerRadius = 14; pill.layer.borderWidth = 1; pill.layer.borderColor = NativeUi.line.cgColor
        pill.isLayoutMarginsRelativeArrangement = true; pill.layoutMargins = UIEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
        for (value, text) in [(false, "Southbound"), (true, "Northbound")] {
            let on = value == nobo
            let b = ActionButton(type: .custom); b.setTitle(text, for: .normal); b.titleLabel?.font = NativeUi.font(11.5, bold: true)
            b.contentEdgeInsets = UIEdgeInsets(top: 3, left: 8, bottom: 4, right: 8); b.layer.cornerRadius = 13
            b.setTitleColor(on ? NativeUi.onInk : NativeUi.muted, for: .normal); b.backgroundColor = on ? NativeUi.ink : .clear
            b.action = { [weak self] in
                guard let self = self, self.nobo != value else { return }
                self.nobo = value; self.prefs.set(value, forKey: "nobo"); self.restoring = true; self.keepView = true; self.current?()
            }
            pill.addArrangedSubview(b)
        }
        // Sized to its words at the right (Android's wrap_content), not stretched across.
        aside.pin(pill, top: 0, bottom: 0, trailing: 0); pill.leadingAnchor.constraint(greaterThanOrEqualTo: aside.leadingAnchor).isActive = true
        pill.setContentHuggingPriority(.required, for: .horizontal)
    }
    /// The Trust's notes (bundled), read once.
    private func notes(_ callback: @escaping ([String: TeAraroa.Notes]) -> Void) {
        if let n = taNotes { callback(n); return }
        parse.async { [weak self] in
            guard let self = self else { return }
            var n: [String: TeAraroa.Notes] = [:]
            if let data = self.loader.assets.data("te-araroa/notes.json") ?? self.loader.assets.data("te-araroa/notes.json.gz").flatMap({ Gzip.inflate($0) }) {
                n = (try? TeAraroa.Notes.parseAll(String(decoding: data, as: UTF8.self))) ?? [:]
            }
            DispatchQueue.main.async { self.taNotes = n; callback(n) }
        }
    }
    /// Te Araroa's whole trail: direction, then Sections, Food (carries) and Bypasses.
    func showTeAraroa(_ push: Bool = false, tab: Int = 0) {
        guard let d = teAraroa else { return }
        var shownTab = tab
        remember({ [weak self] in self?.showTeAraroa(false, tab: shownTab) }, false, label: "Te Araroa", ta: true, push: push)
        let id = begin("Te Araroa", false)
        setSubtitle("Cape Reinga to Bluff"); show(statsRow, false); show(chart, false)
        directionSwitch()
        if keepView { keepView = false } else { onFit([Coordinate(172.6, -34.4), Coordinate(168.3, -46.6)]) }
        let tabs = NativeUi.row(spacing: 6)
        let list = NativeUi.column()
        var buttons: [ActionButton] = []
        func showTab(_ i: Int) {
            shownTab = i
            for (k, c) in buttons.enumerated() { let on = k == i; c.setTitleColor(on ? NativeUi.onInk : NativeUi.ink, for: .normal); c.backgroundColor = on ? NativeUi.ink : NativeUi.chip }
            list.arrangedSubviews.forEach { $0.removeFromSuperview() }
            switch i {
            case 0:
                var region = ""
                for s in d.walking(d.mains.sortedBy { $0.from }, nobo) {
                    if s.region != region { region = s.region; let w = UIView(); w.pin(label(region, 13, NativeUi.muted, bold: true), top: 14, leading: 0, bottom: 2, trailing: 0); list.addArrangedSubview(w) }
                    list.addArrangedSubview(row(s.name, number: "\(s.n)") { [weak self] in self?.showTaSection(s.slug, push: true, fromList: true) })
                    list.addArrangedSubview(rule())
                }
            case 1:
                for c in d.carries(nobo) {
                    let to = d.stops.firstIndex { $0 === c.to } ?? -1
                    let hitch = c.hitch.isEmpty ? "" : "hitch: " + c.hitch.map { $0.name }.joined(separator: ", ")
                    let detail = ["\(km(c.km)) km", TeAraroa.daysText(c.days), hitch].filter { !$0.isEmpty }.joined(separator: " · ")
                    let r = row("\(c.from.name)  →  \(c.to.name)", detail, food: c.to.kind) { [weak self] in self?.showTaStop(to, push: true) }
                    if c.km >= 100 { r.backgroundColor = NativeUi.rgb(239, 59, 93, 28) }
                    list.addArrangedSubview(r); list.addArrangedSubview(rule())
                }
            default:
                for o in d.walking(d.options.sortedBy { $0.from }, nobo) {
                    list.addArrangedSubview(row(o.name, TeAraroa.optionKind(o).0, number: "↳") { [weak self] in self?.showTaSection(o.slug, push: true, fromList: true) })
                    list.addArrangedSubview(rule())
                }
            }
        }
        for (i, t) in ["Sections", "Food", "Bypasses"].enumerated() {
            let b = ActionButton(type: .custom); b.setTitle(t, for: .normal); b.titleLabel?.font = NativeUi.font(13, bold: true)
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14); b.layer.cornerRadius = 14
            b.action = { showTab(i) }; buttons.append(b); tabs.addArrangedSubview(b)
        }
        let tabsRow = UIView(); tabsRow.pin(tabs, top: 0, leading: 0, bottom: 0); tabs.trailingAnchor.constraint(lessThanOrEqualTo: tabsRow.trailingAnchor).isActive = true
        taTop.addArrangedSubview(tabsRow); add(taTop, list, top: 6); show(taTop, true)
        showTab(tab)
        fine.text = "From Te Araroa Trust (teararoa.org.nz, CC BY 4.0); food stops from walkers' resupply guides."; show(fine, true)
        show(offlineButton, true); offlineButton.action = { [weak self] in self?.onOpenTaOffline(nil) }
        middleStop(id)
    }
    /// One section (or bypass): previous and next, profile, introduction, live alerts, the
    /// next food, bypasses, the Trust's notes; [fromList]: opened from the trail page.
    func showTaSection(_ slug: String, push: Bool = false, fromList: Bool = false) {
        guard let d = teAraroa, let s = d.bySlug[slug] else { return }
        remember({ [weak self] in self?.showTaSection(slug, push: false, fromList: fromList) }, false, label: shortName(s.name), ta: true, push: push)
        // "‹ Te Araroa" takes precedence over any earlier page.
        stack.removeAll(); returnTo = nil; taBack = true; NativeUi.back(backButton, "Te Araroa"); backButton.isHidden = false; backButton.accessibilityLabel = "Back to Te Araroa"
        let id = begin(s.name, false)
        let sub = s.alternative ? "\(TeAraroa.optionKind(s).0) · leaves the trail at km \(km(kmIn(d, nobo ? s.to : s.from))), rejoins at km \(km(kmIn(d, nobo ? s.from : s.to)))"
            : "Section \(s.n) · \(kmRange(d, s.from, s.to))"
        setSubtitle(sub); subtitle.numberOfLines = s.alternative ? 2 : 1
        if !fromList { directionSwitch() }
        // Previous and next along the trail (walking order), on one line.
        let (prev, next) = d.neighbours(s, nobo)
        if prev != nil || next != nil {
            let steps = UIStackView(); steps.axis = .horizontal; steps.distribution = .fillEqually; steps.spacing = 8
            for (t, back) in [(prev, true), (next, false)] {
                guard let t = t else { steps.addArrangedSubview(UIView()); continue }
                let cell = TapRow { [weak self] in self?.restoring = true; self?.keepStop = true; self?.showTaSection(t.slug, push: false, fromList: fromList) }
                cell.layer.cornerRadius = 10; cell.layer.borderWidth = 1; cell.layer.borderColor = NativeUi.line.cgColor
                cell.accessibilityLabel = "\(back ? "Previous" : "Next") section: \(t.name)"; cell.isAccessibilityElement = true
                // The name centred in the button, the arrow centred at its edge.
                let nameLabel = label(t.name, 13, bold: true); nameLabel.numberOfLines = 1; nameLabel.lineBreakMode = .byTruncatingTail; nameLabel.textAlignment = .center
                cell.pin(nameLabel, top: 9, leading: 24, bottom: 9, trailing: 24)
                let arrow = UIImageView(image: NativeUi.chevron(back, 12)); arrow.tintColor = NativeUi.ink; arrow.contentMode = .center
                if back { cell.pin(arrow, leading: 8, width: 14) } else { cell.pin(arrow, trailing: 8, width: 14) }
                arrow.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
                steps.addArrangedSubview(cell)
            }
            taTop.addArrangedSubview(steps)
        }
        if s.alternative { add(taTop, label(TeAraroa.optionKind(s).1), top: 8) }
        show(taTop, true)
        // The Trust's alerts where a walk shows DOC's: below the profile and introduction.
        let api = TeAraroa.trackApi(slug)
        live(api) { [weak self] body in
            guard let self = self, id == self.request else { return }
            self.alerts(self.docAlerts, body.map { TeAraroa.Alert.parseTrust($0) }, "Trail alert", "Couldn’t load Te Araroa’s current alerts.", TeAraroa.ALERTS_PAGE, d, LiveStore.shared.savedAt(api))
        }
        // The line in walking order: map, profile and stats (DOC's huts along it marked).
        let line = nobo ? d.line(s).reversed() : d.line(s)
        lineFound(id, line, oriented: true)
        // Food: the next place to buy it, and towns a hitch away before it.
        let (stop, gap, hitch) = d.nextFood(s, nobo)
        let food = NativeUi.row(spacing: 10); food.alignment = .top
        let foodDot = FoodIcons.view("supermarket", 18); let dotWrap = UIView(); dotWrap.pin(foodDot, top: 1, leading: 0, bottom: 0, trailing: 0)
        food.addArrangedSubview(dotWrap)
        let foodText = NativeUi.column()
        if let stop = stop {
            let i = d.stops.firstIndex { $0 === stop } ?? -1
            foodText.addArrangedSubview(links(["Next food: ", (stop.name, { [weak self] in self?.showTaStop(i, push: true) } as () -> Void), gap < 0.5 ? " (at the start)" : " in \(km(gap)) km"]))
            if !hitch.isEmpty {
                var parts: [Any] = ["Or hitch to: "]
                for (k, h) in hitch.enumerated() {
                    let hi = d.stops.firstIndex { $0 === h } ?? -1
                    parts += [k > 0 ? ", " : "", (h.name, { [weak self] in self?.showTaStop(hi, push: true) } as () -> Void), " (\(km(h.off / 1000)) km off)"]
                }
                foodText.addArrangedSubview(links(parts, size: 12.5, color: NativeUi.muted))
            }
        } else { foodText.addArrangedSubview(label("No more food stops this way.")) }
        food.addArrangedSubview(foodText)
        taBelow.addArrangedSubview(food)
        // Bypasses here (or, for one, the section it replaces).
        let others = s.alternative ? d.mains.filter { min($0.to, s.to) - max($0.from, s.from) > 2 } : d.options.filter { min($0.to, s.to) - max($0.from, s.from) > 0.3 }
        if !others.isEmpty {
            var parts: [Any] = [s.alternative ? "Instead of: " : "Bypasses here: "]
            for (k, o) in others.enumerated() {
                parts += [k > 0 ? ", " : "", (o.alternative ? "\(o.name) (\(km(o.length)) km)" : o.name, { [weak self] in self?.showTaSection(o.slug, push: true, fromList: fromList) } as () -> Void)]
            }
            add(taBelow, links(parts), top: 10)
        }
        show(taBelow, true)
        // The Trust's notes: introduction, then folded sections.
        notes { [weak self] all in
            guard let self = self, id == self.request, let n = all[slug] else { return }
            let text = TeAraroa.Html.text(n.intro)
            if !text.isBlank { self.intro.text = text; self.show(self.intro, true) }
            var near: [(String, Coordinate)] = []
            for p in d.places where !p.approx && p.point != nil && (p.section == slug || p.km >= s.from - 2 && p.km <= s.to + 2) { near.append((p.name, p.point!)) }
            var shopsNear: [(String, Coordinate)] = []
            for x in d.shops { if let st = d.stops.getOrNull(x.stop), st.km >= s.from - 15 && st.km <= s.to + 15 { shopsNear.append((x.name, x.point)) } }
            self.taFolds([("The walk", n.walk), ("Getting there", n.access), ("Transport", n.transport), ("Accommodation", n.accommodation), ("Food and supplies", n.food), ("Track conditions and hazards", n.conditions)],
                         ["Accommodation": near, "Food and supplies": shopsNear])
        }
        link = TeAraroa.sectionPage(slug); page.setTitle("Te Araroa page", for: .normal); show(page, true); page.action = { [weak self] in self?.open(self?.link ?? "") }
        if line.count >= 2 { show(saveButton, true); saveButton.action = { [weak self] in self?.saveRoute("Te Araroa: \(s.name)", DocTracks.simplify(line, 2000)) }
            showCompare("Te Araroa: \(s.name)", "Section", line) }
        fine.text = "From Te Araroa Trust (teararoa.org.nz, CC BY 4.0). Alerts are live."; show(fine, true)
        show(offlineButton, true); offlineButton.action = { [weak self] in self?.onOpenTaOffline(s.slug) }
        middleStop(id)
    }
    /// Te Araroa pages open at the middle stop: their lists and details show.
    private func middleStop(_ id: Int) { DispatchQueue.main.async { [weak self] in if self?.request == id { self?.settleMiddleIfCompact() } } }
    /// The Trust's notes as folded rows; in some, "On map" after an entry naming a place.
    private func taFolds(_ list: [(String, String)], _ known: [String: [(String, Coordinate)]]) {
        sections.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func folded(_ t: String) -> String {
            let plain = t.folding(options: [.diacriticInsensitive], locale: nil).lowercased().replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
            return plain.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        var any = false
        for (title, html) in list {
            let blocks = TeAraroa.Html.blocks(html)
            if blocks.isEmpty { continue }
            any = true
            let names = (known[title] ?? []).map { (folded($0.0), $0.1) }.filter { $0.0.count >= 4 }.sortedBy { -$0.0.count }
            fold(sections, title) { [weak self] content in
                guard let self = self else { return }
                for (kind, text) in blocks {
                    let hit = names.first { folded(text).contains($0.0) }
                    let shown = kind == "li" ? "•  \(text)" : text
                    let v: UIView
                    if let h = hit {
                        let p = h.1
                        v = self.links([shown, "  ", ("On map", { [weak self] in
                            self?.onPoint(p); self?.onFit([Coordinate(p.longitude - 0.004, p.latitude - 0.003), Coordinate(p.longitude + 0.004, p.latitude + 0.003)]) } as () -> Void)])
                    } else { v = self.label(shown, 13.5, NativeUi.ink, bold: kind == "h") }
                    self.add(content, v, top: kind == "h" ? 12 : kind == "li" ? 4 : 6)
                }
            }
        }
        if any { sections.addArrangedSubview(rule()); show(sections, true) }
    }
    /// A food stop: what it has, the stops either side, and its shops and cafés.
    func showTaStop(_ i: Int, push: Bool = false) {
        guard let d = teAraroa, let r = d.stops.getOrNull(i) else { return }
        remember({ [weak self] in self?.showTaStop(i, push: false) }, false, label: shortName(r.name), ta: true, push: push)
        let id = begin(r.name, false)
        let kind = TrackSheet.lookup(TeAraroa.KINDS, r.kind) ?? TrackSheet.lookup(TeAraroa.LEVELS, r.level) ?? "Food"
        setSubtitle("\(kind) · km \(km(kmIn(d, r.km)))" + (r.onTrail ? "" : " · \(km(r.off / 1000)) km off the trail"))
        show(statsRow, false); show(chart, false)
        onPoint(r.point); fitPoint(r.point, 0.06)
        if !r.note.isBlank { intro.text = r.note; show(intro, true) }
        if r.bounce { add(taBelow, label("Walkers send food boxes here.", 13.5, bold: true)) }
        let (behind, ahead) = d.foodAround(r.km, nobo)
        for (title, x) in [("Next: ", ahead), ("Previous: ", behind)] {
            guard let x = x else { continue }
            let k = d.stops.firstIndex { $0 === x } ?? -1
            let detail = TrackSheet.lookup(TeAraroa.KINDS, x.kind) ?? TrackSheet.lookup(TeAraroa.LEVELS, x.level) ?? ""
            let right = "\(km(abs(x.km - r.km))) km · \(TeAraroa.daysText(d.days(min(r.km, x.km), max(r.km, x.km))))"
            taBelow.addArrangedSubview(row(title + x.name, detail, right, food: x.kind) { [weak self] in self?.showTaStop(k, push: true) })
        }
        let order = ["supermarket": 0, "store": 1, "cafe": 2]
        var here: [(Int, TeAraroa.Shop)] = []
        for (k, x) in d.shops.enumerated() where x.stop == i { here.append((k, x)) }
        here.sort { a, b in let oa = order[a.1.kind] ?? 3, ob = order[b.1.kind] ?? 3; return oa != ob ? oa < ob : a.1.name < b.1.name }
        if !here.isEmpty {
            add(taBelow, label("Shops and cafés", 14.5, bold: true), top: 14)
            for (k, x) in here {
                let detail = [TrackSheet.lookup(TeAraroa.KINDS, x.kind) ?? "", x.address].filter { !$0.isBlank }.joined(separator: " · ")
                taBelow.addArrangedSubview(row(x.name, detail, food: x.kind) { [weak self] in self?.showTaShop(k, push: true) })
            }
        }
        if !r.shops.isEmpty { taFolds([("Shops in Te Araroa’s notes", r.shops.map { "<li>\($0.replacingOccurrences(of: "<", with: "&lt;"))</li>" }.joined())], [:]) }
        show(taBelow, true)
        fine.text = "From walkers’ resupply guides and Te Araroa’s notes. Shops and hours change."; show(fine, true)
        middleStop(id)
    }
    private func call(_ phone: String) { let digits = phone.filter { $0.isNumber || $0 == "+" }; if let u = URL(string: "tel:" + digits) { UIApplication.shared.open(u) } }
    /// A shop or café at a food stop (OpenStreetMap).
    func showTaShop(_ k: Int, push: Bool = false) {
        guard let d = teAraroa, let x = d.shops.getOrNull(k) else { return }
        remember({ [weak self] in self?.showTaShop(k, push: false) }, false, label: shortName(x.name), ta: true, push: push)
        let id = begin(x.name, false); middleStop(id)
        setSubtitle([TrackSheet.lookup(TeAraroa.KINDS, x.kind), d.stops.getOrNull(x.stop)?.name].compactMap { $0 }.joined(separator: " · "))
        show(statsRow, false); show(chart, false)
        onPoint(x.point); fitPoint(x.point, 0.003)
        if !x.address.isBlank { add(taBelow, label(x.address)) }
        if !x.hours.isBlank {
            let hours = NSMutableAttributedString(string: "Hours: ", attributes: [.font: NativeUi.font(13.5, bold: true), .foregroundColor: NativeUi.ink])
            hours.append(NSAttributedString(string: x.hours.replace(JRegex(";\\s*"), "; "), attributes: [.font: NativeUi.font(13.5), .foregroundColor: NativeUi.ink]))
            let l = label(""); l.attributedText = hours; add(taBelow, l, top: 6)
        }
        if !x.phone.isBlank { let phone = x.phone; add(taBelow, links([(phone, { [weak self] in self?.call(phone) } as () -> Void)]), top: 6) }
        var parts: [Any] = []
        if x.website.hasPrefix("https://") { let w = x.website; parts += [("Website ↗", { [weak self] in self?.open(w) } as () -> Void), "     "] }
        let query = "\(x.name) \(x.point.latitude),\(x.point.longitude)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        parts.append(("Google Maps ↗", { [weak self] in self?.open("https://www.google.com/maps/search/?api=1&query=" + query) } as () -> Void))
        add(taBelow, links(parts, size: 14), top: 12)
        show(taBelow, true)
        fine.text = "© OpenStreetMap contributors (ODbL). Hours change: check before you rely on them."; show(fine, true)
    }
    /// A place to stay on the trail (a campsite, holiday park or lodge).
    func showTaPlace(_ k: Int, push: Bool = false) {
        guard let d = teAraroa, let pl = d.places.getOrNull(k) else { return }
        remember({ [weak self] in self?.showTaPlace(k, push: false) }, false, label: shortName(pl.name), ta: true, push: push)
        let id = begin(pl.name, false); middleStop(id)
        let whereText = pl.approx && !pl.town.isBlank ? "in \(pl.town)" : !pl.km.isNaN ? "km \(km(kmIn(d, pl.km)))" : ""
        setSubtitle([pl.type, whereText, !pl.approx && pl.off > 150 ? "\(km(pl.off / 1000)) km off the trail" : ""].filter { !$0.isBlank }.joined(separator: " · "))
        show(statsRow, false); show(chart, false)
        if let p = pl.point, !pl.approx { onPoint(p); fitPoint(p, 0.006) }
        let facts = [pl.booking ? "Booking required" : pl.fromNotes ? "" : "No booking", pl.pass ? "Te Araroa Pass" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        if !facts.isEmpty { add(taBelow, label(facts, 13.5, bold: true)) }
        for t in [pl.facilities, pl.address] where !t.isBlank { add(taBelow, label(t), top: 6) }
        if !pl.phone.isBlank { let phone = pl.phone; add(taBelow, links([(phone, { [weak self] in self?.call(phone) } as () -> Void)]), top: 6) }
        show(taBelow, true)
        if let guid = DocTracks.guidOf(pl.page) { docAlertsFor(id, guid, pl.page) }
        if pl.page.hasPrefix("https://") { link = pl.page; show(page, true); page.action = { [weak self] in self?.open(self?.link ?? "") } }
        else if pl.website.hasPrefix("https://") { link = pl.website; page.setTitle("Website", for: .normal); show(page, true); page.action = { [weak self] in self?.open(self?.link ?? "") } }
        if pl.fromNotes { fine.text = "From the accommodation notes for \(d.bySlug[pl.section]?.name ?? "this section") (teararoa.org.nz)."; show(fine, true) }
    }
    private func trailBox(_ title: String, _ detail: String, _ entries: [(String, () -> Void)]) {
        taLink.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let box = NativeUi.column(); box.backgroundColor = NativeUi.rgb(239, 59, 93, 28); box.layer.cornerRadius = 12
        box.isLayoutMarginsRelativeArrangement = true; box.layoutMargins = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        box.addArrangedSubview(label(title, 14, bold: true)); box.addArrangedSubview(label(detail, 12.5, NativeUi.muted))
        for (t, go) in entries { add(box, links([(t, go)], size: 14), top: 6) }
        taLink.addArrangedSubview(box); show(taLink, true)
    }
    /// "Part of Te Araroa": the sections a walk or track runs along, linked (at the bottom).
    func partOfTeAraroa(_ id: Int, _ line: [Coordinate]) {
        guard let d = teAraroa else { return }
        parse.async { [weak self] in
            let secs = d.sectionsAlong(line)
            DispatchQueue.main.async {
                guard let self = self, id == self.request, !secs.isEmpty, !self.currentTa else { return }
                let detail = secs.count == 1 ? "Section \(secs[0].n) · \(self.kmRange(d, secs[0].from, secs[0].to))" : "\(secs.count) sections"
                self.trailBox("Part of Te Araroa", detail, secs.prefix(3).map { s in ((s.alternative ? s.name : "\(s.n). \(s.name)") + "  ›", { [weak self] in self?.showTaSection(s.slug, push: true) }) })
            }
        }
    }
    /// "On Te Araroa" for a hut the trail passes (within 400 m).
    func onTeAraroa(_ id: Int, _ at: Coordinate) {
        guard let d = teAraroa else { return }
        parse.async { [weak self] in
            let hit = d.nearest(at, 400.0)
            DispatchQueue.main.async {
                guard let self = self, id == self.request, let h = hit, let s = d.bySlug[h.0.section] else { return }
                self.trailBox("On Te Araroa", "km \(self.km(self.kmIn(d, h.1)))", [("\(s.n). \(s.name)  ›", { [weak self] in self?.showTaSection(s.slug, push: true) })])
            }
        }
    }

    // ---- Live alerts (the Trust's, DOC's) ----
    /// A live JSON request (alerts change: not the map's cache), kept 10 minutes; nil when
    /// unreadable. Offline, the copy saved when it last loaded, with its date.
    func live(_ url: String, _ callback: @escaping (String?) -> Void) { LiveStore.shared.get(url, callback) }
    /// DOC's current alerts for a walk, track or hut, below the chart and introduction.
    func docAlertsFor(_ id: Int, _ guid: String, _ page: String) {
        let url = "https://www.doc.govt.nz/api/alerts/guid/\(guid.lowercased())"
        live(url) { [weak self] body in
            guard let self = self, id == self.request else { return }
            self.alerts(self.docAlerts, body.map { TeAraroa.Alert.parseDoc($0) }, "DOC alert", "Couldn’t load DOC’s current alerts.",
                        page.hasPrefix("https://") ? page : "https://www.doc.govt.nz/parks-and-recreation/know-before-you-go/alerts/", nil, LiveStore.shared.savedAt(url))
        }
    }
    /// An alerts box: collapsed to its count, each alert folded (one alone opened);
    /// nothing when none. [saved]: the alerts are the copy saved then (offline).
    /// The avalanche warning joins the alerts box (one fold: "2 DOC and avalanche warnings").
    func warningsChanged() {
        if let again = lastAlerts { again() } else { alerts(docAlerts, [], "DOC alert", "", "", nil, remember: false) }
    }
    /// DOC's or the Trust's alerts as the website draws them (map.css .doc-alerts): an amber box
    /// folded to one line (⚠, the count, ▸); opened, the avalanche notice and then each alert as a
    /// row of its own under a thin line (▸ and its title, the Trust's status and place in small
    /// type), opening to its text (DOC's with its date). One alert alone starts open.
    func alerts(_ box: UIStackView, _ list: [TeAraroa.Alert]?, _ noun: String, _ failed: String, _ page: String, _ d: TeAraroa?, _ saved: Date? = nil, remember: Bool = true) {
        if remember { lastAlerts = { [weak self, weak box] in if let self = self, let box = box { self.alerts(box, list, noun, failed, page, d, saved, remember: false) } } }
        box.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let snow = avalanche.shown
        func padded(_ v: UIView, _ top: CGFloat, _ bottom: CGFloat) -> UIView { let w = UIView(); w.pin(v, top: top, leading: 12, bottom: bottom, trailing: 12); return w }
        let wx = wxNow
        if let l = list, l.isEmpty, saved == nil, !snow, wx.isEmpty { show(box, false); return }
        let dark = box.traitCollection.userInterfaceStyle == .dark
        // The website's colours: amber, as DOC marks them; major alerts (MetService's warnings,
        // closures, avalanche danger 3 and up) red.
        box.backgroundColor = dark ? NativeUi.rgb(71, 48, 30) : NativeUi.rgb(253, 236, 217); box.layer.cornerRadius = 10; box.clipsToBounds = true
        box.isLayoutMarginsRelativeArrangement = false; box.layoutMargins = .zero
        let amber = dark ? NativeUi.rgb(250, 214, 180) : NativeUi.rgb(92, 45, 12)
        let redInk = dark ? NativeUi.rgb(255, 205, 198) : NativeUi.rgb(122, 28, 20)
        let redHead = dark ? NativeUi.rgb(96, 30, 26) : NativeUi.rgb(250, 214, 210)
        let redItem = dark ? NativeUi.rgb(80, 28, 24) : NativeUi.rgb(253, 228, 225)
        let rule = dark ? NativeUi.rgb(250, 214, 180, 46) : NativeUi.rgb(122, 60, 18, 46)
        func isMajor(_ a: TeAraroa.Alert) -> Bool { Weather.major(a.text.isBlank ? a.title : a.text) || Weather.major(a.title) }
        let snowMajor = snow && avalanche.rating >= 3
        let major = !wx.isEmpty || snowMajor || (list?.contains(where: isMajor) ?? false)
        let ink = major ? redInk : amber
        /// One row of the box: ▸ and its title (small type under it), opening to its text.
        func item(_ to: UIStackView, _ titleIn: String, _ meta: String, _ red: Bool, _ fillText: (UIStackView, UIColor) -> Void) {
            let c = red ? redInk : amber
            let title = titleIn.isBlank ? "Alert" : titleIn
            let textCol = NativeUi.column(); textCol.spacing = 4
            fillText(textCol, c)
            let textWrap = UIView(); textWrap.pin(textCol, top: 0, leading: 12, bottom: 10, trailing: 12); textWrap.isHidden = true
            let titleLabel = label("", 13, c, bold: true); titleLabel.numberOfLines = 0
            let s0 = NSMutableAttributedString(string: "▸  " + title, attributes: [.font: NativeUi.font(13, bold: true), .foregroundColor: c])
            s0.addAttribute(.font, value: NativeUi.font(16, bold: true), range: NSRange(location: 0, length: 1))
            titleLabel.attributedText = s0
            weak var headRef: TapRow?
            let head = TapRow { [weak textWrap, weak titleLabel] in
                guard let textWrap = textWrap, let titleLabel = titleLabel else { return }
                textWrap.isHidden.toggle()
                let s = NSMutableAttributedString(attributedString: titleLabel.attributedText ?? NSAttributedString())
                if s.length > 0 { s.replaceCharacters(in: NSRange(location: 0, length: 1), with: textWrap.isHidden ? "▸" : "▾") }
                titleLabel.attributedText = s
                headRef?.accessibilityLabel = (textWrap.isHidden ? "Show " : "Hide ") + title
            }
            headRef = head
            head.isAccessibilityElement = true; head.accessibilityLabel = "Show " + title
            let headCol = NativeUi.column(); headCol.spacing = 2
            headCol.addArrangedSubview(titleLabel)
            if !meta.isEmpty { let m = label(meta, 11.5, c); m.alpha = 0.8; headCol.addArrangedSubview(m) }
            head.pin(headCol, top: 8, leading: 12, bottom: 8, trailing: 12)
            let line = UIView(); line.backgroundColor = rule; line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            let wrap = NativeUi.column(); if red { wrap.backgroundColor = redItem }
            wrap.addArrangedSubview(line); wrap.addArrangedSubview(head); wrap.addArrangedSubview(textWrap)
            to.addArrangedSubview(wrap)
        }
        /// The avalanche warning: one folded row, as the other alerts (red from danger 3).
        func addSnow(_ to: UIStackView) {
            guard let a = avalanche.info else { return }
            item(to, a.title, a.meta, snowMajor) { t, c in
                t.addArrangedSubview(label(a.body, 13, c))
                if let d = a.danger { t.addArrangedSubview(label(d, 13, c)) }
                let more = links(["NZ Avalanche Advisory. \(a.issued). ", ("Full advisory ↗", { [weak self] in self?.open(a.page) } as () -> Void)], size: 12, color: c); more.alpha = 0.85
                t.addArrangedSubview(more)
            }
        }
        func addWx(_ to: UIStackView) {
            for w in wx {
                item(to, Weather.title(w), Weather.span(w), true) { t, c in
                    if !w.headline.isBlank && w.headline != w.event { t.addArrangedSubview(label(w.headline, 13, c, bold: true)) }
                    if !w.description.isBlank { t.addArrangedSubview(label(w.description, 13, c)) }
                    if !w.instruction.isBlank { t.addArrangedSubview(label(w.instruction, 13, c)) }
                    let more = links(["MetService (CC BY 4.0)\(Weather.warningsSaved.map { ", offline copy from \(Weather.clock($0))" } ?? ""). ", ("Full warning ↗", { [weak self] in self?.open(Weather.link(w)) } as () -> Void)], size: 12, color: c); more.alpha = 0.85
                    t.addArrangedSubview(more)
                }
            }
        }
        guard let list = list else {
            let link = noun.hasPrefix("DOC") ? "Check them on DOC ↗" : "Check them ↗"
            box.addArrangedSubview(padded(links(["⚠  \(failed) ", (link, { [weak self] in self?.open(page) } as () -> Void)], size: 13, color: amber), 9, 7)); addWx(box); addSnow(box); show(box, true); return
        }
        if let s = saved {
            let f = DateFormatter(); f.dateFormat = "d MMM, h:mm a"
            let l = label("Offline · \(noun.lowercased())s as saved \(f.string(from: s))", 12, amber); l.alpha = 0.85; box.addArrangedSubview(padded(l, 8, 0))
            if list.isEmpty && wx.isEmpty { box.addArrangedSubview(padded(label("None then.", 13, amber), 4, 9)); addSnow(box); show(box, true); return }
        }
        // Folded to one line (the count); tapping it shows the alerts.
        let items = NativeUi.column(); items.isHidden = true
        let n = list.count, all = n + (snow ? 1 : 0) + wx.count
        let plural = noun.hasPrefix("DOC") ? "DOC alerts" : "\(noun.lowercased())s"
        let event = wx.first.map { Weather.title($0) } ?? ""
        let titleText = !wx.isEmpty ? (all == 1 ? event : "\(all) alerts · \(event.lowercased())")
            : !snow ? (n == 1 ? noun : "\(n) \(plural)")
            : n == 0 ? "Avalanche warning" : "\(n + 1) \(noun.replacingOccurrences(of: " alert", with: "")) and avalanche warnings"
        let chevron = label("▸", 19, ink, bold: true); chevron.isAccessibilityElement = false
        weak var headingRef: TapRow?
        let heading = TapRow { [weak items, weak chevron] in
            guard let items = items else { return }
            items.isHidden.toggle(); chevron?.text = items.isHidden ? "▸" : "▾"
            headingRef?.accessibilityLabel = (items.isHidden ? "Show " : "Hide ") + "\(noun.lowercased())s"
        }
        headingRef = heading
        if major { heading.backgroundColor = redHead }
        heading.accessibilityLabel = "Show \(noun.lowercased())s"; heading.isAccessibilityElement = true
        let headText = label("⚠  " + titleText, 13, ink, bold: true); headText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        heading.pin(headText, top: 9, leading: 12, bottom: 7)
        heading.pin(chevron, trailing: 12); chevron.centerYAnchor.constraint(equalTo: headText.centerYAnchor).isActive = true
        headText.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8).isActive = true
        box.addArrangedSubview(heading); box.addArrangedSubview(items)
        // MetService's warnings first, then the avalanche notice, then major alerts, each kind in its order.
        addWx(items)
        addSnow(items)
        for a in list.filter(isMajor) + list.filter({ !isMajor($0) }) {
            let whereText = a.from != nil && d != nil ? "km \(km(a.from!))" + (a.to != nil && a.to != a.from ? "–\(km(a.to!))" : "") + " SOBO" : ""
            let meta = d != nil ? [a.status, whereText].filter { !$0.isBlank }.joined(separator: " · ") : ""
            // Every alert starts folded (its title only), as on the website; the text, then (DOC's) its date.
            item(items, a.title, meta, isMajor(a)) { t, c in
                t.addArrangedSubview(label(a.text, 13, c))
                if d == nil && !a.date.isBlank { let p = label("Published \(a.date).", 12, c); p.alpha = 0.75; t.addArrangedSubview(p) }
            }
        }
        show(box, true)
    }
}

extension TrackSheet {
    /// Raises a compact sheet to its middle stop (Te Araroa's pages).
    func settleMiddleIfCompact() { if visible && levelIsCompact { settle(1) } }
}

/// Live requests and their last copies (TrackSheet.live and LiveSnapshots.kt): a request
/// kept 10 minutes (a minute when it failed); its body saved on the phone, given back
/// with its date when the request cannot be made (offline on the trail).
final class LiveStore {
    static let shared = LiveStore()
    private let lock = NSLock()
    private var cache: [String: (Date, String?)] = [:]
    private var saved: [String: Date] = [:]
    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("live-snapshots")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()
    private func file(_ url: String) -> URL {
        let digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(String(digest.prefix(32)))
    }
    func save(_ url: String, _ body: String) { try? Data(body.utf8).write(to: file(url), options: .atomic) }
    func load(_ url: String) -> (String, Date)? {
        let f = file(url)
        guard let data = try? Data(contentsOf: f), let attrs = try? FileManager.default.attributesOfItem(atPath: f.path), let at = attrs[.modificationDate] as? Date else { return nil }
        return (String(decoding: data, as: UTF8.self), at)
    }
    /// When the body last given for [url] was a saved copy: its date.
    func savedAt(_ url: String) -> Date? { lock.lock(); defer { lock.unlock() }; return saved[url] }
    func get(_ url: String, _ callback: @escaping (String?) -> Void) {
        lock.lock(); let hit = cache[url]; lock.unlock()
        if let h = hit, h.0 > Date() { callback(h.1); return }
        // DOC's alerts come through the site's relay first (cached at the edge, as the website
        // reads them), and from DOC itself when the relay cannot be reached.
        if url.hasPrefix(LiveStore.DOC_ALERTS) {
            fetch(LiveStore.RELAY + String(url.dropFirst(LiveStore.DOC_ALERTS.count))) { [weak self] relayed in
                if let r = relayed, r.ktrim.hasPrefix("{\"alerts\"") { self?.done(url, r, callback) }
                else { self?.fetch(url) { self?.done(url, $0, callback) } }
            }
        } else { fetch(url) { [weak self] in self?.done(url, $0, callback) } }
    }
    static let DOC_ALERTS = "https://www.doc.govt.nz/api/alerts/guid/"
    static let RELAY = "https://razorbackmaps.co.nz/api/doc-alerts/"
    private func fetch(_ url: String, _ got: @escaping (String?) -> Void) {
        guard let u = URL(string: url) else { got(nil); return }
        var request = URLRequest(url: u); request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            got(error == nil && status == 200 ? data.map { String(decoding: $0, as: UTF8.self) } : error == nil && status == 204 ? "[]" : nil)
        }.resume()
    }
    private func done(_ url: String, _ fetched: String?, _ callback: @escaping (String?) -> Void) {
            var body = fetched
            var fromSaved = false
            if let b = body {
                self.save(url, url.hasPrefix(TeAraroa.TRUST_API) ? (TeAraroa.Alert.trustAlertsOnly(b) ?? b) : b)
                self.lock.lock(); self.saved[url] = nil; self.lock.unlock()
            } else if let (s, at) = self.load(url) {
                body = s; fromSaved = true
                self.lock.lock(); self.saved[url] = at; self.lock.unlock()
            }
            self.lock.lock(); self.cache[url] = (Date().addingTimeInterval(body != nil && !fromSaved ? 600 : 60), body); self.lock.unlock()
            DispatchQueue.main.async { callback(body) }
    }
}

/// Text with tappable parts (Android's ClickableSpan): strings, and (text, action) pairs in orange.
final class LinkText: UITextView, UITextViewDelegate {
    private var actions: [() -> Void] = []
    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false; isScrollEnabled = false; backgroundColor = .clear; textContainerInset = .zero; textContainer.lineFragmentPadding = 0
        delegate = self; linkTextAttributes = [.foregroundColor: NativeUi.orange]
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ parts: [Any], _ size: CGFloat, _ color: UIColor) {
        let out = NSMutableAttributedString(); actions = []
        let style = NSMutableParagraphStyle(); style.lineSpacing = 2
        for part in parts {
            if let (text, go) = part as? (String, () -> Void) {
                out.append(NSAttributedString(string: text, attributes: [.font: NativeUi.font(size), .link: URL(string: "action://\(actions.count)")!, .paragraphStyle: style]))
                actions.append(go)
            } else { out.append(NSAttributedString(string: "\(part)", attributes: [.font: NativeUi.font(size), .foregroundColor: color, .paragraphStyle: style])) }
        }
        attributedText = out
    }
    func textView(_ textView: UITextView, shouldInteractWith url: URL, in range: NSRange, interaction: UITextItemInteraction) -> Bool {
        if url.scheme == "action", let i = Int(url.host ?? ""), i < actions.count { actions[i]() }
        return false
    }
}

// ---- Te Araroa offline: the map along a stretch of trail and what a walker needs
// with it (TeAraroaOffline, TileLoader.downloadRegion) ----
extension TrackSheet {
    /// One region of a Te Araroa download: its name, the sections whose huts and alerts come
    /// with it, and its map cells (worked out off the main thread).
    struct TaPart { let title: String; let sections: [TeAraroa.Section]; let cells: () -> [Int: Int] }
    /// Downloads [parts] one after another (each its own saved region); stops when one is
    /// stopped or fails. [finished]: true when all are saved, and a line to show.
    func downloadTaParts(_ parts: [TaPart], _ base: MapSettings.Base, _ finished: @escaping (Bool, String) -> Void) -> Bool {
        guard let d = teAraroa, !taDownloading, !parts.isEmpty else { return false }
        func run(_ k: Int) {
            let part = parts[k]
            parse.async { [weak self] in
                let cells = part.cells()
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    let started = self.startTaOffline(d, part.title, part.sections, cells, base) { [weak self] in
                        guard let self = self else { return }
                        let outcome = self.loader.lastDownloadOutcome
                        if outcome != "Ready" {
                            self.taDownloading = false
                            let why = outcome == "cancelled" ? "stopped" : "could not finish (no connection or the map server is busy)"
                            finished(false, "\(part.title) \(why). Offline maps lists what was saved; resume it there.")
                        } else if k + 1 < parts.count { run(k + 1) }
                        else { self.taDownloading = false; finished(true, parts.count == 1 ? "\(part.title) is saved for offline." : "All \(parts.count) parts are saved for offline.") }
                    }
                    if !started { self.taDownloading = false; finished(false, "Another map download is running. Try again when it finishes.") }
                }
            }
        }
        taDownloading = true; run(0); return true
    }
    /// One region of a Te Araroa download: the map [cells] and what a walker needs along [sections].
    private func startTaOffline(_ d: TeAraroa, _ title: String, _ sections: [TeAraroa.Section], _ cells: [Int: Int], _ base: MapSettings.Base, _ done: @escaping () -> Void) -> Bool {
        let extra: ((String) -> Data?) -> Void = { get in
            var seen = Set<String>()
            func once(_ url: String) -> Data? { seen.insert(url).inserted ? get(url) : nil }
            for (step, s) in sections.enumerated() {
                _ = get("\(TileLoader.STEP)\(step)/\(sections.count)")
                // The Trust's alerts: saved for offline, reduced to the alerts (shown with
                // their date); not kept in the region (each section's data is ~600 KB).
                let alertsUrl = TeAraroa.trackApi(s.slug)
                if let body = TrackSheet.blockingGet(alertsUrl), let kept = TeAraroa.Alert.trustAlertsOnly(body) { LiveStore.shared.save(alertsUrl, kept) }
                let line = d.line(s)
                if line.count < 2 { continue }
                // As the section's page asks for them: DOC's huts along it and their pages.
                guard let b = DocTracks.bounds(line) else { continue }
                let stops = once(DocTracks.hutsUrl(b)).map { DocTracks.stops(DocTracks.parseHuts(String(decoding: $0, as: UTF8.self)), line) } ?? []
                _ = once(DocTracks.hutPagesUrl(b))
                for st in stops {
                    let p = st.hut.point
                    _ = once(DocTracks.hutAssetsUrl(p.longitude, p.latitude))
                    let pages = once(DocTracks.hutPagesNearUrl(p.longitude, p.latitude)).map { DocTracks.parseHutPages(String(decoding: $0, as: UTF8.self)) }
                    if let pages = pages, let page = DocTracks.matchHut(pages, st.hut.name, p, { $0.name }, { $0.point })?.page, page.hasPrefix("https://") { _ = once(page) }
                }
            }
        }
        // Progress shows as every download's does: the bar on the offline page and the chip on the map.
        let status: (String) -> Void = { _ in }
        let lines = sections.map { d.line($0) }.filter { $0.count >= 2 }
        return (try? onOfflineDownload(title, cells, base, extra, lines, { p in status("Downloading \(title) · \(p)") }, done)) ?? false
    }
    /// A JSON GET on the calling (background) thread, nil unless 200.
    static func blockingGet(_ url: String) -> String? {
        guard let u = URL(string: url) else { return nil }
        var request = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let done = DispatchSemaphore(value: 0)
        var body: String?
        URLSession.shared.dataTask(with: request) { data, response, error in
            if error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let d = data { body = String(decoding: d, as: UTF8.self) }
            done.signal()
        }.resume()
        done.wait()
        return body
    }
}
