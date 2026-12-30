import CoreGraphics
import CoreText
import Foundation

/// Rasterizes the map's names into one shared atlas (NativeLabels.atlas): each new
/// sprite (text with its halo, or a dot) is drawn once into a free slot; the renderer
/// moves and depth-tests every glyph quad. Sprite sizes, padding, halos and wrapping
/// are Android's (2 px per dp, a 2048-px-wide atlas, Open Sans 400/700).
final class LabelRaster {
    private static let SCALE: CGFloat = 2
    private static let WIDTH = 2048
    private struct Packed { let label: TopographyStyle.Label; let text: [String]; let x: Int; let y: Int; let width: Int; let height: Int }
    private struct SpriteKey: Hashable { let text: String; let size: Float; let color: Int32; let bold: Bool; let circle: Bool; let font: String; let halo: Int32; let image: MapSpriteImage? }
    private let assets: AssetSource
    private var sprites: [SpriteKey: Packed] = [:]
    private var store: PixelStore?
    private var atlasHeight = 0
    private var nextX = 2, nextY = 2, rowHeight = 0
    /// Atlas pixel revisions: (revision, first row, end row), first row -1 for a whole new store.
    private var revision: Int64 = 0
    private var changes: [(Int64, Int, Int)] = []
    private let lock = NSLock()
    private var regular: CTFont?, bold: CTFont?
    private var fonts: [String: CGFont?] = [:]
    private var sized: [String: CTFont] = [:]

    init(_ assets: AssetSource) { self.assets = assets }

    private func log(_ first: Int, _ end: Int) {
        revision += 1; changes.append((revision, first, end))
        if changes.count > 64 { changes.removeFirst(changes.count - 64) }
    }
    /// Rows of the shared pixel store changed between two revisions, as [first, end);
    /// empty if none; nil if the whole atlas must be sent.
    func changedRows(_ from: Int64, _ to: Int64) -> [Int]? {
        lock.lock(); defer { lock.unlock() }
        if to == from { return [] }
        if to < from || changes.isEmpty || changes.first!.0 > from + 1 || changes.last!.0 < to { return nil }
        var first = Int.max, end = 0
        for c in changes where c.0 > from && c.0 <= to {
            if c.1 < 0 { return nil }
            first = min(first, c.1); end = max(end, c.2)
        }
        return end <= first ? [] : [first, end]
    }

