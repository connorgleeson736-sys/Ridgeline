import UIKit

/// The summary sheet for a tapped track, DOC walk, hut, or Te Araroa page
/// (TrackSheet.kt): three stops (compact: name and figures; middle: the chart too, the
/// map usable above; full), the map never resized under it. Te Araroa's pages are in
/// TrackSheet+TeAraroa.swift.
final class TrackSheet: NSObject {
    unowned let root: UIView
    let loader: TileLoader
    // ---- Wiring (MainActivity) ----
    var onLine: ([Coordinate]?, [Coordinate]?) -> Void = { _, _ in }
    /// The line's heights are in (for its gradient on the map).
    var onHeights: ([Coordinate], [NativeGeo.ProfilePoint]) -> Void = { _, _ in }
    /// Where the part shown alone is along the line (empty: the whole line).
    func shownSpans() -> [(Double, Double)] { parts.getOrNull(selected)?.spans ?? [] }
    func gradient(_ on: Bool) { chart.gradient = on }
    var onCover: (CGFloat) -> Void = { _ in }
    var onInset: (CGFloat) -> Void = { _ in }
    var onClosed: () -> Void = {}
    var walkRoute: (String, String, @escaping MapLayers.RouteCallback) -> Void = { _, _, cb in cb(nil, [], [], nil) }
    var alongLine: ([[Coordinate]], @escaping ([(String, [Coordinate])]) -> Void) -> Void = { _, cb in cb([]) }
    var onPoint: (Coordinate?) -> Void = { _ in }
    /// The hut whose page is open: ringed on the map.
    var onHut: (Coordinate?) -> Void = { _ in }
    var onRange: ([Coordinate]) -> Void = { _ in }
    var mapLine: (String, Coordinate, @escaping ([[Coordinate]]) -> Void) -> Void = { _, _, cb in cb([]) }
    var onFit: ([Coordinate]) -> Void = { _ in }
    var walkInfo: (String) -> DocWalks.Info? = { _ in nil }
    var extendWalk: ([Coordinate], Double, @escaping ([Coordinate]?) -> Void) -> Void = { _, _, cb in cb(nil) }
    var followWalk: ([DocPages.Section], String, String, String, [[Coordinate]], [Coordinate], @escaping (WalkDirections.Result?) -> Void) -> Void = { _, _, _, _, _, _, cb in cb(nil) }
    var closeWalk: ([Coordinate], Double, Bool?, @escaping ([Coordinate]?) -> Void) -> Void = { _, _, _, cb in cb(nil) }
    var walkOptions: (String, [DocPages.Leg], [DocPages.Start], String, String, [[Coordinate]], @escaping (WalkOptions.Choice?) -> Void) -> Void = { _, _, _, _, _, _, cb in cb(nil) }
    /// Saves a line as a route in the route planner.
    var saveRoute: (String, [Coordinate]) -> Void = { _, _ in }
    /// Adds the line (or the section chosen on its graph) to Compare and opens it: name, kind, line, section.
    var onCompare: (String, String, [Coordinate], (Double, Double)?) -> Void = { _, _, _, _ in }
    /// The trail, once loaded.
    var teAraroa: TeAraroa?
    static let LOOP = JRegex("\\b(loop|circuit)\\b", ignoreCase: true)
    private var fitNext = false

    // ---- Views ----
    let panel = UIView()
    private let skirt = UIView()
    private let top = LayoutWatch()
    /// The compact stop last placed at: the header or the figures growing (a subtitle,
    /// two-line figures, a larger font) places the sheet again, as Android's layout listener.
    private var placedCompact: CGFloat = 0
    private let grip = UIView()
    let header = NativeUi.column()
    let photo = UIImageView()
    let name = UILabel()
    let subtitle = UILabel()
    private let closedBadge = PaddedLabel()
    var stats: [StatLabel] = ["Distance", "Ascent", "Descent", "Highest"].map { StatLabel($0) }
    let statsRow = UIStackView()
    /// Today's avalanche danger where the line enters a rated region (AvalancheNotice).
    let avalanche = AvalancheNotice()
    /// The last alerts shown, to show again with or without the avalanche warning.
    var lastAlerts: (() -> Void)?
    let body = NativeUi.column()
    let bodyScroll = UIScrollView()
    private weak var bodyPan: UIPanGestureRecognizer?
    let chart = ElevationProfileView()
    let intro = NativeUi.text("", 13.5)
    private let walkTitle = UILabel()
    struct Part { let title: String; let detail: String; let spans: [(Double, Double)]; let blocks: [DocPages.Block] }
    private var parts: [Part] = []
    private let fromChip = ActionButton(type: .custom), toChip = ActionButton(type: .custom)
    private let optionScroll = UIScrollView()
    private let partRow = NativeUi.row(spacing: 6)
    private let partScroll = UIScrollView()
    private let partText = NativeUi.column()
    var lineNow: [Coordinate] = []
    private var wholeStats: [String?] = [nil, nil, nil, nil]
    private var wholeSubtitle = ""
    private var selected = -1
    private var walkRef: (String, String)?
    let sections = NativeUi.column()
    private let facts = NativeUi.row(spacing: 6)
    private let factsScroll = UIScrollView()
    private let huts = NativeUi.column()
    let page = ActionButton(type: .custom)
    let backButton = ActionButton(type: .custom)
    let aside = UIView()
    let taTop = NativeUi.column()
    let taBelow = NativeUi.column()
    let docAlerts = NativeUi.column()
    /// The walk's Weather, folded first above its other sections (Weather.swift, as the website).
    let weatherBox = NativeUi.column()
    /// MetService's warnings where the line runs (first and red in the alerts box).
    var wxNow: [Weather.Warning] = []
    let taLink = NativeUi.column()
    let saveButton = ActionButton(type: .custom)
    /// Compare (or Compare section, while one is chosen on the graph or a leg is shown).
    let compareButton = ActionButton(type: .custom)
    var compareLine: [Coordinate] = []
    /// Te Araroa pages: download this stretch of trail for offline use.
    let offlineButton = ActionButton(type: .custom)
    let offlineStatus = NativeUi.text("", 12.5, color: NativeUi.muted)
    /// Starts a region download (OfflineUi.startCorridor); false if one is running.
    var onOfflineDownload: (String, [Int: Int], MapSettings.Base, @escaping ((String) -> Data?) -> Void, [[Coordinate]], @escaping (String) -> Void, @escaping () -> Void) throws -> Bool = { _, _, _, _, _, _, _ in false }
    var taDownloading = false
    /// Runs when the sheet slides up from closed (other bottom bars close).
    var onShown: () -> Void = {}
    /// Opens the Te Araroa offline bar (OfflineUi.openTeAraroa), on the leg holding the section [slug] if given.
    var onOpenTaOffline: (String?) -> Void = { _ in }
    /// Opens the offline page painted along a track's line ([title] names the download).
    var onOpenTrackOffline: ([Coordinate], String) -> Void = { _, _ in }
    let fine = NativeUi.text("", 11.5, color: NativeUi.muted)
    let prefs = UserDefaults(suiteName: "te-araroa") ?? .standard
    /// The walker's direction: northbound (Bluff to Cape Reinga) or southbound.
    var nobo: Bool
    var taNotes: [String: TeAraroa.Notes]?

    /// One figure: small muted label, larger value (as the route sheet).
    final class StatLabel: UILabel {
        var label: String
        init(_ label: String) { self.label = label; super.init(frame: .zero); numberOfLines = 2; textAlignment = .center; value(nil) }
        required init?(coder: NSCoder) { fatalError() }
        /// Nothing known for it.
        private(set) var empty = true
        func value(_ v: String?) {
            empty = v == nil; if v != nil && isHidden { isHidden = false }
            let s = NSMutableAttributedString(string: label + "\n", attributes: [.font: NativeUi.font(13 * 0.8), .foregroundColor: NativeUi.muted])
            s.append(NSAttributedString(string: v ?? "—", attributes: [.font: NativeUi.font(13 * 1.25), .foregroundColor: NativeUi.ink]))
            attributedText = s
        }
    }

