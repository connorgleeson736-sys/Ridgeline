import UIKit

/// Draws the recording card's map (CardMapImage.kt) from NZ Topo tiles without the map's
/// renderer: iOS gives an app no GPU while it is out of sight. Tiles on the phone, and any
/// missing one fetched where there is signal. Main thread, but for the drawing itself.
@MainActor
final class CardMapImage {
    static let shared = CardMapImage()
    /// The app's own tiles (TileLoader.cardTile): from the phone only with the last argument.
    nonisolated(unsafe) static var source: ((Int, Int, Int, Bool) -> Data?)?
    /// After a tile could not be had, this long from the phone only.
    private nonisolated static let QUIET = 60.0
    /// The map last drawn (its file in CardFiles.folder); nil: none, or no NZ Topo here ([missing]).
    private(set) var file: String?
    private(set) var missing = false
    /// Where its zoom button goes (CardMap.buttonRight).
    private(set) var buttonRight = false
    private var shown = "", asked = "", again = Double.infinity, waiting: [() -> Void] = []
    private let worker = DispatchQueue(label: "card-map", qos: .utility)
    private let tiles = Tiles()

    func clear() { file = nil; missing = false; shown = ""; asked = ""; again = .infinity }
    /// Asks for the map as it is now; [done] once a new one is drawn, or at once with nothing to draw.
    /// [quick]: after a tap on the card, from what is on the phone where that will do (asked
    /// again, it is drawn in full).
    func ask(_ step: Int, quick: Bool = false, _ done: @escaping (Bool) -> Void) {
        let r = Recorder.shared
        guard let folder = CardFiles.folder, let at = r.fixes.last?.point else { done(false); return }
        let guide = r.guide, ahead = guide?.rest() ?? [], last = step == CardMap.STEPS - 1
        let screen = UIScreen.main.bounds.size
        let w = Double(min(screen.width, screen.height)) - 22 - CardFiles.figures
        let view = CardMap.view(at, ahead, last ? guide?.line.map { $0.point } ?? [] : [], last ? r.fixes.map { $0.point } : [], step, w, CardFiles.height)
        let sign = "\(r.started)|" + CardMap.signature(at, guide, step, view)
        if sign == asked { waiting.append { done(true) }; return }
        if sign == shown && ProcessInfo.processInfo.systemUptime < again { done(false); return }
        asked = sign
        let right = CardMap.buttonRight(view, at, ahead)
        let fixes = r.fixes, density = UIScreen.main.scale, tiles = tiles
        worker.async(qos: quick ? .userInitiated : .utility) {
            var whole = true
            var picture = quick ? CardMapImage.draw(view, at, ahead, fixes, density, tiles, true, &whole) : nil
            let rough = picture != nil && !whole
            if picture == nil { whole = true; picture = CardMapImage.draw(view, at, ahead, fixes, density, tiles, false, &whole) }
            var name: String? = nil
            if let png = picture?.pngData() {
                let n = "map-\(Int(Date().timeIntervalSince1970 * 1000)).png"
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Readable while the phone is locked (once unlocked since it was turned on).
                if (try? png.write(to: folder.appendingPathComponent(n), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil { name = n }
                // The card may still be reading the ones before.
                let old = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("map-") }.sorted().dropLast(3)
                for o in old { try? FileManager.default.removeItem(at: folder.appendingPathComponent(o)) }
            }
            let finished = name, complete = whole
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.asked == sign else {
                    done(false)
                    if self.asked.isEmpty { let others = self.waiting; self.waiting = []; for o in others { o() } }
                    return
                }
                self.asked = ""; self.shown = sign; self.file = finished; self.buttonRight = right; self.missing = finished == nil
                self.again = rough ? 0 : complete && finished != nil ? .infinity : ProcessInfo.processInfo.systemUptime + CardMapImage.QUIET
                let others = self.waiting; self.waiting = []
                done(true); for o in others { o() }
            } }
        }
    }
    /// Tiles' files last used, so that a small move reads only the new ones (the worker's own).
    private final class Tiles: @unchecked Sendable {
        private var kept: [String: Data] = [:], order: [String] = [], quiet = 0.0
        /// Those not on the phone, fetched together before they are drawn.
        func fetch(_ z: Int, _ wanted: [(x: Int, y: Int)]) {
            guard let source = CardMapImage.source, ProcessInfo.processInfo.systemUptime >= quiet else { return }
            let new = wanted.filter { get(z, $0.x, $0.y, true) == nil }
            if new.isEmpty { return }
            let lock = NSLock(); var got: [Int: Data] = [:]
            DispatchQueue.concurrentPerform(iterations: new.count) { i in
                if let d = source(z, new[i].x, new[i].y, false) { lock.lock(); got[i] = d; lock.unlock() }
            }
            for (i, d) in got.sorted(by: { $0.key < $1.key }) { keep("\(z)/\(new[i].x)/\(new[i].y)", d) }
            if got.isEmpty { quiet = ProcessInfo.processInfo.systemUptime + CardMapImage.QUIET }
        }
        private func keep(_ key: String, _ d: Data) { kept[key] = d; order.append(key); if order.count > 40 { kept[order.removeFirst()] = nil } }
        func get(_ z: Int, _ x: Int, _ y: Int, _ local: Bool) -> Data? {
            let key = "\(z)/\(x)/\(y)"
            if let k = kept[key] { return k }
            guard let source = CardMapImage.source else { return nil }
            var data = source(z, x, y, true)
            if data == nil && !local && ProcessInfo.processInfo.systemUptime >= quiet {
                data = source(z, x, y, false)
                if data == nil { quiet = ProcessInfo.processInfo.systemUptime + CardMapImage.QUIET }
            }
            if let d = data { keep(key, d) }
            return data
        }
    }
    private nonisolated static func draw(_ view: CardMap.View, _ at: Coordinate, _ ahead: [Coordinate], _ fixes: [TrackFix], _ density: CGFloat, _ tiles: Tiles, _ local: Bool, _ whole: inout Bool) -> UIImage? {
        let z = view.zoom(Double(density)), n = Double(1 << z)
        // Every tile's picture first: with none where you are, there is no map.
        var pictures: [(CGImage, CGRect)] = []
        // Edges on whole pixels, so that no seam shows between two tiles.
        func edge(_ v: Double, _ middle: Double, _ size: Double) -> CGFloat { ((CGFloat((v / n - middle) / view.scale + size / 2)) * density).rounded() / density }
        let under = view.tiles(z, at)
        if !local { tiles.fetch(z, under.map { (x: $0.x, y: $0.y) }) }
        for (i, t) in under.enumerated() {
            var data: Data? = nil, up = 0
            // Its own tile, else the part of a coarser one that is on the phone.
            while up <= 5 && data == nil { data = tiles.get(z - up, t.x >> up, t.y >> up, local || up > 0); if data == nil { up += 1 } }
            if up > 0 { whole = false }
            guard var image = data.flatMap({ UIImage(data: $0)?.cgImage }) else { if i == 0 { return nil }; continue }
            if up > 0 {
                let f = 1 << up, s = Double(image.width) / Double(f)
                if let cut = image.cropping(to: CGRect(x: Double(t.x % f) * s, y: Double(t.y % f) * s, width: max(1, s), height: max(1, s))) { image = cut }
            }
            let l = edge(Double(t.x), view.x, view.w), r = edge(Double(t.x + 1), view.x, view.w), a = edge(Double(t.y), view.y, view.h), b = edge(Double(t.y + 1), view.y, view.h)
            pictures.append((image, CGRect(x: l, y: a, width: r - l, height: b - a)))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = density; format.opaque = true; format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: view.w, height: view.h), format: format).image { context in
            let g = context.cgContext
            UIColor(red: 0.953, green: 0.957, blue: 0.937, alpha: 1).setFill(); g.fill(CGRect(x: 0, y: 0, width: view.w, height: view.h))
            g.interpolationQuality = .high
            for (image, rect) in pictures { UIImage(cgImage: image).draw(in: rect) }
            func line(_ points: [Coordinate], _ breaks: (Int) -> Bool, _ colour: UIColor, _ width: CGFloat) {
                let path = UIBezierPath()
                var last = CGPoint.zero
                for (i, p) in points.enumerated() {
                    let q = CGPoint(x: view.px(p), y: view.py(p))
                    if i == 0 || breaks(i) { path.move(to: q); last = q }
                    else if i == points.count - 1 || abs(q.x - last.x) + abs(q.y - last.y) > 1 { path.addLine(to: q); last = q }
                }
                if path.isEmpty { return }
                path.lineJoinStyle = .round; path.lineCapStyle = .round
                UIColor(white: 1, alpha: 0.85).setStroke(); path.lineWidth = width + 2.6; path.stroke()
                colour.setStroke(); path.lineWidth = width; path.stroke()
            }
            let red = UIColor(red: 0.91, green: 0.25, blue: 0.17, alpha: 1), walked = UIColor(red: 0.435, green: 0.459, blue: 0.49, alpha: 1)
            line(fixes.map { $0.point }, { fixes[$0].gap || TrackLog.jump(fixes[$0 - 1], fixes[$0]) }, ahead.isEmpty ? red : walked, 3)
            if ahead.count > 1 { line(ahead, { _ in false }, red, 3.6) }
            let c = CGPoint(x: view.px(at), y: view.py(at))
            UIColor.white.setFill(); g.fillEllipse(in: CGRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15))
            UIColor(red: 0.133, green: 0.467, blue: 0.867, alpha: 1).setFill(); g.fillEllipse(in: CGRect(x: c.x - 5.4, y: c.y - 5.4, width: 10.8, height: 10.8))
        }
    }
}