    // ---- Fonts ----
    private static func cgFont(_ data: Data) -> CGFont? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGFont(provider)
    }
    /// Open Sans (variable) at a weight, as Android's Typeface.Builder font variation settings.
    private func openSans(_ weight: Int) -> CTFont? {
        guard let data = assets.data("fonts/OpenSans.ttf"), let cg = LabelRaster.cgFont(data) else { return nil }
        let base = CTFontCreateWithGraphicsFont(cg, 12, nil, nil)
        let variation: [NSNumber: NSNumber] = [NSNumber(value: 0x7767_6874): NSNumber(value: weight), NSNumber(value: 0x7764_7468): NSNumber(value: 100)]
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontVariationAttribute as String: variation] as CFDictionary)
        return CTFontCreateCopyWithAttributes(base, 12, nil, descriptor)
    }
    private func face(_ label: TopographyStyle.Label, _ size: CGFloat) -> CTFont? {
        if regular == nil { regular = openSans(400); bold = openSans(700) }
        let key = "\(label.font)|\(label.bold)|\(size)"
        if let f = sized[key] { return f }
        var base: CTFont?
        if label.font.isEmpty { base = label.bold ? bold : regular }
        else {
            if fonts[label.font] == nil { fonts[label.font] = assets.data(label.font).flatMap(LabelRaster.cgFont) }
            if let cg = fonts[label.font] ?? nil { base = CTFontCreateWithGraphicsFont(cg, size, nil, nil) } else { base = regular }
        }
        guard let b = base else { return nil }
        let f = CTFontCreateCopyWithAttributes(b, size, nil, nil)
        if sized.count > 64 { sized.removeAll() }
        sized[key] = f
        return f
    }
    private struct Paint { let font: CTFont; let kern: CGFloat
        func line(_ s: String, _ color: CGColor? = nil) -> CTLine {
            var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            if kern != 0 { attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = kern }
            if let c = color { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = c }
            return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
        }
        func measure(_ s: String) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line(s), nil, nil, nil)) }
        /// Android's FontMetrics.top: the font's highest point above the baseline (negative).
        var top: CGFloat { -CTFontGetBoundingBox(font).maxY }
    }
    private static func color(_ argb: Int32) -> CGColor {
        let v = UInt32(bitPattern: argb)
        return CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: CGFloat(v >> 24) / 255)
    }
    private func wrap(_ text: String, _ paint: Paint, _ maxWidth: CGFloat) -> [String] {
        var rows: [String] = []
        for paragraph in text.ksplit("\n") {
            var line = ""
            for word in paragraph.ksplit(" ") {
                let next = line.isEmpty ? word : "\(line) \(word)"
                if !line.isEmpty && paint.measure(next) > maxWidth { rows.append(line); line = word } else { line = next }
            }
            if !line.isEmpty { rows.append(line) }
        }
        let taken = Array(rows.prefix(4))
        return taken.isEmpty ? [text.take(60)] : taken
    }

    // ---- The atlas ----
    func atlas(_ input: [TopographyStyle.Label]) -> LabelAtlas {
        lock.lock(); defer { lock.unlock() }
        return build(input, true)
    }
    private func build(_ input: [TopographyStyle.Label], _ canReset: Bool) -> LabelAtlas {
        if input.isEmpty { return LabelAtlas.empty() }
        let S = LabelRaster.SCALE, W = LabelRaster.WIDTH
        var packed: [(TopographyStyle.Label, Packed)] = []
        var dirty = false, grew = false, top = Int.max, bottom = 0
        var drawn: [(Packed, [UInt8])] = []
        for label in input.prefix(512) {
            let key = SpriteKey(text: label.text, size: label.size, color: label.color, bold: label.bold, circle: label.circle, font: label.font, halo: label.halo, image: label.sprite)
            var slot = sprites[key]
            if slot == nil {
                let size = CGFloat(label.size) * S
                let image = label.sprite
                let font: CTFont? = image != nil ? nil : face(label, size)
                if image == nil && font == nil { continue }
                let paint = font.map { Paint(font: $0, kern: label.font.isEmpty || !label.path.isEmpty ? 0 : 0.16 * size) }
                let lines = label.circle || paint == nil ? [] : wrap(label.text, paint!, size * 9)
                let widest = lines.map { paint!.measure($0) }.max() ?? 1
                let w = image?.width ?? (label.circle ? Int(ceil(size * 2 + 8)) : Int(ceil(widest + 8 * S)))
                let h = image?.height ?? (label.circle ? w : Int(ceil(Double(lines.count) * Double(size) * 1.25 + 8 * Double(S))))
                if w > W - 4 || h > 512 { continue }
                if nextX + w > W { nextX = 2; nextY += rowHeight + 2; rowHeight = 0 }
                if nextY + h > 2048 {
                    if canReset { sprites.removeAll(); store = nil; atlasHeight = 0; nextX = 2; nextY = 2; rowHeight = 0; return build(input, false) }
                    break
                }
                let required = nextY + h
                if store == nil || atlasHeight < required {
                    var height = 256
                    while height < required { height *= 2 }
                    let grown = PixelStore(W * height * 4)
                    if let old = store { let copy = old.read { Array($0) }; grown.write { g in g.replaceSubrange(0..<copy.count, with: copy) } }
                    store = grown; atlasHeight = height; grew = true
                }
                let p = Packed(label: label, text: lines, x: nextX, y: nextY, width: w, height: h)
                slot = p; sprites[key] = p; nextX += w + 2; rowHeight = max(rowHeight, h); dirty = true
                top = min(top, p.y); bottom = max(bottom, p.y + h)
                drawn.append((p, image?.pixels ?? sprite(p, paint!, size)))
            }
            packed.append((label, slot!))
        }
        if packed.isEmpty { return LabelAtlas.empty() }
        let h = atlasHeight
        // Sprites into the shared store (premultiplied RGBA, rows top first).
        if !drawn.isEmpty {
            store!.write { bytes in
                for (p, pixels) in drawn {
                    let rowBytes = p.width * 4
                    for row in 0..<p.height {
                        let src = row * rowBytes, dst = ((p.y + row) * W + p.x) * 4
                        bytes.replaceSubrange(dst..<(dst + rowBytes), with: pixels[src..<(src + rowBytes)])
                    }
                }
            }
        }
        if grew { log(-1, -1) } else if dirty && bottom > top { log(top, bottom) }
        var metadata = ByteWriter(capacity: 4 + packed.count * 40); metadata.int(packed.count)
        var points = ByteWriter(capacity: packed.count * 16)
        var rows: [LabelAtlas.Row] = []
        for (label, p) in packed {
            metadata.double(label.point.x); metadata.double(label.point.y)
            metadata.float(Float(p.x) / Float(W)); metadata.float(Float(p.y) / Float(h)); metadata.float(Float(p.width) / Float(W)); metadata.float(Float(p.height) / Float(h))
            metadata.float(Float(p.width) / Float(S)); metadata.float(Float(p.height) / Float(S))
            points.double(label.point.x); points.double(label.point.y)
            rows.append(LabelAtlas.Row(label: label, width: Float(p.width) / Float(S), height: Float(p.height) / Float(S)))
        }
        return LabelAtlas(rows, W, h, store!, metadata.bytes, points.bytes, revision)
    }
    /// One sprite's premultiplied RGBA pixels (rows top first).
    private func sprite(_ p: Packed, _ paint: Paint, _ size: CGFloat) -> [UInt8] {
        let S = LabelRaster.SCALE, label = p.label
        var pixels = [UInt8](repeating: 0, count: p.width * p.height * 4)
        pixels.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: p.width, height: p.height, bitsPerComponent: 8, bytesPerRow: p.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            ctx.setAllowsAntialiasing(true); ctx.setShouldAntialias(true)
            let H = CGFloat(p.height)
            if label.circle {
                // Bottom-up drawing space: the dot's centre is the sprite's centre either way.
                let cx = CGFloat(p.width) / 2, cy = H / 2
                ctx.setFillColor(LabelRaster.color(label.halo != 0 ? label.halo : Int32(bitPattern: 0xff233d34)))
                let r1 = size + 1.5 * S
                ctx.fillEllipse(in: CGRect(x: cx - r1, y: cy - r1, width: r1 * 2, height: r1 * 2))
                ctx.setFillColor(LabelRaster.color(label.color))
                ctx.fillEllipse(in: CGRect(x: cx - size, y: cy - size, width: size * 2, height: size * 2))
                return
            }
            let halo = LabelRaster.color(label.halo != 0 ? label.halo : Int32(bitPattern: 0xe0122023)), fill = LabelRaster.color(label.color)
            ctx.setLineJoin(.round); ctx.setLineWidth(2.8 * S)
            for (i, text) in p.text.enumerated() {
                let tx = (CGFloat(p.width) - paint.measure(text)) / 2
                // Android's baseline, y down from the sprite's top.
                let ty = 4 * S - paint.top + CGFloat(i) * size * 1.25
                ctx.textPosition = CGPoint(x: tx, y: H - ty)
                ctx.setTextDrawingMode(.stroke); ctx.setStrokeColor(halo)
                CTLineDraw(paint.line(text, halo), ctx)
                ctx.textPosition = CGPoint(x: tx, y: H - ty)
                ctx.setTextDrawingMode(.fill)
                CTLineDraw(paint.line(text, fill), ctx)
            }
        }
        return pixels
    }
}