    init(_ root: UIView, _ loader: TileLoader) {
        self.root = root; self.loader = loader
        nobo = (UserDefaults(suiteName: "te-araroa") ?? .standard).bool(forKey: "nobo")
        super.init()
        avalanche.onChange = { [weak self] in self?.warningsChanged() }
        panel.backgroundColor = NativeUi.paper; panel.layer.cornerRadius = 20; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.elevate(12); panel.isHidden = true
        skirt.backgroundColor = NativeUi.paper
        // Grip: the bar, Back (top left) and × (top right).
        let bar = UIView(); bar.backgroundColor = NativeUi.grip; bar.layer.cornerRadius = 2
        grip.pin(bar, width: 32, height: 4, centerX: true); bar.centerYAnchor.constraint(equalTo: grip.centerYAnchor).isActive = true
        let close = ActionButton(type: .system); close.setTitle("×", for: .normal); close.titleLabel?.font = NativeUi.buttonFont(19); close.setTitleColor(NativeUi.ink, for: .normal)
        close.accessibilityLabel = "Close track summary"; close.action = { [weak self] in self?.closeOrReturn() }
        grip.pin(close, top: 0, bottom: 0, trailing: 0, width: 46)
        NativeUi.back(backButton, ""); backButton.isHidden = true
        backButton.titleLabel?.lineBreakMode = .byTruncatingTail
        grip.pin(backButton, top: 0, leading: 0, bottom: 0); backButton.widthAnchor.constraint(lessThanOrEqualToConstant: 230).isActive = true
        backButton.action = { [weak self] in
            guard let self = self else { return }
            if self.taBack { self.stack.removeAll(); self.returnTo = nil; self.restoring = true; self.keepView = true; self.showTeAraroa(false) } else { self.goBack() }
        }
        // Header: photo, name, closed badge and subtitle, the direction switch.
        photo.contentMode = .scaleAspectFill; photo.clipsToBounds = true; photo.layer.cornerRadius = 12; photo.backgroundColor = NativeUi.line; photo.isHidden = true
        photo.widthAnchor.constraint(equalToConstant: 56).isActive = true; photo.heightAnchor.constraint(equalToConstant: 56).isActive = true
        name.font = NativeUi.font(17, bold: true); name.textColor = NativeUi.ink; name.numberOfLines = 2; name.lineBreakMode = .byTruncatingTail
        subtitle.font = NativeUi.font(12.5); subtitle.textColor = NativeUi.muted; subtitle.numberOfLines = 2
        closedBadge.text = "Closed"; closedBadge.font = NativeUi.font(11, bold: true); closedBadge.textColor = .white
        closedBadge.backgroundColor = NativeUi.rgb(196, 64, 52); closedBadge.layer.cornerRadius = 8; closedBadge.clipsToBounds = true
        closedBadge.insets = UIEdgeInsets(top: 1, left: 7, bottom: 2, right: 7); closedBadge.isHidden = true
        let titles = NativeUi.column(spacing: 2)
        titles.addArrangedSubview(name)
        let line = NativeUi.row(spacing: 6); line.addArrangedSubview(closedBadge); line.addArrangedSubview(subtitle)
        closedBadge.setContentHuggingPriority(.required, for: .horizontal)
        titles.addArrangedSubview(line)
        let topRow = NativeUi.row(spacing: 12)
        topRow.addArrangedSubview(photo); topRow.addArrangedSubview(titles); topRow.addArrangedSubview(aside)
        aside.setContentHuggingPriority(.required, for: .horizontal); aside.setContentCompressionResistancePriority(.required, for: .horizontal)
        titles.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)  // the title takes the spare width; the pill keeps to its words
        header.addArrangedSubview(topRow)
        top.pin(grip, top: 0, leading: 0, trailing: 0, height: 28)
        let headerWrap = UIView(); headerWrap.pin(header, leading: 16, bottom: 10, trailing: 16)
        headerTop = header.topAnchor.constraint(equalTo: headerWrap.topAnchor); headerTop?.isActive = true
        top.pin(headerWrap, leading: 0, bottom: 0, trailing: 0); headerWrap.topAnchor.constraint(equalTo: grip.bottomAnchor).isActive = true
        // Stats size to their text and line up by their tops.
        statsRow.axis = .horizontal; statsRow.distribution = .fillEqually; statsRow.spacing = 8; statsRow.alignment = .top
        for s in stats { s.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true; statsRow.addArrangedSubview(s) }
        // The page below the name: figures, chart, parts, text, huts, sections, links.
        func spaced(_ v: UIView, _ topGap: CGFloat, _ height: CGFloat? = nil) {
            let wrap: UIView = v === statsRow ? LayoutWatch() : UIView(); wrap.pin(v, top: topGap, leading: 0, bottom: 0, trailing: 0)
            if let h = height { v.heightAnchor.constraint(equalToConstant: h).isActive = true }
            wrap.isHidden = v.isHidden
            body.addArrangedSubview(wrap); wrappers[ObjectIdentifier(v)] = wrap
        }
        for chip in [fromChip, toChip] {
            chip.titleLabel?.font = NativeUi.font(12.5, bold: true); chip.setTitleColor(NativeUi.ink, for: .normal); chip.backgroundColor = NativeUi.chip
            chip.layer.cornerRadius = 14; chip.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
        }
        fromChip.action = { [weak self] in self?.pickOption(true) }; toChip.action = { [weak self] in self?.pickOption(false) }
        let options = NativeUi.row(spacing: 6); options.addArrangedSubview(fromChip); options.addArrangedSubview(toChip)
        TrackSheet.horizontal(optionScroll, options)
        TrackSheet.horizontal(partScroll, partRow)
        TrackSheet.horizontal(factsScroll, facts)
        walkTitle.font = NativeUi.font(14.5, bold: true); walkTitle.textColor = NativeUi.ink; walkTitle.numberOfLines = 0
        walkTitle.isUserInteractionEnabled = true
        walkTitle.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openWalkRef)))
        page.setTitle("DOC page", for: .normal); TrackSheet.outlined(page, NativeUi.orange, NativeUi.orange)
        saveButton.setTitle("Save as route", for: .normal); TrackSheet.outlined(saveButton, NativeUi.ink, NativeUi.line)
        compareButton.setTitle("Compare", for: .normal); TrackSheet.outlined(compareButton, NativeUi.ink, NativeUi.line)
        CompareStore.listen { [weak self] in self?.syncCompare() }
        offlineButton.setTitle("Download for offline", for: .normal); TrackSheet.outlined(offlineButton, NativeUi.ink, NativeUi.line)
        intro.isHidden = true
        spaced(statsRow, 0); spaced(taTop, 10); spaced(optionScroll, 8); spaced(chart, 8, 230); spaced(partScroll, 10); spaced(partText, 4)
        spaced(walkTitle, 12); spaced(intro, 12); spaced(docAlerts, 12); spaced(taBelow, 12); spaced(factsScroll, 12); spaced(huts, 10)
        spaced(weatherBox, 8); spaced(sections, 0); spaced(page, 16, 44); spaced(saveButton, 10, 44); spaced(compareButton, 10, 44); spaced(offlineButton, 10, 44); spaced(offlineStatus, 6); spaced(taLink, 16); spaced(fine, 14)
        for v in [taTop, optionScroll, partScroll, partText, walkTitle, intro, docAlerts, taBelow, factsScroll, huts, weatherBox, sections, page, saveButton, compareButton, offlineButton, offlineStatus, taLink, fine] as [UIView] { show(v, false) }
        bodyScroll.showsVerticalScrollIndicator = false; bodyScroll.alwaysBounceVertical = true
        bodyScroll.pin(body, top: 0, leading: 16, bottom: 18, trailing: 16)
        body.widthAnchor.constraint(equalTo: bodyScroll.widthAnchor, constant: -32).isActive = true
        panel.pin(top, top: 0, leading: 0, trailing: 0)
        panel.pin(bodyScroll, leading: 0, bottom: 0, trailing: 0); bodyScroll.topAnchor.constraint(equalTo: top.bottomAnchor).isActive = true
        panel.pin(skirt, leading: 0, trailing: 0, height: 120); skirt.topAnchor.constraint(equalTo: panel.bottomAnchor).isActive = true
        // Drags on the grip and header move the sheet; a tap steps it up.
        top.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        top.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapTop)))
        // Compact, vertical drags on the figures move the sheet too (the page does not scroll there).
        let bodyPan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:))); bodyPan.delegate = self
        bodyScroll.addGestureRecognizer(bodyPan); self.bodyPan = bodyPan
        chart.onInspect = { [weak self] p, _ in if self?.chart.rangeEnds() == nil { self?.onPoint(p.point) } }
        chart.onRange = { [weak self] _ in
            guard let self = self else { return }
            if let ends = self.chart.rangeEnds() { self.onPoint(nil); self.onRange([ends.0, ends.1]) } else { self.onRange([]) }
            self.syncCompare()
        }
        chart.onLeave = { [weak self] in self?.onPoint(nil); self?.onRange([]) }
        chart.message = ""
        let refit: () -> Void = { [weak self] in
            guard let self = self, self.visible, !self.dragging, self.level < 2, abs(self.compact() - self.placedCompact) > 0.5 else { return }
            self.place(true)
        }
        top.onLayout = refit
        (wrappers[ObjectIdentifier(statsRow)] as? LayoutWatch)?.onLayout = refit
    }
    private var wrappers: [ObjectIdentifier: UIView] = [:]
    /// Shows or hides a page element (with its spacing).
    func show(_ v: UIView, _ on: Bool) { v.isHidden = !on; wrappers[ObjectIdentifier(v)]?.isHidden = !on }
    func shown(_ v: UIView) -> Bool { !(wrappers[ObjectIdentifier(v)]?.isHidden ?? v.isHidden) }
    private static func horizontal(_ scroll: UIScrollView, _ row: UIStackView) {
        scroll.showsHorizontalScrollIndicator = false
        scroll.pin(row, top: 0, leading: 0, bottom: 0, trailing: 0)
        row.heightAnchor.constraint(equalTo: scroll.heightAnchor).isActive = true
    }
    static func outlined(_ b: ActionButton, _ text: UIColor, _ line: UIColor) {
        b.titleLabel?.font = NativeUi.font(14, bold: true); b.setTitleColor(text, for: .normal)
        b.layer.cornerRadius = 12; b.layer.borderWidth = 1; b.layer.borderColor = line.cgColor
    }
    /// Adds the sheet to the screen (in front of the map, behind the layers panel).
    func attach() {
        root.pin(panel, leading: 0, bottom: 0, trailing: 0, guide: root.safeAreaLayoutGuide)
        heightConstraint = panel.heightAnchor.constraint(equalToConstant: 400); heightConstraint?.isActive = true
    }
    private var heightConstraint: NSLayoutConstraint?

    // ---- Stops ----
    private(set) var visible = false
    /// -1 peek (the name row only), 0 compact (title and stats), 1 middle (the chart too; the
    /// map usable above), 2 full.
    private var level = 0
    var levelIsCompact: Bool { level == 0 }
    private var dragging = false, startShift: CGFloat = 0
    private func inner() -> CGFloat { let h = root.safeAreaLayoutGuide.layoutFrame.height; return h > 0 ? h : UIScreen.main.bounds.height }
    private func full() -> CGFloat { (inner() * 0.86).rounded() }
    /// Collapsed: the name and photo, and the figures below them.
    private func compact() -> CGFloat {
        let headerHeight = header.bounds.height > 0 ? header.bounds.height + 10 : 74
        // The figures and the gap below them (8: the chart starts there, none of it showing).
        let figures = shown(statsRow) ? (statsRow.bounds.height > 0 ? statsRow.bounds.height : 44) + 8 : 0
        return 28 + headerHeight + figures
    }
    /// Middle: the chart and the chips below it, with the map still usable above.
    private func middle() -> CGFloat { min(max(compact() + 300, (inner() * 0.55).rounded()), full()) }
    /// Peek: the grip and the name row only.
    /// Peek: the grab handle only (the name, × and back fade away; dragged or tapped up again).
    private func peek() -> CGFloat { SheetMotion.strip }
    private func stop(_ l: Int) -> CGFloat { l < 0 ? peek() : l == 0 ? compact() : l == 1 ? middle() : full() }
    private func cover() { cover(panel.transform.ty) }
    /// The map's cover with the sheet slid down by [ty] (as drawn while it animates).
    private func cover(_ ty: CGFloat) { onCover(visible && !panel.isHidden ? max(0, full() - ty) : 0) }
    private let slide = SlideFollower()
    func place(_ animate: Bool) {
        // Lowest: the handle only. Below it the sheet runs on under the home bar, where the name,
        // photo and figures would otherwise show: they fade away with the header.
        SheetMotion.stripHeader(Array(grip.subviews.dropFirst()) + top.subviews.filter { $0 !== grip } + [bodyScroll], hidden: level == -1)
        root.layoutIfNeeded()
        if heightConstraint?.constant != full() { heightConstraint?.constant = full(); root.layoutIfNeeded() }
        let shown = stop(level), target = max(0, full() - shown)
        placedCompact = compact()
        onInset(shown)
        // Below the middle stop its lower part is off screen: its page ends that much lower down.
        bodyScroll.contentInset.bottom = target
        // Compact and lower, the page does not scroll (that showed the chart's top under the
        // figures): a drag there moves the sheet, as on Android.
        bodyScroll.isScrollEnabled = level >= 1
        if level < 1 && bodyScroll.contentOffset.y != 0 { bodyScroll.setContentOffset(.zero, animated: animate) }
        if animate {
            SheetMotion.animate(SheetMotion.slideTime, { self.panel.transform = CGAffineTransform(translationX: 0, y: target) })
            // The map and its chrome follow the sheet's top as it slides.
            slide.follow(panel, for: SheetMotion.slideTime) { [weak self] ty in self?.cover(ty) }
        } else { slide.stop(); panel.transform = CGAffineTransform(translationX: 0, y: target); cover() }
        grip.accessibilityLabel = level == 2 ? "Collapse track summary" : "Expand track summary"
    }
    func settle(_ l: Int) { level = l.coerceIn(-1, 2); if level <= 0 { bodyScroll.setContentOffset(.zero, animated: true) }; place(true) }
    @objc private func tapTop() { settle(level < 2 ? level + 1 : 1) }
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            // Caught mid-slide: it stays where it is drawn.
            let drawn = (panel.layer.presentation() ?? panel.layer).affineTransform().ty
            dragging = true; slide.stop(); panel.layer.removeAllAnimations()
            panel.transform = CGAffineTransform(translationX: 0, y: drawn); startShift = drawn
            // Pulled up from the lowest stop: what faded comes back as it rises.
            if level == -1 { SheetMotion.stripHeader(top.subviews.filter { $0 !== grip } + [bodyScroll], hidden: false) }
        case .changed:
            let y = (startShift + g.translation(in: root).y).coerceIn(0, max(0, full() - peek()))
            panel.transform = CGAffineTransform(translationX: 0, y: y); cover()
        case .ended, .cancelled, .failed:
            if !dragging { return }
            dragging = false
            if g.state != .ended { settle(level); return }
            // As every bottom bar (SheetMotion): a fling carries on; down to the peek at most (only × closes).
            let i = SheetMotion.release((-1...2).map { stop($0) }, shown: full() - panel.transform.ty, speed: -g.velocity(in: root).y,
                                        moved: -g.translation(in: root).y, level: level + 1, closable: false)
            settle(i - 1)
        default: break
        }
    }

    // ---- Pages ----
    var request = 0
    var link = ""
    /// The next page keeps the sheet where it is (Te Araroa's previous and next).
    var keepStop = false
    /// While set: the next track or walk asked for is looked up out of sight (the bar stays down)
    /// and its line handed here with its name and kind, once: Compare's add from a tap on the map.
    var quiet: ((String, String, [Coordinate]) -> Void)?
    /// Clears the sheet for a new track or hut and slides it up.
    @discardableResult func begin(_ title: String, _ hut: Bool) -> Int {
        request += 1; let id = request; let wasVisible = visible, looking = quiet != nil
        if !(keepStop && visible) { level = 0 }
        defer { if !wasVisible && !looking { onShown() } }
        keepStop = false
        if !looking { visible = true }; link = ""; sectionOf = false; parts = []; partRow.arrangedSubviews.forEach { $0.removeFromSuperview() }; show(partScroll, false)
        choice = nil; show(optionScroll, false); pageWords = ""; nearHuts = []; pageLegs = []
        partText.arrangedSubviews.forEach { $0.removeFromSuperview() }; show(partText, false); walkRef = nil
        name.text = title; subtitle.text = ""; subtitle.isHidden = true; wholeSubtitle = ""; closedBadge.isHidden = true; subtitle.numberOfLines = 2
        photo.image = nil; photo.isHidden = true
        let labels = hut ? ["Bunks", "Elevation", "Bookings", "From road"] : ["Distance", "Ascent", "Descent", "Highest"]
        for (i, s) in stats.enumerated() { s.label = labels[i]; s.value(nil); s.isHidden = hut && i == 3 }
        chart.data([]); chart.markers = []; chart.message = ""; show(chart, !hut)
        trackTitle = title; show(walkTitle, false); clear(sections)
        show(intro, false); intro.text = ""; show(factsScroll, false); facts.arrangedSubviews.forEach { $0.removeFromSuperview() }; clear(huts); show(page, false); page.setTitle("DOC page", for: .normal)
        aside.subviews.forEach { $0.removeFromSuperview() }; clear(taTop); clear(taBelow); clear(docAlerts); lastAlerts = nil; wxNow = []; clear(weatherBox); clear(taLink)
        show(saveButton, false); show(compareButton, false); compareLine = []; show(offlineButton, false); show(offlineStatus, false); show(fine, false); show(statsRow, true)
        onLine(nil, nil); onPoint(nil); onHut(nil); onRange([]); loader.cancelTrackProfile(); chart.showAll(); lineNow = []; avalanche.update([], nil)
        if looking { return id }
        if panel.isHidden { panel.isHidden = false; root.layoutIfNeeded(); panel.transform = CGAffineTransform(translationX: 0, y: full()) }
        // In front of the map and its controls; behind the layers panel when it is open.
        root.bringSubviewToFront(panel)
        for v in root.subviews where v is PassThroughView { root.bringSubviewToFront(v) }
        DispatchQueue.main.async { [weak self] in if self?.request == id { self?.place(true) } }
        return id
    }
    func clear(_ s: UIStackView) { s.arrangedSubviews.forEach { $0.removeFromSuperview() }; show(s, false) }

    /// A tapped track by its map name; [walkOf]: the walk the map gives this track.
    func show(_ trackName: String, _ at: Coordinate, _ walkOf: String? = nil) {
        remember({ [weak self] in self?.show(trackName, at, walkOf) }, false, label: shortName(trackName))
        let id = begin(trackName, false); fitNext = false
        var walk: DocTracks.Walk?, track: DocTracks.Track?, walkDone = false, trackDone = false, lineStarted = false
        var mapped: [Coordinate]?, nameDone = false, placeStarted = false
        var byName: DocTracks.Walk?, byPlace: DocTracks.Walk?, placeDone = false, placeMeters = 0.0
        func geometry(_ line: [Coordinate]) { if id != request { return }; lineFound(id, line) }
        func decide() {
            guard let map = mapped, !lineStarted else { return }
            // The map's own track first (what is drawn); DOC's lines only when the map has none.
            if map.count >= 2 { lineStarted = true; geometry(map); return }
            if !walkDone || !trackDone { return }
            lineStarted = true
            let pieces = track?.paths ?? []
            func fallback() { geometry(pieces.isEmpty ? [] : DocTracks.chain(pieces, at)) }
            guard let guid = walk?.guid else { fallback(); return }
            fetch(DocTracks.lineUrl(guid), { DocTracks.chain(DocTracks.parseLines(TrackSheet.text($0)), at) }) { [weak self] found in
                guard let self = self else { return }
                let line = found ?? []
                func near(_ l: [Coordinate]) -> Bool { l.count >= 2 && l.map { DocTracks.meters($0, at) }.min()! < 2000 }
                if near(line) { geometry(line); return }
                // DOC's service no longer has some walks' lines: the copy bundled with the app.
                self.parse.async {
                    let kept = DocTracks.chain(WalkLines.get(self.loader.assets, guid), at)
                    DispatchQueue.main.async { if near(kept) { geometry(kept) } else { fallback() } }
                }
            }
        }
        func walkFound(_ w: DocTracks.Walk?, _ fromName: Bool) {
            if id != request || walkDone { return }
            let collection = w != nil && DocWalks.collection(w!.name)
            // The track is the DOC walk: the walk's own summary. A collection stays on the track.
            if let w = w, let guid = w.guid, !collection, fromName || DocWalks.sameName(trackName, w.name) || DocTracks.length(mapped ?? []) >= 0.6 * placeMeters {
                showWalk(guid, w.name.isBlank ? trackName : w.name, at, mapName: trackName); return
            }
            // Found by place and longer than the track: the track is one section of it.
            let partOf = w != nil && !fromName
            walk = w; walkDone = true
            if let w = w { applyWalk(id, w, partOf: partOf) }
            sectionOf = partOf; describe(walk, track); decide()
            if partOf, let w = w, let guid = w.guid { legOf(id, guid, w.page, mapped ?? []) }
        }
        func resolve() { if !nameDone { return }; if byName != nil { walkFound(byName, true) } else if placeDone { walkFound(byPlace, false) } }
        func linkPage(_ guid: String) -> String { "https://www.doc.govt.nz/link/\(guid.replacingOccurrences(of: "-", with: "")).aspx" }
        func matchByPlace() {
            guard let map = mapped, !placeStarted else { return }
            placeStarted = true
            if let of = walkOf {
                placeMeters = Double.greatestFiniteMagnitude
                fetch(DocTracks.walkByGuidUrl(of), { DocTracks.parseWalks(TrackSheet.text($0)).first }) { [weak self] w in
                    byPlace = w ?? DocTracks.Walk(self?.walkInfo(of)?.name ?? "", "", "", "", "", linkPage(of), nil)
                    placeDone = true; resolve()
                }
                return
            }
            guard map.count >= 2, let b = DocTracks.bounds(map, 150.0) else { placeDone = true; resolve(); return }
            fetch(DocTracks.linesNearUrl(b), { DocTracks.alongTrack(DocTracks.parseWalkLines(TrackSheet.text($0)), map) }) { [weak self] line in
                guard let self = self, id == self.request else { return }
                guard let line = line else { placeDone = true; resolve(); return }
                placeMeters = line.meters
                self.fetch(DocTracks.walkByGuidUrl(line.guid), { DocTracks.parseWalks(TrackSheet.text($0)).first }) { [weak self] w in
                    byPlace = w ?? DocTracks.Walk(self?.walkInfo(line.guid)?.name ?? "", "", "", "", "", linkPage(line.guid), nil)
                    placeDone = true; resolve()
                }
            }
        }
        mapLine(trackName, at) { [weak self] paths in guard let self = self, id == self.request else { return }; mapped = DocTracks.chain(paths, at, 25.0); decide(); matchByPlace() }
        fetch(DocTracks.walkUrl(trackName, at.longitude, at.latitude), { DocTracks.nearestWalk(DocTracks.parseWalks(TrackSheet.text($0)), at) }) { [weak self] found in
            guard let self = self, id == self.request else { return }
            nameDone = true; byName = found; resolve()
        }
        fetch(DocTracks.trackUrl(trackName, at.longitude, at.latitude), { DocTracks.parseTracks(TrackSheet.text($0)) }) { [weak self] found in
            guard let self = self, id == self.request else { return }
            let all = found ?? []
            // Pieces of the tapped track only: the nearest piece and those chained to it.
            func nearest(_ t: DocTracks.Track) -> Double { t.paths.flatMap { $0 }.map { DocTracks.meters($0, at) }.min() ?? Double.greatestFiniteMagnitude }
            if let n = all.minByOrNull(nearest), nearest(n) < 1500 {
                track = DocTracks.Track(n.name, n.status, n.category, n.dogs, n.type, n.meters, all.flatMap { $0.paths })
            }
            trackDone = true; describe(walk, track); decide()
        }
    }
    // Navigation: what is shown now, what a hut was opened from, and pages to go back to.
    var current: (() -> Void)?
    private var currentIsHut = false
    var returnTo: (() -> Void)?
    var restoring = false
    var keepView = false
    var stack: [(String, () -> Void)] = []
    private var currentLabel = ""
    var currentTa = false
    var taBack = false
    /// A Te Araroa page is open (taps on the trail stay in it).
    var inTeAraroa: Bool { visible && currentTa }
    /// [push]: Back returns to the page open now (always so from a Te Araroa page).
    func remember(_ again: @escaping () -> Void, _ hut: Bool, label: String = "", ta: Bool = false, push: Bool = false) {
        if quiet != nil { return }
        if restoring { restoring = false }
        else if (push || currentTa) && visible, let c = current { stack.append((currentLabel.isBlank ? "Back" : currentLabel, c)); returnTo = nil }
        // Another track or walk from the one open: Back returns to it.
        else if !hut && !ta && visible && label != currentLabel, let c = current { stack.append((currentLabel.isBlank ? "Back" : currentLabel, c)); returnTo = nil }
        else {
            stack.removeAll()
            if hut { if visible && !currentIsHut, let c = current { returnTo = c } else if !visible { returnTo = nil } } else { returnTo = nil }
        }
        current = again; currentIsHut = hut; currentLabel = label; currentTa = ta; taBack = false
        NativeUi.back(backButton, "", to: stack.last?.0 ?? ""); backButton.isHidden = stack.isEmpty; spaceBack()
    }
    private var headerTop: NSLayoutConstraint?
    /// With Back showing (top left), the name sits a little lower, clear of the arrow.
    private func spaceBack() { let top: CGFloat = backButton.isHidden ? 0 : 8; if headerTop?.constant != top { headerTop?.constant = top } }
    /// The track or walk shown now (not a hut or Te Araroa page): its line, and how to come
    /// back to its page with the map left where it is. Nil when none is up.
    func trackShown() -> ([Coordinate], () -> Void)? {
        guard visible, !currentIsHut, !currentTa, let again = current, lineNow.count >= 2 else { return nil }
        return (lineNow, { [weak self] in self?.restoring = true; self?.keepView = true; again() })
    }
    /// Back (top left) to [again], outside the sheet: the route this page was opened over.
    /// How to bring back the page shown now (any page), framed again; nil when none is up.
    func pageAgain() -> (() -> Void)? {
        guard visible, let again = current else { return nil }
        return { [weak self] in self?.restoring = true; self?.keepView = false; again() }
    }
    func backTo(_ label: String = "Route", _ again: @escaping () -> Void) {
        stack.insert((label, { [weak self] in self?.restoring = false; self?.keepView = false; self?.hide(); again() }), at: 0); returnTo = nil
        NativeUi.back(backButton, "", to: stack.last?.0 ?? ""); backButton.isHidden = false; spaceBack()
    }
    private func goBack() { guard let (_, again) = stack.popLast() else { return }; restoring = true; keepView = true; again() }
    /// The X (and back at the lowest stop): to the track a hut was opened from, else closed.
    func closeOrReturn() {
        if let again = returnTo, visible { returnTo = nil; restoring = true; keepView = true; again() } else { hide() }
    }
    func hide() {
        returnTo = nil; stack.removeAll(); backButton.isHidden = true; spaceBack(); currentTa = false; taBack = false
        if !visible { return }
        visible = false; request += 1; loader.cancelTrackProfile(); onLine(nil, nil); onPoint(nil); onHut(nil); onRange([]); chart.clearInspection()
        onInset(0); onClosed()
        let full = self.full()
        SheetMotion.animate(SheetMotion.closeTime, { self.panel.transform = CGAffineTransform(translationX: 0, y: full) }) { _ in
            if !self.visible { self.slide.stop(); self.panel.isHidden = true }
            self.onCover(0); self.onClosed()
        }
        // As on Android: the map follows the sheet down (visible is already false here).
        slide.follow(panel, for: SheetMotion.closeTime) { [weak self] ty in self?.onCover(max(0, full - ty)) }
    }
    func back() -> Bool { if !visible { return false }; if level > 0 { settle(level - 1) } else if !stack.isEmpty { goBack() } else { closeOrReturn() }; return true }

    /// A DOC walk: its details and line, followed on the map's tracks. [mapName]: the map's name for the tapped track.
    func showWalk(_ guid: String, _ label: String, _ at: Coordinate, fit: Bool = false, mapName: String? = nil) {
        remember({ [weak self] in self?.showWalk(guid, label, at, fit: false, mapName: mapName) }, false, label: shortName(label))
        let info = walkInfo(guid)
        let id = begin(info.map { $0.name.isBlank ? label : $0.name } ?? label, false); fitNext = fit
        if let i = info { setSubtitle([i.difficulty, i.time].filter { !$0.isBlank }.joined(separator: " · ")) }
        var listed = false
        fetch(DocTracks.walkByGuidUrl(guid), { DocTracks.parseWalks(TrackSheet.text($0)).first }) { [weak self] w in
            guard let self = self, id == self.request, let w = w else { return }
            listed = true; self.applyWalk(id, w, withPage: false)
        }
        let pageUrl = info?.page ?? "https://www.doc.govt.nz/link/\(guid.replacingOccurrences(of: "-", with: "")).aspx"
        docAlertsFor(id, guid, pageUrl)
        walkRoute(guid, pageUrl) { [weak self] route, pageSections, docPaths, overview in
            guard let self = self, id == self.request else { return }
            if let o = overview {
                if !o.title.isBlank { self.name.text = o.title }
                if self.wholeSubtitle.isEmpty { self.setSubtitle([o.difficulty, o.time].filter { !$0.isBlank }.joined(separator: " · ")) }
                if !listed {
                    if !o.intro.isBlank && (self.intro.text ?? "").isEmpty { self.intro.text = o.intro; self.show(self.intro, true) }
                    if self.photo.isHidden { self.thumbnail(id, o.image) }
                }
            }
            if pageUrl.hasPrefix("https://") { self.link = pageUrl; self.show(self.page, true); self.page.action = { [weak self] in self?.open(self?.link ?? "") } }
            if !pageSections.isEmpty { self.showSections(pageSections) }
            // DOC's pieces as one route (DocRoute): split where they meet, a loop closed at its
            // car park, side trips left out. Without a DOC line, the map's tracks of the walk's name.
            let line = DocRoute.route(docPaths, WalkRoutes.stated(overview?.distance ?? ""))
            if line.count >= 2 { self.lineFound(id, line, pieces: docPaths) }
            else {
                let walkName = self.name.text ?? label
                self.mapLine(walkName, at) { [weak self] paths in guard let self = self, id == self.request else { return }; self.lineFound(id, DocTracks.chain(paths, at)) }
            }
        }
    }
    /// DOC's ways to walk the walk in view (WalkOptions) and the one shown.
    private var choice: WalkOptions.Choice?, choiceStart = 0, choiceEnd = 0, choiceLevel = ""
    private var pageLegs: [DocPages.Leg] = []
    func showChoice(_ id: Int, _ c: WalkOptions.Choice, _ difficulty: String) {
        choice = c; choiceLevel = difficulty; choiceStart = c.options[0].start; choiceEnd = c.options[0].end; showOption(id)
    }
    private func showOption(_ id: Int) {
        guard let c = choice, let o = c.option(choiceStart, choiceEnd) else { return }
        let starts = c.starts.indices.filter { s in c.options.contains { $0.start == s } }, ends = c.ends.indices.filter { c.option(choiceStart, $0) != nil }
        fromChip.setTitle(starts.count > 1 ? "From \(c.starts[choiceStart])  ▾" : "From \(c.starts[choiceStart])", for: .normal)
        toChip.setTitle(ends.count > 1 ? "To \(c.ends[choiceEnd])  ▾" : "To \(c.ends[choiceEnd])", for: .normal)
        toChip.isHidden = c.ends[choiceEnd].isBlank
        fromChip.isEnabled = starts.count > 1; toChip.isEnabled = ends.count > 1
        show(optionScroll, c.options.count > 1)
        setSubtitle([choiceLevel, (o.leg?.time ?? "").isBlank ? o.time : o.leg!.time].filter { !$0.isBlank }.joined(separator: " · "))
        var found: [Part] = []
        for (n, spans) in DocTracks.namedSpans(o.pieces, o.line) where !DocWalks.sameName(n, name.text ?? "") { found.append(Part(title: n, detail: "", spans: spans, blocks: [])) }
        onRange([]); chart.showAll(); lineFound(id, o.line, found, oriented: true)
    }
    private func pickOption(_ start: Bool) {
        guard let c = choice else { return }
        let items: [(Int, String)] = start ? c.starts.indices.filter { s in c.options.contains { $0.start == s } }.map { ($0, c.starts[$0]) }
            : c.ends.indices.filter { c.option(choiceStart, $0) != nil }.map { ($0, c.ends[$0]) }
        Popups.menu(start ? fromChip : toChip, items.map { (i, t) in Popups.Item((start ? "From " : "To ") + t) { [weak self] in
            guard let self = self else { return }
            if start { self.choiceStart = i; if c.option(i, self.choiceEnd) == nil { self.choiceEnd = c.options.first { $0.start == i }!.end } } else { self.choiceEnd = i }
            self.showOption(self.request)
        } })
    }
    /// A hut or bivouac: DOC's category, bunks, bookings, walk from the road end,
    /// facilities, photo, page text, and its elevation.
    func showHut(_ hutName: String, _ at: Coordinate) {
        let trackLine = lineNow
        remember({ [weak self] in self?.showHut(hutName, at) }, true)
        let id = begin(hutName, true); fitNext = false
        // Opened from a track (its × goes back there): the track stays drawn under the hut.
        if returnTo != nil && trackLine.count >= 2 { onLine(trackLine, nil) }
        // A ring marks it; a dot in it only where huts are not shown.
        let map = loader.mapSettings.state
        onPoint(map.base == .TOPO || map.huts ? nil : at); onHut(at); onTeAraroa(id, at)
        // DOC's summary of the hut, bundled: shown at once (and offline); its live page's lead otherwise.
        let bundled = DocSummaries.get(loader.assets).hut(hutName, at)
        if !bundled.isBlank { intro.text = bundled; show(intro, true) }
        loader.trackProfile([at, Coordinate(at.longitude + 0.00002, at.latitude)]) { [weak self] values, _ in
            guard let self = self, id == self.request, let h = values.first?.height else { return }
            self.stats[1].value(TrackSheet.metres(h))
        }
        var asset: DocTracks.HutAsset?, hutPage: DocTracks.HutPage?
        // What DOC does not say (many huts have no walk time from the road) is left out, not dashed.
        var answers = 0
        let answered = { [weak self] in answers += 1; if answers == 2 { for s in self?.stats ?? [] where s.empty { s.isHidden = true } } }
        func describeHut() {
            // The map names some huts only "Hut" or "Bivouac": DOC's name instead.
            if hutName == "Hut" || hutName == "Bivouac", let n = hutPage?.name ?? asset?.name, !n.isBlank { name.text = n }
            let c = asset?.category ?? ""
            let category = c.isBlank || JRegex("hut|biv", ignoreCase: true).containsMatchIn(c) ? c : "\(c) hut"
            setSubtitle([category, hutPage?.place ?? ""].filter { !$0.isBlank }.joined(separator: " · "))
            closedBadge.isHidden = asset?.closed != true
            if let a = asset {
                if let m = JRegex("\\d+").find(a.bunks), let n = m[0] { stats[0].value(n) }
                if !a.roadEnd.isBlank { stats[3].value(a.roadEnd.replacingOccurrences(of: " hours", with: " hr").replacingOccurrences(of: " hour", with: " hr")) }
            }
            if let p = hutPage { stats[2].value(p.bookable ? "Required" : "Not needed") }
            facts.arrangedSubviews.forEach { $0.removeFromSuperview() }
            var seen = Set<String>()
            let list = hutPage?.facilities ?? [asset?.facilities ?? ""].filter { !$0.isBlank }
            for v in list { let t = (v.components(separatedBy: " - ").first ?? v).ktrim; if seen.insert(t).inserted { facts.addArrangedSubview(chip(t)) } }
            show(factsScroll, !facts.arrangedSubviews.isEmpty)
        }
        fetch(DocTracks.hutAssetsUrl(at.longitude, at.latitude), { DocTracks.matchHut(DocTracks.parseHutAssets(TrackSheet.text($0)), hutName, at, { $0.name }, { $0.point }) }) { [weak self] found in
            guard let self = self, id == self.request else { return }
            asset = found; describeHut(); answered()
        }
        fetch(DocTracks.hutPagesNearUrl(at.longitude, at.latitude), { DocTracks.matchHut(DocTracks.parseHutPages(TrackSheet.text($0)), hutName, at, { $0.name }, { $0.point }) }) { [weak self] found in
            guard let self = self, id == self.request else { return }
            if let found = found { hutPage = found; describeHut() }
            answered()
            guard let found = found else { return }
            if found.page.hasPrefix("https://") { self.link = found.page; self.show(self.page, true); self.page.action = { [weak self] in self?.open(self?.link ?? "") }; self.pageText(id, found.page, lead: true) }
            self.thumbnail(id, found.thumbnail)
        }
    }
    func chip(_ v: String) -> UIView {
        let l = PaddedLabel(); l.text = v; l.font = NativeUi.font(12); l.textColor = NativeUi.ink; l.backgroundColor = NativeUi.chip
        l.layer.cornerRadius = 14; l.clipsToBounds = true; l.insets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        return l
    }
    /// DOC's page text (and, for huts, its lead paragraph as the introduction).
    private func pageText(_ id: Int, _ url: String, lead: Bool = false) {
        if !url.hasPrefix("https://") { return }
        fetch(url, { b -> (String, [DocPages.Section]) in let html = TrackSheet.text(b); return (DocPages.intro(html), DocPages.parse(html)) }) { [weak self] found in
            guard let self = self, id == self.request, let found = found else { return }
            if lead && !found.0.isBlank && !self.shown(self.intro) { self.intro.text = found.0; self.show(self.intro, true) }
            if !found.1.isEmpty { self.showSections(found.1) }
        }
    }
    func thumbnail(_ id: Int, _ url: String) {
        if !url.hasPrefix("https://") { return }
        fetch(url, { UIImage(data: $0) }) { [weak self] image in
            guard let self = self, id == self.request, let image = image else { return }
            self.photo.image = image; self.photo.isHidden = false
        }
    }
    private var trackTitle = ""
    /// A DOC walk's details; [withPage]: also its page text. [partOf]: the tapped track
    /// is one section of this (larger) walk, which is linked.
    private func applyWalk(_ id: Int, _ w: DocTracks.Walk, withPage: Bool = true, partOf: Bool = false) {
        if partOf {
            walkRef = w.guid.map { ($0, w.name) }
            walkTitle.attributedText = NSAttributedString(string: "Part of \(w.name)" + (w.time.isBlank ? "" : " · \(w.time)") + "  ›", attributes: [.foregroundColor: NativeUi.orange, .font: NativeUi.font(14.5, bold: true)])
            show(walkTitle, true)
        } else if !w.name.isBlank && w.name.lowercased() != trackTitle.lowercased() {
            walkTitle.attributedText = nil; walkTitle.text = w.name; walkTitle.textColor = NativeUi.ink; show(walkTitle, true)
        }
        // DOC's introduction, else its page's (bundled): some walks have none in DOC's walks list.
        let introText = w.introduction.isBlank ? DocSummaries.get(loader.assets).walk(w.guid) : w.introduction
        if !introText.isBlank { intro.text = introText; show(intro, true) }
        if !partOf && (!w.difficulty.isBlank || !w.time.isBlank) { setSubtitle([w.difficulty, w.time].filter { !$0.isBlank }.joined(separator: " · ")) }
        if w.page.hasPrefix("https://") {
            link = w.page; show(page, true); page.action = { [weak self] in self?.open(self?.link ?? "") }
            if withPage { pageText(id, w.page) }
        }
        thumbnail(id, w.thumbnail)
    }
    @objc private func openWalkRef() { if let (guid, n) = walkRef { showWalk(guid, n, lineNow.first ?? Coordinate(0, 0)) } }
    /// The tapped track is a section of a larger DOC walk.
    private var sectionOf = false
    private func describe(_ w: DocTracks.Walk?, _ t: DocTracks.Track?) {
        let line = w != nil && !sectionOf ? [w!.difficulty, w!.time] : [t?.category ?? "", t?.duration ?? ""]
        setSubtitle(line.filter { !$0.isBlank }.joined(separator: " · "))
        closedBadge.isHidden = t?.closed != true
        facts.arrangedSubviews.forEach { $0.removeFromSuperview() }; show(factsScroll, false)
    }
    /// [line] in view: map, profile, stats and huts. [found]: its parts; [oriented]: in
    /// DOC's direction already (otherwise turned to start at its lower end). [pieces]:
    /// all of DOC's line, side trips included, for the huts on them.
    func lineFound(_ id: Int, _ line: [Coordinate], _ found: [Part] = [], oriented: Bool = false, pieces: [[Coordinate]] = []) {
        if line.count < 2 { show(chart, false); return }
        // Looked up for Compare: handed over, nothing shown.
        if let q = quiet { quiet = nil; request += 1; q(name.text ?? "", walkRef == nil ? "Track" : "Walk", line); return }
        if !currentTa && !currentIsHut { partOfTeAraroa(id, line) }
        lineNow = line; onLine(line, nil)
        // A track or walk: Save as route, and Download for offline opens the offline page painted along it.
        if !currentTa && !currentIsHut {
            let title = name.text ?? ""
            show(saveButton, true); saveButton.action = { [weak self] in guard let self = self else { return }; self.saveRoute(title, DocTracks.simplify(self.lineNow, 2000)) }
            showCompare(title, walkRef == nil ? "Track" : "Walk", line)
            show(offlineButton, true); offlineButton.action = { [weak self] in guard let self = self else { return }; self.onOpenTrackOffline(self.lineNow, title) }
        }
        if keepView { keepView = false; fitNext = false } else { fitNext = false; onFit(line) }
        let whole = TrackSheet.distance(DocTracks.length(line))
        stats[0].value(whole); wholeStats[0] = whole
        showParts(found)
        var checked = oriented
        loader.trackProfile(line) { [weak self] values, _ in
            guard let self = self, id == self.request else { return }
            if !checked {
                checked = true
                if let first = values.first(where: { $0.height != nil })?.height, let last = values.last(where: { $0.height != nil })?.height, first > last + 30 {
                    let total = DocTracks.length(line)
                    let turned = found.map { p in Part(title: p.title, detail: p.detail, spans: p.spans.map { (total - $0.1, total - $0.0) }.reversed(), blocks: p.blocks) }
                    self.lineFound(id, line.reversed(), turned, oriented: true, pieces: pieces); return
                }
            }
            self.chart.data(values); self.onHeights(line, values)
            let totals = NativeGeo.totals(values.map { $0.height })
            let measured = values.filter { $0.height != nil }.count >= 2
            self.avalanche.update(line, totals.high)
            self.rainFor(id, line); self.showWeather(id, values)
            self.wholeStats = [values.last.map { TrackSheet.distance($0.distance) } ?? self.wholeStats[0],
                               measured && totals.complete ? TrackSheet.metres(totals.ascent) : nil,
                               measured && totals.complete ? TrackSheet.metres(totals.descent) : nil,
                               totals.high.map(TrackSheet.metres)]
            if self.selected < 0 { for i in 0...3 { self.stats[i].value(self.wholeStats[i]) } } else { self.select(self.selected, false) }
            self.chart.refreshInspection()
        }
        guard let b = DocTracks.bounds(line + pieces.flatMap { $0 }) else { return }
        fetch(DocTracks.hutsUrl(b), { DocTracks.stops(DocTracks.parseHuts(TrackSheet.text($0)), line, DocTracks.HUT_METERS, pieces) }) { [weak self] stops in
            guard let self = self, id == self.request, let stops = stops, !stops.isEmpty, self.lineNow == line else { return }
            self.showHuts(stops)
            self.fetch(DocTracks.hutPagesUrl(b), { pages -> Bool in DocTracks.joinHutPages(stops.map { $0.hut }, TrackSheet.text(pages)); return true }) { [weak self] joined in
                guard let self = self, id == self.request, joined == true, self.lineNow == line else { return }
                self.showHuts(stops)
            }
        }
    }
    private func showParts(_ found: [Part]) {
        parts = found; partRow.arrangedSubviews.forEach { $0.removeFromSuperview() }; selected = -1
        if found.isEmpty { show(partScroll, false); return }
        for (i, t) in (["Whole"] + found.map { $0.title }).enumerated() {
            let chip = ActionButton(type: .custom)
            chip.setTitle(t, for: .normal); chip.titleLabel?.font = NativeUi.font(12.5); chip.layer.cornerRadius = 14
            chip.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            chip.action = { [weak self] in self?.select(i - 1, true) }
            partRow.addArrangedSubview(chip)
        }
        show(partScroll, true); styleChips()
    }
    /// The header line for the whole line (kept while a part is shown).
    func setSubtitle(_ text: String) {
        wholeSubtitle = text
        if selected < 0 { subtitle.text = text; subtitle.isHidden = text.isEmpty }
    }
    private func styleChips() {
        for (i, v) in partRow.arrangedSubviews.enumerated() {
            guard let c = v as? UIButton else { continue }
            let on = i - 1 == selected
            c.setTitleColor(on ? NativeUi.onInk : NativeUi.ink, for: .normal); c.backgroundColor = on ? NativeUi.ink : NativeUi.chip
        }
    }
    /// Shows part [i] alone (-1: the whole line): chart zoomed and shaded, its stats, DOC's
    /// time and distance for a leg, its DOC text, and on the map.
    /// The part of the line Compare takes: the section dragged on the graph, else the leg shown.
    func comparePart() -> (Double, Double)? {
        if let c = chart.chosen() { return c }
        guard selected >= 0 else { return nil }
        if let f = chart.focusedSpan() { return f }
        guard selected < parts.count, !parts[selected].spans.isEmpty else { return nil }
        return (parts[selected].spans.map { $0.0 }.min()!, parts[selected].spans.map { $0.1 }.max()!)
    }
    func syncCompare() {
        guard !compareButton.isHidden else { return }
        let t = CompareStore.label(section: comparePart() != nil)
        if compareButton.title(for: .normal) != t { compareButton.setTitle(t, for: .normal) }
    }
    func showCompare(_ title: String, _ kind: String, _ line: [Coordinate]) {
        compareLine = line; show(compareButton, true); syncCompare()
        compareButton.action = { [weak self] in guard let self = self else { return }; self.onCompare(title, kind, self.compareLine, self.comparePart()) }
    }
    private func select(_ i: Int, _ move: Bool) {
        selected = i.coerceIn(-1, parts.count - 1); styleChips(); DispatchQueue.main.async { [weak self] in self?.syncCompare() }
        if selected < 0 {
            chart.showAll(); onLine(lineNow, nil); for k in 0...3 { stats[k].value(wholeStats[k]) }
            subtitle.text = wholeSubtitle; subtitle.isHidden = wholeSubtitle.isEmpty
            show(partText, false); if !(intro.text ?? "").isEmpty { show(intro, true) }
            if move { onFit(lineNow) }
            return
        }
        let p = parts[selected]
        onRange([]); chart.focus(p.spans)
        let length = p.spans.sumOf { $0.1 - $0.0 }
        var up = 0.0, down = 0.0, complete = true, high: Double?
        for (a, b) in p.spans {
            if let sec = chart.sectionStats(a, b), sec.complete { up += sec.ascent; down += sec.descent } else { complete = false }
            if let h = chart.highest(a, b) { high = max(high ?? h, h) }
        }
        stats[0].value(TrackSheet.distance(length)); stats[1].value(complete ? TrackSheet.metres(up) : nil); stats[2].value(complete ? TrackSheet.metres(down) : nil); stats[3].value(high.map(TrackSheet.metres))
        if !p.detail.isBlank { subtitle.text = p.detail; subtitle.isHidden = false }
        partText.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !p.blocks.isEmpty { fill(partText, p.blocks); show(partText, true); show(intro, false) } else { show(partText, false); if !(intro.text ?? "").isEmpty { show(intro, true) } }
        let pieces = p.spans.map { DocTracks.slice(lineNow, $0.0, $0.1) }.filter { $0.count >= 2 }
        let flat = pieces.flatMap { $0 }
        onLine(lineNow, flat.isEmpty ? nil : flat)
        if move && !flat.isEmpty { onFit(flat) }
    }
    /// For a track that is one section of a larger DOC walk: DOC's leg that covers it.
    private func legOf(_ id: Int, _ guid: String, _ page: String, _ track: [Coordinate]) {
        if track.count < 2 { return }
        walkRoute(guid, page) { [weak self] route, _, _, _ in
            guard let self = self, id == self.request, let route = route else { return }
            let samples = DocTracks.resample(track, 50.0, 200)
            var best: (WalkRoutes.Section, Double)?
            for sec in route.sections {
                let piece = DocTracks.slice(route.points, sec.from, sec.to)
                if piece.count < 2 { continue }
                var near = 0
                for p in samples where DocTracks.meters(DocTracks.pointAt(piece, DocTracks.along(piece, p)), p) < 150 { near += 1 }
                let share = Double(near) / Double(samples.count)
                if share >= 0.5 && (best == nil || sec.to - sec.from < best!.0.to - best!.0.from) { best = (sec, share) }
            }
            guard let leg = best?.0 else { return }
            self.partText.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let km = leg.km.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int($0)) km" : "\($0) km" }
            let title = NativeUi.text(WalkRoutes.title(leg.title), 14.5, bold: true)
            let wrap = UIView(); wrap.pin(title, top: 8, leading: 0, bottom: 0, trailing: 0); self.partText.addArrangedSubview(wrap)
            let detail = [leg.time.isBlank ? nil : leg.time, km].compactMap { $0 }.joined(separator: " · ")
            if !detail.isEmpty { self.partText.addArrangedSubview(NativeUi.text(detail, 12.5, color: NativeUi.muted)) }
            self.fill(self.partText, leg.blocks); self.show(self.partText, true); self.show(self.intro, false)
        }
    }
    /// A folded row: title and chevron; tapping opens [fill] below it.
    func fold(_ parent: UIStackView, _ title: String, _ fillContent: @escaping (UIStackView) -> Void) {
        let content = NativeUi.column()
        let pad = UIView(); pad.pin(content, top: 0, leading: 0, bottom: 10, trailing: 0); pad.isHidden = true
        let chevron = UILabel(); chevron.text = "›"; chevron.font = NativeUi.font(20); chevron.textColor = NativeUi.muted; chevron.textAlignment = .center
        chevron.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let row = TapRow { [weak content, weak pad, weak chevron] in
            guard let content = content, let pad = pad else { return }
            if content.arrangedSubviews.isEmpty { fillContent(content) }
            let open = pad.isHidden
            pad.isHidden = !open
            UIView.animate(withDuration: 0.15) { chevron?.transform = CGAffineTransform(rotationAngle: open ? .pi * 1.5 : .pi / 2) }
        }
        row.accessibilityLabel = title; row.isAccessibilityElement = true
        let line = NativeUi.row()
        let t = NativeUi.text(title, 14.5, bold: true); t.setContentHuggingPriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(t); line.addArrangedSubview(chevron)
        chevron.widthAnchor.constraint(equalToConstant: 24).isActive = true; chevron.heightAnchor.constraint(equalToConstant: 24).isActive = true
        row.pin(line, top: 10, leading: 0, bottom: 10, trailing: 0)
        parent.addArrangedSubview(rule()); parent.addArrangedSubview(row); parent.addArrangedSubview(pad)
    }
    /// MetService's warnings where [line] runs join the alerts box (first, red).
    private func rainFor(_ id: Int, _ line: [Coordinate]) {
        Weather.warnings { [weak self] all in
            guard let self = self, id == self.request, let all = all else { return }
            let hits = Weather.alertsOn(all, line)
            if hits.map({ "\($0.event)\($0.onset)" }) != self.wxNow.map({ "\($0.event)\($0.onset)" }) { self.wxNow = hits; self.warningsChanged() }
        }
    }
    /// The folded Weather row (first above the walk's sections): closed, read when first opened;
    /// a height to pick where the walk climbs far (Weather.heights).
    private func showWeather(_ id: Int, _ samples: [NativeGeo.ProfilePoint]) {
        guard id == request, !currentIsHut else { return }
        weatherBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let at = Weather.heights(samples)
        if at.isEmpty { show(weatherBox, false); return }
        fold(weatherBox, "Weather") { [weak self] content in
            guard let self = self else { return }
            var pick = at.count - 1
            let tabs = NativeUi.row(spacing: 0); tabs.distribution = .fillEqually
            let tabBox = UIView(); tabBox.backgroundColor = NativeUi.chip; tabBox.layer.cornerRadius = 10
            tabBox.pin(tabs, top: 3, leading: 3, bottom: 3, trailing: 3)
            let list = NativeUi.column()
            let note = self.label("", 11.5, NativeUi.muted); note.numberOfLines = 1; note.lineBreakMode = .byTruncatingTail; note.adjustsFontSizeToFitWidth = true; note.minimumScaleFactor = 0.85
            if at.count > 1 { let w = UIView(); w.pin(tabBox, top: 2, leading: 0, bottom: 6, trailing: 0); content.addArrangedSubview(w) }
            content.addArrangedSubview(list)
            let nw = UIView(); nw.pin(note, top: 8, leading: 0, bottom: 2, trailing: 0); content.addArrangedSubview(nw)
            func showPick() {
                let h = at[pick]
                tabs.arrangedSubviews.forEach { $0.removeFromSuperview() }
                for (i, x) in at.enumerated() {
                    let on = i == pick
                    let t = TapRow { if pick != i { pick = i; showPick() } }
                    t.layer.cornerRadius = 8; t.backgroundColor = on ? NativeUi.ink : .clear
                    let l = NativeUi.text("\(x.name) · \(TrackSheet.metres(x.h))", 12.5, color: on ? NativeUi.onInk : NativeUi.ink, bold: on)
                    l.textAlignment = .center; l.adjustsFontSizeToFitWidth = true; l.minimumScaleFactor = 0.8
                    t.pin(l, top: 0, leading: 4, bottom: 0, trailing: 4); t.heightAnchor.constraint(equalToConstant: 32).isActive = true
                    t.isAccessibilityElement = true; t.accessibilityLabel = "\(x.name), \(TrackSheet.metres(x.h))"; t.accessibilityTraits = on ? [.button, .selected] : .button
                    tabs.addArrangedSubview(t)
                }
                list.arrangedSubviews.forEach { $0.removeFromSuperview() }
                let loading = UIView(); loading.pin(self.label("Loading…", 13, NativeUi.muted), top: 8, leading: 2, bottom: 8, trailing: 0); list.addArrangedSubview(loading)
                note.text = ""
                Weather.forecast(h.p, h.h) { [weak self] got in
                    guard let self = self, id == self.request, at[pick].h == h.h else { return }
                    list.arrangedSubviews.forEach { $0.removeFromSuperview() }
                    guard let days = got?.days, !days.isEmpty else {
                        let w = UIView(); w.pin(self.label("The forecast could not be loaded, and no copy is saved on this phone.", 13, NativeUi.muted), top: 8, leading: 2, bottom: 8, trailing: 0); list.addArrangedSubview(w); return
                    }
                    for (i, d) in days.prefix(7).enumerated() {
                        let row = NativeUi.row(spacing: 10); row.alignment = .center
                        let icon = UILabel(); icon.text = Weather.icons[d.look]; icon.font = .systemFont(ofSize: 16); icon.textAlignment = .center
                        icon.backgroundColor = NativeUi.chip; icon.layer.cornerRadius = 15; icon.clipsToBounds = true; icon.isAccessibilityElement = false
                        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true; icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
                        let name = NativeUi.column(); name.addArrangedSubview(self.label(Weather.dayName(d.t, i), 14, NativeUi.ink, bold: true)); name.addArrangedSubview(self.label(Weather.looks[d.look] ?? "", 11.5, NativeUi.muted))
                        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
                        let fig = NativeUi.column(); fig.alignment = .trailing
                        let a = self.label("\(d.hi)° / \(d.lo)°", 14); a.textAlignment = .right
                        let b = self.label("\(d.rain) mm · \(d.from) \(d.wind) km/h", 11.5, NativeUi.muted); b.textAlignment = .right
                        fig.addArrangedSubview(a); fig.addArrangedSubview(b)
                        row.addArrangedSubview(icon); row.addArrangedSubview(name); row.addArrangedSubview(fig)
                        let w = UIView(); w.pin(row, top: 7, leading: 2, bottom: 7, trailing: 2)
                        list.addArrangedSubview(w); list.addArrangedSubview(self.rule())
                    }
                    note.text = "MET Norway (CC BY 4.0) · " + Weather.issuedNote(got)
                }
            }
            showPick()
        }
        // Closed below by the sections' own top line, else by its own.
        if sections.isHidden || sections.arrangedSubviews.isEmpty { weatherBox.addArrangedSubview(rule()) }
        show(weatherBox, true)
    }
    func rule() -> UIView { let v = UIView(); v.backgroundColor = NativeUi.line; v.heightAnchor.constraint(equalToConstant: 1).isActive = true; return v }
    private func showSections(_ list: [DocPages.Section]) {
        sections.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pageWords = list.map { sec in DocPages.words(sec.blocks).map { $0.text }.joined(separator: " ") }.joined(separator: " ")
        if !nearHuts.isEmpty { showHuts(nearHuts) }
        for section in list { fold(sections, section.title) { [weak self] content in self?.fill(content, section.blocks) } }
        sections.addArrangedSubview(rule())
        show(sections, !list.isEmpty)
    }
    func fill(_ content: UIStackView, _ blocks: [DocPages.Block]) {
        for b in blocks {
            let v = UILabel(); v.numberOfLines = 0; v.textColor = NativeUi.ink; v.font = NativeUi.font(13.5)
            var gap: CGFloat = 6
            switch b {
            case .heading(let t): v.text = t; v.font = NativeUi.font(13.5, bold: true); gap = 12
            case .paragraph(let t): v.text = t
            case .bullet(let t):
                let style = NSMutableParagraphStyle(); style.headIndent = 14; style.lineSpacing = 2
                v.attributedText = NSAttributedString(string: "•  " + t, attributes: [.paragraphStyle: style, .font: NativeUi.font(13.5), .foregroundColor: NativeUi.ink]); gap = 4
            case .image(let url, let text): photoBlock(content, url, text); continue
            }
            let wrap = UIView(); wrap.pin(v, top: gap, leading: 0, bottom: 0, trailing: 0)
            content.addArrangedSubview(wrap)
        }
    }
    /// A photo in DOC's text: full width (at most 1.5 times its pixels), with its caption.
    private func photoBlock(_ content: UIStackView, _ url: String, _ text: String) {
        let id = request
        let view = UIImageView(); view.contentMode = .scaleAspectFit; view.clipsToBounds = true; view.layer.cornerRadius = 10
        let wrap = UIView(); wrap.isHidden = true
        wrap.pin(view, top: 10, bottom: 0, centerX: true)
        view.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor).isActive = true
        content.addArrangedSubview(wrap)
        if !text.isBlank { let c = NativeUi.text(text, 11.5, color: NativeUi.muted); let w2 = UIView(); w2.pin(c, top: 4, leading: 0, bottom: 0, trailing: 0); content.addArrangedSubview(w2) }
        fetch(url, { UIImage(data: $0) }) { [weak self] image in
            guard let self = self, id == self.request, let image = image else { return }
            let width = max(1, content.bounds.width > 0 ? content.bounds.width : UIScreen.main.bounds.width - 32)
            let shown = min(width, image.size.width * 1.5)
            view.image = image
            view.widthAnchor.constraint(equalToConstant: shown).isActive = true
            view.heightAnchor.constraint(equalToConstant: shown * image.size.height / max(1, image.size.width)).isActive = true
            wrap.isHidden = false
        }
    }
    private var pageWords = "", nearHuts: [DocTracks.Stop] = []
    private func showHuts(_ near: [DocTracks.Stop]) {
        nearHuts = near
        let stops = DocTracks.named(near, pageWords)
        chart.markers = stops.map { ($0.along, DocTracks.hutName($0.hut.name)) }
        huts.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for s in stops {
            let h = s.hut
            let row = TapRow { [weak self] in self?.showHut(h.name, h.point) }
            row.accessibilityLabel = h.name; row.isAccessibilityElement = true
            let line = NativeUi.row(spacing: 12)
            let icon = DrawnView { c, b in
                NativeUi.chip.setFill(); c.fillEllipse(in: b)
                let r = b.width * 0.24, cx = b.midX, cy = b.midY + r * 0.15
                let p = UIBezierPath()
                p.move(to: CGPoint(x: cx - r * 1.15, y: cy - r * 0.15)); p.addLine(to: CGPoint(x: cx, y: cy - r * 1.2)); p.addLine(to: CGPoint(x: cx + r * 1.15, y: cy - r * 0.15))
                p.addLine(to: CGPoint(x: cx + r * 0.8, y: cy - r * 0.15)); p.addLine(to: CGPoint(x: cx + r * 0.8, y: cy + r)); p.addLine(to: CGPoint(x: cx - r * 0.8, y: cy + r))
                p.addLine(to: CGPoint(x: cx - r * 0.8, y: cy - r * 0.15)); p.close()
                NativeUi.ink.setFill(); p.fill()
            }
            icon.widthAnchor.constraint(equalToConstant: 30).isActive = true; icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
            line.addArrangedSubview(icon)
            let text = NativeUi.column()
            let title = NativeUi.text(DocTracks.hutName(h.name), 14, bold: true); title.numberOfLines = 1; title.lineBreakMode = .byTruncatingTail
            text.addArrangedSubview(title)
            let cat = h.category.hasSuffix(" Hut") ? String(h.category.dropLast(4)) : h.category
            let detail = [cat.isBlank ? "" : "\(cat) hut", TrackSheet.bunks(h.bunks), h.bookable ? "Bookable" : ""].filter { !$0.isBlank }.joined(separator: " · ")
            if !detail.isEmpty { let d = NativeUi.text(detail, 12, color: NativeUi.muted); d.numberOfLines = 1; d.lineBreakMode = .byTruncatingTail; text.addArrangedSubview(d) }
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            line.addArrangedSubview(text)
            line.addArrangedSubview(NativeUi.text(TrackSheet.distance(s.along), 12.5, color: NativeUi.muted))
            row.pin(line, top: 8, leading: 0, bottom: 8, trailing: 0)
            huts.addArrangedSubview(row)
        }
        show(huts, !stops.isEmpty)
    }
    /// "20 each" → "20 bunks".
    static func bunks(_ v: String) -> String { if let m = JRegex("\\d+").find(v), let n = m[0] { return "\(n) bunks" }; return "" }

    // ---- Helpers ----
    func open(_ url: String) { if let u = URL(string: url) { UIApplication.shared.open(u) } }
    static func metres(_ v: Double) -> String { Dialog.grouped(v) + " m" }
    static func distance(_ m: Double) -> String { m >= 1000 ? String(format: m >= 10_000 ? "%.1f km" : "%.2f km", m / 1000) : "\(Int(m.rounded())) m" }
    static func text(_ b: Data) -> String { String(decoding: b, as: UTF8.self) }
    let parse = DispatchQueue(label: "RazorbackDoc", qos: .userInitiated)
    /// One DOC request through the map's HTTP cache; [read] off the main thread;
    /// [callback] on the main thread with the result, or nil.
    func fetch<T>(_ url: String, _ read: @escaping (Data) -> T?, _ callback: @escaping (T?) -> Void) {
        _ = loader.layerFetch(url, 1) { [weak self] data in
            guard let self = self else { return }
            self.parse.async {
                let value = data.flatMap(read)
                DispatchQueue.main.async { callback(value) }
            }
        }
    }
}


/// A view that says when it is laid out (its size or its children's changed).
extension TrackSheet: UIGestureRecognizerDelegate {
    /// The figures' drag moves the sheet only while the page cannot scroll (compact and lower).
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, pan === bodyPan else { return true }
        let v = pan.velocity(in: bodyScroll)
        return level < 1 && abs(v.y) > abs(v.x)
    }
}

final class LayoutWatch: UIView {
    var onLayout: (() -> Void)?
    private var last: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != last { last = bounds.size; DispatchQueue.main.async { [weak self] in self?.onLayout?() } }
    }
}
