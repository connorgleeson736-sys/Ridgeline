import Foundation

// The map's overlay lines and names as the renderer takes them (NativeLabels.kt,
// LayerCover.kt, FlatSelection.kt): line groups packed per source tile, the label
// atlas description, and collision placement of names (including names along curves).

/// Little-endian packet writer (Java's ByteBuffer.order(LITTLE_ENDIAN)).
struct ByteWriter {
    private(set) var bytes: [UInt8] = []
    init(capacity: Int = 0) { bytes.reserveCapacity(capacity) }
    mutating func int(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func int(_ v: Int) { int(Int32(truncatingIfNeeded: v)) }
    mutating func long(_ v: Int64) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func float(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func double(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func append<C: Collection>(_ c: C) where C.Element == UInt8 { bytes.append(contentsOf: c) }
}
/// Little-endian packet reader.
struct ByteReader {
    let bytes: [UInt8]; var at = 0
    init(_ bytes: [UInt8], at: Int = 0) { self.bytes = bytes; self.at = at }
    var remaining: Int { bytes.count - at }
    private func u32(_ i: Int) -> UInt32 { UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24 }
    func int(at i: Int) -> Int32 { Int32(bitPattern: u32(i)) }
    func float(at i: Int) -> Float { Float(bitPattern: u32(i)) }
    mutating func int() -> Int32 { defer { at += 4 }; return int(at: at) }
    mutating func float() -> Float { defer { at += 4 }; return float(at: at) }
    mutating func double() -> Double { defer { at += 8 }; return Double(bitPattern: UInt64(u32(at)) | UInt64(u32(at + 4)) << 32) }
}

/// Cached, still-visible vector parents/children bridge source zoom changes without overdraw.
enum LayerCover {
    /// [zoom]: the zoom its names and lines are styled at: a finer tile standing in for
    /// a coarser one (zooming out) is styled as the coarser one.
    struct Patch: Equatable { let source: TileId; let clip: TileId; let zoom: Int
        init(_ source: TileId, _ clip: TileId, _ zoom: Int? = nil) { self.source = source; self.clip = clip; self.zoom = zoom ?? source.z }
    }
    private static func contains(_ a: TileId, _ b: TileId) -> Bool { a.z <= b.z && a.x == b.x >> (b.z - a.z) && a.y == b.y >> (b.z - a.z) }
    /// [available] in the cache's order (Kotlin's LinkedHashMap keys).
    static func display(_ wanted: [TileId], _ available: [TileId]) -> [Patch] {
        var result: [Patch] = []
        let set = Set(available)
        for target in wanted {
            if set.contains(target) { result.append(Patch(target, target)); continue }
            if let parent = available.filter({ contains($0, target) }).maxByOrNull({ $0.z }) { result.append(Patch(parent, target)); continue }
            let children = available.filter { contains(target, $0) }.sortedBy { $0.z }
            var selected: [TileId] = []
            for child in children where !selected.contains(where: { contains($0, child) }) { selected.append(child); result.append(Patch(child, child, target.z)) }
        }
        return result
    }
}

/// MapLibre-style plane coverage; no height envelope, terrain raycast or renderer selection.
enum FlatSelection {
    static func plan(_ width: Int, _ height: Int, _ pose: CameraPose, _ target: Double, _ budget: Int, _ maxZoom: Int, roundZoom: Bool = false, ring withRing: Bool = false) -> [TileId]? {
        if width <= 0 || height <= 0 || pose.pitch > 5 || target <= 0 { return nil }
        var corners: [CameraMath.Anchor] = []
        for (x, y) in [(0.0, 0.0), (Double(width), 0.0), (0.0, Double(height)), (Double(width), Double(height))] {
            guard let a = CameraMath.anchor(pose, width, height, 1.0, x, y, 0.0) else { return nil }
            corners.append(a)
        }
        let mxs = corners.map { $0.mx }, mys = corners.map { $0.my }
        let box = [max((165.0 + 180) / 360, mxs.min()!), max(CameraMath.mercatorY(-33.0), mys.min()!), min(1.0, mxs.max()!), min(CameraMath.mercatorY(-49.0), mys.max()!)]
        if box[0] >= box[2] || box[1] >= box[3] { return [] }
        let cap = max(1, budget)
        let raw = roundZoom ? (pose.zoom + log2(512.0 / target)).rounded() : floor(pose.zoom + log2(512.0 / target))
        let desired = jint(raw).coerceIn(0, maxZoom)
        func cover(_ z: Int) -> [TileId] {
            let n = 1 << z
            let x0 = jint(floor(box[0] * Double(n))).coerceIn(0, n - 1), x1 = jint(floor(box[2] * Double(n))).coerceIn(0, n - 1)
            let y0 = jint(floor(box[1] * Double(n))).coerceIn(0, n - 1), y1 = jint(floor(box[3] * Double(n))).coerceIn(0, n - 1)
            if (x1 - x0 + 1) * (y1 - y0 + 1) > cap { return [] }
            var out: [TileId] = []
            for y in y0...y1 { for x in x0...x1 { out.append(TileId(z, x, y)) } }
            return out
        }
        var z = desired; var rows = cover(z)
        while rows.isEmpty && z > 0 { z -= 1; rows = cover(z) }
        let mx = (pose.longitude + 180) / 360, my = CameraMath.mercatorY(pose.latitude)
        func distance(_ id: TileId) -> Double { let n = Double(1 << id.z); let x = (Double(id.x) + 0.5) / n - mx, y = (Double(id.y) + 0.5) / n - my; return x * x + y * y }
        var selected = rows; var blocked = Set<TileId>()
        while true {
            guard let parent = selected.filter({ $0.z < desired && !blocked.contains($0) }).minByOrNull(distance) else { break }
            let n = Double(1 << (parent.z + 1))
            var children: [TileId] = []
            for y in parent.y * 2...parent.y * 2 + 1 { for x in parent.x * 2...parent.x * 2 + 1 {
                if (Double(x) + 1.0) / n >= box[0] && Double(x) / n <= box[2] && (Double(y) + 1.0) / n >= box[1] && Double(y) / n <= box[3] { children.append(TileId(parent.z + 1, x, y)) }
            } }
            if children.isEmpty || selected.count + children.count - 1 > cap { blocked.insert(parent); continue }
            selected.remove(at: selected.firstIndex(of: parent)!); selected.append(contentsOf: children)
        }
        var out = selected.sortedBy(distance)
        if !withRing { return out }
        // A ring a quarter of the view beyond each edge, a zoom coarser (a few large tiles), last:
        // what a pan brings in has something drawn at once instead of black while its own
        // tiles load. The view's own tiles keep their full detail.
        var outer: [Double] = []
        for (x, y) in [(-0.25, -0.25), (1.25, -0.25), (-0.25, 1.25), (1.25, 1.25)] {
            guard let a = CameraMath.anchor(pose, width, height, 1.0, x * Double(width), y * Double(height), 0.0) else { return out }
            if outer.isEmpty { outer = [a.mx, a.my, a.mx, a.my] } else { outer = [min(outer[0], a.mx), min(outer[1], a.my), max(outer[2], a.mx), max(outer[3], a.my)] }
        }
        let ring = [max((165.0 + 180) / 360, outer[0]), max(CameraMath.mercatorY(-33.0), outer[1]), min(1.0, outer[2]), min(CameraMath.mercatorY(-49.0), outer[3])]
        let zr = max(0, (out.map { $0.z }.max() ?? z) - 1), n = 1 << zr
        if ring[0] < ring[2] && ring[1] < ring[3] {
            let x0 = jint(floor(ring[0] * Double(n))).coerceIn(0, n - 1), x1 = jint(floor(ring[2] * Double(n))).coerceIn(0, n - 1)
            let y0 = jint(floor(ring[1] * Double(n))).coerceIn(0, n - 1), y1 = jint(floor(ring[3] * Double(n))).coerceIn(0, n - 1)
            var extra: [TileId] = []
            for y in y0...y1 { for x in x0...x1 {
                // Only tiles reaching past the view (those inside it are covered in detail).
                let inside = Double(x) / Double(n) >= box[0] && Double(x + 1) / Double(n) <= box[2] && Double(y) / Double(n) >= box[1] && Double(y + 1) / Double(n) <= box[3]
                if !inside { extra.append(TileId(zr, x, y)) }
            } }
            if extra.count <= max(8, cap / 4) { out += extra.sortedBy(distance) }
        }
        return out
    }
}

/// One source tile's clipped lines in the renderer's packet layout (48-byte header,
/// then the lines). [id] is unique per content: the renderer keeps groups by id, so
/// unchanged tiles are referenced, not re-sent or re-parsed.
final class LineGroup {
    let id: Int64; let bytes: [UInt8]; let lines: Int
    init(_ id: Int64, _ bytes: [UInt8], _ lines: Int) { self.id = id; self.bytes = bytes; self.lines = lines }
    private static let idLock = NSLock()
    private static var nextIdValue: Int64 = 1
    static func nextId() -> Int64 { idLock.lock(); defer { idLock.unlock() }; let v = nextIdValue; nextIdValue += 1; return v }
    enum PackError: Error { case budget }
    static func pack(_ z: Int, _ x: Int, _ y: Int, _ clip: [Double], _ lines: [TopographyStyle.Line]) throws -> LineGroup {
        let total = lines.sumOfInt { $0.points.count }
        guard lines.count <= 65536 && total <= 262144 * 4 else { throw PackError.budget }
        var w = ByteWriter(capacity: 48 + lines.count * 24 + total * 16)
        w.int(z); w.int(x); w.int(y); for v in clip { w.double(v) }; w.int(lines.count)
        for line in lines {
            w.int(line.points.count); w.int(line.color); w.float(line.width); w.float(line.dash); w.float(line.gap); w.int(line.order)
            for p in line.points { w.double(p.x); w.double(p.y) }
        }
        return LineGroup(nextId(), w.bytes, lines.count)
    }
    /// Body length marking a group the renderer already holds (overlay::REFERENCE).
    static let REFERENCE: Int32 = -1
    /// Renderer packet for [groups]: bodies only for groups it does not hold ([held] ids).
    static func packet(_ groups: [LineGroup], _ held: Set<Int64>) -> [UInt8] {
        var w = ByteWriter(capacity: 4 + groups.sumOfInt { 60 + (held.contains($0.id) ? 0 : $0.bytes.count - 48) })
        w.int(groups.count)
        for g in groups {
            let reference = held.contains(g.id), body = g.bytes.count - 48
            w.append(g.bytes[0..<48]); w.long(g.id); w.int(reference ? REFERENCE : Int32(body))
            if !reference && body > 0 { w.append(g.bytes[48...]) }
        }
        return w.bytes
    }
}

/// The names' sprites in one RGBA atlas (NativeLabelAtlas): their rows, the atlas'
/// pixels and metadata for the renderer, and their map points (for projection).
final class LabelAtlas {
    struct Row: Equatable { let label: TopographyStyle.Label; let width: Float; let height: Float }
    let labels: [Row]; let width: Int; let height: Int
    let rgba: PixelStore; let metadata: [UInt8]; let points: [UInt8]
    /// Pixel revision of the shared [rgba] store (see LabelRaster.changedRows).
    let revision: Int64
    init(_ labels: [Row], _ width: Int, _ height: Int, _ rgba: PixelStore, _ metadata: [UInt8], _ points: [UInt8], _ revision: Int64 = 0) {
        self.labels = labels; self.width = width; self.height = height; self.rgba = rgba; self.metadata = metadata; self.points = points; self.revision = revision
    }
    static func empty() -> LabelAtlas { LabelAtlas([], 1, 1, PixelStore(4), [0, 0, 0, 0], []) }
}
/// A shared pixel buffer (the atlas' RGBA, updated in place as names are drawn).
final class PixelStore {
    var bytes: [UInt8]
    init(_ count: Int) { bytes = [UInt8](repeating: 0, count: count) }
    init(_ bytes: [UInt8]) { self.bytes = bytes }
}

/// Collision placement of the map's names (NativeLabels.place, curves, withCurves):
/// by importance, with hysteresis among equals; names along curves letter by letter.
final class LabelPlacement {
    /// Placement entries: row (int), offset x and y (dp), turn (radians, clockwise on screen).
    static let ENTRY = 16
    struct Placed { let index: Int; let x: Float; let y: Float; var angle: Float = 0 }
    /// Screen box for collisions.
    struct Box {
        let left: Float, top: Float, right: Float, bottom: Float
        init(_ l: Float, _ t: Float, _ r: Float, _ b: Float) { left = l; top = t; right = r; bottom = b }
        func intersects(_ o: Box) -> Bool { left < o.right && o.left < right && top < o.bottom && o.top < bottom }
    }
    /// Labels shown by the previous placement, by text: where and their anchors.
    private var shown: [String: [(VectorTile.Point, String)]] = [:]
    /// Same label: the same text within this far on the map (Mercator, ~200 m).
    private static let SAME_PLACE = 5e-6
    private func previous(_ label: TopographyStyle.Label) -> String? {
        shown[label.text]?.first(where: { abs($0.0.x - label.point.x) < LabelPlacement.SAME_PLACE && abs($0.0.y - label.point.y) < LabelPlacement.SAME_PLACE })?.1
    }
    private let lock = NSLock()
    init() {}

    static func encode(_ placed: [Placed]) -> [UInt8] {
        var w = ByteWriter(capacity: 4 + placed.count * ENTRY)
        w.int(placed.count)
        for p in placed { w.int(p.index); w.float(p.x); w.float(p.y); w.float(p.angle) }
        return w.bytes
    }
    static func decode(_ bytes: [UInt8]) -> [Placed] {
        var r = ByteReader(bytes); let n = Int(r.int()); var out: [Placed] = []
        for _ in 0..<n { let i = Int(r.int()); let x = r.float(); let y = r.float(); let a = r.float(); out.append(Placed(index: i, x: x, y: y, angle: a)) }
        return out
    }

    func place(_ atlas: LabelAtlas, _ projected: [Float], _ width: Int, _ height: Int, _ scale: Float) -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        var cells: [Int64: [Box]] = [:]; var selected: [Placed] = []
        var next: [String: [(VectorTile.Point, String)]] = [:]
        func remember(_ label: TopographyStyle.Label, _ anchor: String) { next[label.text, default: []].append((label.point, anchor)) }
        let cell: Float = 64 * scale, padding: Float = 5 * scale
        var named: [String: [Float]] = [:]
        func keys(_ rect: Box) -> [Int64] {
            var result: [Int64] = []
            let y0 = Int(floor(rect.top / cell)), y1 = Int(floor(rect.bottom / cell)), x0 = Int(floor(rect.left / cell)), x1 = Int(floor(rect.right / cell))
            if y1 < y0 || x1 < x0 { return result }
            for y in y0...y1 { for x in x0...x1 { result.append(Int64(x) << 32 | (Int64(y) & 0xffffffff)) } }
            return result
        }
        func hits(_ rect: Box, _ keys: [Int64]) -> Bool { keys.contains { k in cells[k]?.contains { $0.intersects(rect) } == true } }
        // Names along curves first (the Te Araroa name), their letters taking space as any name does.
        for curve in curves(atlas, projected, width, height, scale) {
            let boxes = curve.1
            if boxes.contains(where: { hits($0, keys($0)) }) { continue }
            selected.append(contentsOf: curve.0)
            for b in boxes { for k in keys(b) { cells[k, default: []].append(b) } }
        }
        let before: [String?] = atlas.labels.map { previous($0.label) }
        let order = Array(atlas.labels.indices).sortedBy { i -> PriorityKey in PriorityKey(atlas.labels[i].label.priority, before[i] != nil ? 0 : 1) }
        let w = Float(width), h = Float(height)
        for i in order {
            let row = atlas.labels[i]
            if !row.label.path.isEmpty { continue }
            if i * 3 + 2 >= projected.count || projected[i * 3 + 2] == 0 { continue }
            let px = projected[i * 3], py = projected[i * 3 + 1]
            if px < 0 || py < 0 || px > w || py > h { continue }
            // Pictures fixed to the map: always shown, taking no space from names.
            if row.label.sprite != nil { selected.append(Placed(index: i, x: -row.width / 2, y: row.label.anchor == "bottom" ? -row.height : -row.height / 2)); continue }
            if row.label.circle { selected.append(Placed(index: i, x: -row.width / 2, y: -row.height / 2)); remember(row.label, "circle"); continue }
            let spacing = row.label.spacing * scale
            if spacing > 0, let p = named[row.label.text] {
                var close = false
                var k = 0
                while k < p.count { let dx = p[k] - px, dy = p[k + 1] - py; if dx * dx + dy * dy < spacing * spacing { close = true; break }; k += 2 }
                if close { continue }
            }
            let previous = before[i]
            let anchors: [String] = row.label.variable ? ["top", "bottom", "left", "right"].sortedBy { (a: String) -> Int in a == previous ? 0 : 1 } : [row.label.anchor]
            let gx: Float = row.label.gap >= 0 ? row.label.gap : row.label.size * 0.7, gy: Float = row.label.gap >= 0 ? row.label.gap : row.label.size * 0.5
            for anchor in anchors {
                let ox: Float = anchor == "left" ? gx : anchor == "right" ? -row.width - gx : -row.width / 2
                let oy: Float = anchor == "top" ? gy : anchor == "bottom" ? -row.height - gy : -row.height / 2
                let rect = Box(px + ox * scale - padding, py + oy * scale - padding, px + (ox + row.width) * scale + padding, py + (oy + row.height) * scale + padding)
                if rect.left < 0 || rect.top < 0 || rect.right > w || rect.bottom > h { continue }
                let indexes = keys(rect)
                if hits(rect, indexes) { continue }
                selected.append(Placed(index: i, x: ox, y: oy)); remember(row.label, anchor)
                if spacing > 0 { named[row.label.text, default: []].append(contentsOf: [px, py]) }
                for k in indexes { cells[k, default: []].append(rect) }
                break
            }
        }
        shown = next
        return LabelPlacement.encode(selected)
    }
    /// (priority, shown-before) ordering key.
    private struct PriorityKey: Comparable {
        let a: Double, b: Int
        init(_ a: Double, _ b: Int) { self.a = a; self.b = b }
        static func < (l: PriorityKey, r: PriorityKey) -> Bool { let c = javaCompare(l.a, r.a); return c != 0 ? c < 0 : l.b < r.b }
        static func == (l: PriorityKey, r: PriorityKey) -> Bool { javaCompare(l.a, r.a) == 0 && l.b == r.b }
    }

    /// Names along curves in an atlas: per curve, its points' rows in order and its
    /// letters' rows, with each curve's points packed for projection.
    struct Curves { let curves: [([Int], [Int])]; let inputs: [[UInt8]] }
    /// Projects a curve's points (x, y as f64 pairs) to the screen: x, y, flag (f32
    /// each) per point; the number of points projected.
    typealias Projector = (_ input: [UInt8], _ output: inout [UInt8]) -> Int

    static func curves(_ atlas: LabelAtlas) -> Curves? {
        var vertices: [String: [(Int, Int)]] = [:], glyphs: [String: [Int]] = [:]
        for (i, row) in atlas.labels.enumerated() {
            let l = row.label
            if l.path.isEmpty { continue }
            if l.vertex >= 0 { vertices[l.path, default: []].append((l.vertex, i)) } else if l.glyph >= 0 { glyphs[l.path, default: []].append(i) }
        }
        var curves: [([Int], [Int])] = []
        for path in javaHashOrder(Array(vertices.keys), hash: javaHash) {
            guard let g = glyphs[path] else { continue }
            let v = vertices[path]!.sortedBy { $0.0 }.map { $0.1 }
            curves.append((v, g))
        }
        if curves.isEmpty { return nil }
        let inputs: [[UInt8]] = curves.map { c in
            var w = ByteWriter(capacity: c.0.count * 16)
            for i in c.0 { let p = atlas.labels[i].label.point; w.double(p.x); w.double(p.y) }
            return w.bytes
        }
        return Curves(curves: curves, inputs: inputs)
    }
    /// Writes the curves' points and letters' anchors into [projected] (by row).
    static func project(_ atlas: LabelAtlas, _ set: Curves, _ projected: inout [Float], _ project: Projector) {
        for (k, curve) in set.curves.enumerated() {
            let (v, g) = curve
            var output = [UInt8](repeating: 0, count: v.count * 12)
            if project(set.inputs[k], &output) != v.count { continue }
            var r = ByteReader(output)
            for i in v { projected[i * 3] = r.float(); projected[i * 3 + 1] = r.float(); projected[i * 3 + 2] = r.float() }
            // The letters' shared anchor is the curve's middle point.
            let mid = v[v.count / 2]
            for i in g { projected[i * 3] = projected[mid * 3]; projected[i * 3 + 1] = projected[mid * 3 + 1]; projected[i * 3 + 2] = projected[mid * 3 + 2] }
        }
    }
    /// The placement [base] with its names along curves laid out again for the camera now.
    func withCurves(_ atlas: LabelAtlas, _ set: Curves, _ base: [UInt8], _ project: Projector, _ width: Int, _ height: Int, _ scale: Float, _ zoom: Double? = nil) -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        var projected = [Float](repeating: 0, count: atlas.labels.count * 3)
        LabelPlacement.project(atlas, set, &projected, project)
        let placed = curves(atlas, projected, width, height, scale, zoom).flatMap { $0.0 }
        var kept: [Placed] = []
        for p in LabelPlacement.decode(base) where atlas.labels.getOrNull(p.index)?.label.path.isEmpty ?? true { kept.append(p) }
        kept.append(contentsOf: placed)
        return LabelPlacement.encode(kept)
    }
    /// A curve's name as laid out on the map: the zoom it was last spaced for and which way it reads.
    private struct PathLayout { let zoom: Double; let reversed: Bool }
    private var pathLayouts: [String: PathLayout] = [:]
    /// Names written along curves, as if printed on the map (NativeLabels.curves): each
    /// letter at a fixed place along the curve (by its length on the ground, from the
    /// curve's middle), turned to the curve and kept upright, a little to the curve's left.
    private func curves(_ atlas: LabelAtlas, _ projected: [Float], _ width: Int, _ height: Int, _ scale: Float, _ zoom: Double? = nil) -> [([Placed], [Box])] {
        var vertices: [String: [(Int, Int)]] = [:], glyphs: [String: [(Int, Int)]] = [:]
        for (i, row) in atlas.labels.enumerated() {
            let l = row.label
            if l.path.isEmpty { continue }
            if l.vertex >= 0 { vertices[l.path, default: []].append((l.vertex, i)) } else if l.glyph >= 0 { glyphs[l.path, default: []].append((l.glyph, i)) }
        }
        var out: [([Placed], [Box])] = []
        for path in javaHashOrder(Array(glyphs.keys), hash: javaHash) {
            guard let vs = vertices[path] else { continue }
            let all = vs.sortedBy { $0.0 }.map { $0.1 }
            if all.count < 2 { continue }
            func seen(_ i: Int) -> Bool { i * 3 + 2 < projected.count && projected[i * 3 + 2] != 0 }
            let world = all.map { atlas.labels[$0].label.point }
            var geo = [Double](repeating: 0, count: all.count)
            for k in 1..<all.count { geo[k] = geo[k - 1] + hypot(world[k].x - world[k - 1].x, world[k].y - world[k - 1].y) }
            let length = geo.last!
            if length <= 0 { continue }
            let mid = length / 2
            func screen(_ s: Double) -> (Float, Float)? {
                let t = s.coerceIn(0.0, length); var k = 1
                while k < all.count - 1 && geo[k] < t { k += 1 }
                let a = all[k - 1], b = all[k]
                if !seen(a) || !seen(b) { return nil }
                let f = Float((t - geo[k - 1]) / max(1e-15, geo[k] - geo[k - 1]))
                return (projected[a * 3] + (projected[b * 3] - projected[a * 3]) * f, projected[a * 3 + 1] + (projected[b * 3 + 1] - projected[a * 3 + 1]) * f)
            }
            let letters = glyphs[path]!.sortedBy { $0.0 }
            let rows = letters.map { atlas.labels[$0.1] }
            let anchor = letters.first!.1
            if anchor * 3 + 2 >= projected.count || projected[anchor * 3 + 2] == 0 { continue }
            let ax = projected[anchor * 3], ay = projected[anchor * 3 + 1]
            let size = rows.first!.label.size
            let advances: [Float] = rows.map { max(0, $0.width - 8) * scale }
            let tracking: Float = size * 0.2 * scale
            var total: Float = 0
            for a in advances { total += a }
            total += tracking * Float(rows.count - 1)
            let state = pathLayouts[path]
            func estimated() -> Double? {
                var px = 0.0, ground = 0.0
                for k in 1..<all.count where seen(all[k - 1]) && seen(all[k]) {
                    px += hypot(Double(projected[all[k] * 3] - projected[all[k - 1] * 3]), Double(projected[all[k] * 3 + 1] - projected[all[k - 1] * 3 + 1]))
                    ground += geo[k] - geo[k - 1]
                }
                return px > 0 && ground > 0 ? log(px / (ground * 512.0 * Double(scale))) / log(2.0) : nil
            }
            guard let layoutZoom = zoom ?? state?.zoom ?? estimated() else { continue }
            let perWorld = 512.0 * pow(2.0, layoutZoom) * Double(scale)
            let span = Double(total) / perWorld
            if span > length * 0.95 { continue }
            let s0 = screen(mid - span / 2), s1 = screen(mid + span / 2)
            let across: Float? = (s0 != nil && s1 != nil) ? s1!.0 - s0!.0 : nil
            let reversed: Bool
            if across == nil { reversed = state?.reversed ?? false }
            else if across! < -size * scale { reversed = true }
            else if across! > size * scale { reversed = false }
            else { reversed = state?.reversed ?? (across! < 0) }
            if zoom != nil { pathLayouts[path] = PathLayout(zoom: layoutZoom, reversed: reversed) }
            var placed: [Placed] = [], boxes: [Box] = []
            let lift: Float = size * 0.75 * scale
            var d = 0.0
            for (k, row) in rows.enumerated() {
                let advance = Double(advances[k]) / perWorld
                let centre = reversed ? mid + span / 2 - d - advance / 2 : mid - span / 2 + d + advance / 2
                d += Double(advances[k] + tracking) / perWorld
                let step = max(advance / 2, span * 0.03) * (reversed ? -1 : 1)
                guard let c = screen(centre), let a = screen(centre - step), let b = screen(centre + step) else { continue }
                let angle = atan2(b.1 - a.1, b.0 - a.0)
                let cx = c.0 + sin(angle) * lift, cy = c.1 - cos(angle) * lift
                let h = row.height * scale
                placed.append(Placed(index: letters[k].1, x: (cx - ax) / scale - row.width / 2, y: (cy - ay) / scale - row.height / 2, angle: angle))
                let hx = abs(cos(angle)) * advances[k] / 2 + abs(sin(angle)) * h * 0.35
                let hy = abs(sin(angle)) * advances[k] / 2 + abs(cos(angle)) * h * 0.35
                if advances[k] > 0 { boxes.append(Box(cx - hx, cy - hy, cx + hx, cy + hy)) }
            }
            if !placed.isEmpty { out.append((placed, boxes)) }
        }
        return out
    }
}