extension PixelStore {
    private static let guardLock = NSLock()
    /// Reads the pixels (under the store's lock: names are drawn off the main thread).
    func read<R>(_ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        PixelStore.guardLock.lock(); defer { PixelStore.guardLock.unlock() }
        return bytes.withUnsafeBufferPointer(body)
    }
    func write(_ body: (inout [UInt8]) -> Void) {
        PixelStore.guardLock.lock(); defer { PixelStore.guardLock.unlock() }
        body(&bytes)
    }
}

/// The Te Araroa name's letters from its font (PaintedName.font): each letter's
/// outlines (Core Text glyph paths, y down) sampled evenly along their length.
enum PaintedNameFont {
    static func font(_ data: Data, _ text: String) -> PaintedName.Font? {
        guard let provider = CGDataProvider(data: data as CFData), let cg = CGFont(provider) else { return nil }
        let font = CTFontCreateWithGraphicsFont(cg, CGFloat(PaintedName.UNITS), nil, nil)
        var glyphs: [PaintedName.Glyph] = []
        var inkTop = Double.infinity, inkBottom = -Double.infinity
        for ch in text {
            let utf16 = Array(String(ch).utf16)
            var g = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(font, utf16, &g, utf16.count) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &g[0], &advance, 1)
            var contours: [[[Double]]] = []
            if let path = CTFontCreatePathForGlyph(font, g[0], nil) {
                for polyline in polylines(path) {
                    var length = 0.0
                    for i in 1..<polyline.count { length += hypot(polyline[i].0 - polyline[i - 1].0, polyline[i].1 - polyline[i - 1].1) }
                    if length <= 0 { continue }
                    let n = max(8, Int(length / 1.5))
                    contours.append((0..<n).map { k in let p = point(polyline, length * Double(k) / Double(n)); return [p.0, -p.1] })
                }
                let box = path.boundingBoxOfPath
                if !box.isNull && !box.isEmpty { inkTop = min(inkTop, -Double(box.maxY)); inkBottom = max(inkBottom, -Double(box.minY)) }
            }
            glyphs.append(PaintedName.Glyph(contours: contours, advance: Double(advance.width)))
        }
        if glyphs.isEmpty || !inkTop.isFinite { return nil }
        return PaintedName.Font(glyphs: glyphs, top: floor(inkTop), bottom: ceil(inkBottom))
    }
    /// A glyph path's closed outlines as polylines (curves flattened finely), closed.
    private static func polylines(_ path: CGPath) -> [[(Double, Double)]] {
        var out: [[(Double, Double)]] = [], current: [(Double, Double)] = []
        var start = (0.0, 0.0), last = (0.0, 0.0)
        func close() { if current.count > 1 { if current.last! != start { current.append(start) }; out.append(current) }; current = [] }
        path.applyWithBlock { element in
            let e = element.pointee, p = e.points
            switch e.type {
            case .moveToPoint:
                close(); start = (Double(p[0].x), Double(p[0].y)); last = start; current = [start]
            case .addLineToPoint:
                last = (Double(p[0].x), Double(p[0].y)); current.append(last)
            case .addQuadCurveToPoint:
                let c = (Double(p[0].x), Double(p[0].y)), e2 = (Double(p[1].x), Double(p[1].y))
                for k in 1...16 { let t = Double(k) / 16, u = 1 - t
                    current.append((u * u * last.0 + 2 * u * t * c.0 + t * t * e2.0, u * u * last.1 + 2 * u * t * c.1 + t * t * e2.1)) }
                last = e2
            case .addCurveToPoint:
                let c1 = (Double(p[0].x), Double(p[0].y)), c2 = (Double(p[1].x), Double(p[1].y)), e3 = (Double(p[2].x), Double(p[2].y))
                for k in 1...16 { let t = Double(k) / 16, u = 1 - t
                    current.append((u * u * u * last.0 + 3 * u * u * t * c1.0 + 3 * u * t * t * c2.0 + t * t * t * e3.0,
                                    u * u * u * last.1 + 3 * u * u * t * c1.1 + 3 * u * t * t * c2.1 + t * t * t * e3.1)) }
                last = e3
            case .closeSubpath:
                close(); last = start
            @unknown default: break
            }
        }
        close()
        return out
    }
    private static func point(_ line: [(Double, Double)], _ at: Double) -> (Double, Double) {
        var walked = 0.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], d = hypot(b.0 - a.0, b.1 - a.1)
            if walked + d >= at && d > 0 { let f = (at - walked) / d; return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f) }
            walked += d
        }
        return line.last!
    }
}
