import Foundation

/// Evaluates the actual pinned Capacitor style, rather than duplicating its
/// zoom/filter tables (TopographyStyle.kt).
final class TopographyStyle {
    struct Line: Equatable {
        let points: [VectorTile.Point]; let color: Int32; let width: Float
        var dash: Float = 0; var gap: Float = 0; var order: Int = Int(Int32.max)
        /// As Kotlin's data-class equality: NaN equals NaN.
        static func == (a: Line, b: Line) -> Bool {
            func same(_ x: Float, _ y: Float) -> Bool { x == y || (x.isNaN && y.isNaN) }
            return a.points == b.points && a.color == b.color && same(a.width, b.width) && same(a.dash, b.dash) && same(a.gap, b.gap) && a.order == b.order
        }
    }
    struct Label: Equatable {
        let point: VectorTile.Point; let text: String; let size: Float; let color: Int32; let priority: Double
        var bold = false, circle = false
        var key = ""
        var anchor = "center"
        var variable = false
        /// Line labels (roads, rivers, tracks): MapLibre's symbol-spacing in px; the
        /// same name is not repeated closer than this on screen. 0 for point labels.
        var spacing: Float = 0
        /// A DOC walk's id for track names shown as their walk's (see DocWalks).
        var ref = ""
        /// Shown under its own name but part of the walk [ref] (a section).
        var section = false
        /// An asset font for the text ("" the map's Open Sans), as the Te Araroa name's.
        var font = ""
        /// The halo round the text, or a dot's outline (0: the map's dark halo).
        var halo: Int32 = 0
        /// A picture in place of text (MapSprite: waypoint pins, ruler points, A and B).
        var sprite: MapSpriteImage? = nil
        /// The space (points) between the point and an anchored name (-1: half the text size),
        /// to clear a badge drawn on the point.
        var gap: Float = -1
        /// A hut's place, drawn as its symbol ("hut" or "bivouac"; "" for none).
        var symbol = ""
        /// A name written along a curve (as MapLibre's line labels): rows of the same
        /// [path] are its curve's points ([vertex], no sprite of their own, projected to
        /// find the curve on screen) and its letters ([glyph], in reading order, all
        /// anchored at one point), placed and turned letter by letter (NativeLabels).
        var path = "", vertex = -1, glyph = -1
    }
    struct Output: Equatable { let lines: [Line]; let labels: [Label] }

    /// Label identity grid in world units (2^22 cells, ~10 m at the equator).
    static let LABEL_GRID = 4_194_304.0
    /// At most this many label candidates (the renderer's limit).
    static let MAX_CANDIDATES = 512
    /// Names further than this many screens from the view's centre are not shown
    /// (TerrainView's far-label filter).
    static let FAR_LABEL_SCREENS = 2.5
    /// The label candidates for the view, at most MAX_CANDIDATES (as Android's
    /// TopographyStyle.candidates). A tilted view's distant tiles hold far more names
    /// than that, and cut by importance and then by a fixed key, the names nearest the
    /// camera lost their places to distant ones that are hidden anyway: which survived
    /// changed with the tiles a turn brought into view, so names showed only at some
    /// rotations. Now within the far-label reach first, then by importance, nearest
    /// first (ground distance from the centre does not change as the map turns).
    /// Returned in the fixed (priority, key) order, so the atlas keeps its slots.
    /// Names along a curve count as near (laid out whole).
    static func candidates(_ labels: [Label], _ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double) -> [Label] {
        var seen = Set<String>(), distinct: [Label] = []
        for l in labels where seen.insert(l.key).inserted { distinct.append(l) }
        let fixed: (Label, Label) -> Bool = { a, b in let c = javaCompare(a.priority, b.priority); return c != 0 ? c < 0 : a.key.utf16.lexicographicallyPrecedes(b.key.utf16) }
        if distinct.count <= MAX_CANDIDATES { return distinct.sorted(by: fixed) }
        let cx = (pose.longitude + 180) / 360, cy = CameraMath.mercatorY(pose.latitude)
        let reach = Double(max(width, height)) / max(scale, 1e-6) / (512.0 * pow(2.0, pose.zoom)) * FAR_LABEL_SCREENS
        let ranked = distinct.map { l -> (Label, Double) in (l, l.path.isEmpty ? hypot(l.point.x - cx, l.point.y - cy) : 0) }
            .sorted { a, b in
                let (fa, fb) = (a.1 <= reach ? 0 : 1, b.1 <= reach ? 0 : 1)
                if fa != fb { return fa < fb }
                let c = javaCompare(a.0.priority, b.0.priority)
                if c != 0 { return c < 0 }
                if a.1 != b.1 { return a.1 < b.1 }
                return a.0.key.utf16.lexicographicallyPrecedes(b.0.key.utf16)
            }
        return ranked.prefix(MAX_CANDIDATES).map { $0.0 }.sorted(by: fixed)
    }
    static let LATER_NAMES: [String: Double] = ["nz-rivers": 15.5, "nz-river-polygons": 14.5]
    /// Line-placed river names: one label per name per tile.
    static let ONE_PER_NAME: Set<String> = ["nz-rivers", "nz-river-polygons"]
    /// Track names repeat along the track (MapLibre's symbol-spacing).
    static let TRACK_LABELS = "nz-tracks-label"
    /// Tile zoom from which tracks other than Great Walks are named.
    static let TRACK_NAME_ZOOM = 13
    static let HUT_LABELS = "nz-huts-label"
    /// Hut dots (circles at the hut's place, under its name).
    static let HUT_DOTS = "nz-huts-dot"
    /// From a hut's place to its name (points): clear of its symbol.
    static let HUT_NAME_GAP: Float = 12
    /// The same beside the ring of the hut whose page is open.
    static let HUT_RING_GAP: Float = 24
    /// A hut's place in LINZ's data and in search differ by up to about this (metres).
    static let HUT_RING_REACH = 150.0
    /// The hut the ring goes round: the one drawn nearest [at] ([drawn]), else [at] itself.
    static func ringPlace(_ at: VectorTile.Point, _ drawn: [VectorTile.Point]) -> VectorTile.Point {
        let reach = HUT_RING_REACH / (40_075_016.7 * cos(CameraMath.latitude(at.y) * .pi / 180))
        func away(_ p: VectorTile.Point) -> Double { hypot(p.x - at.x, p.y - at.y) }
        guard let near = drawn.minByOrNull(away), away(near) <= reach else { return at }
        return near
    }
    /// The names with that hut's moved clear of its ring at [ring].
    static func clearOfRing(_ labels: [Label], _ ring: VectorTile.Point) -> [Label] {
        labels.map { l in
            guard l.key.hasPrefix(HUT_LABELS + ":"), hypot(l.point.x - ring.x, l.point.y - ring.y) < 1e-7 else { return l }
            var moved = l; moved.gap = HUT_RING_GAP; return moved
        }
    }
    /// Large DOC walks rank with the style's Great Walks.
    static let WALK_PRIORITY = 15.0
    /// At most this many candidates per track name per tile.
    static let MAX_REPEATS = 24
    /// Grid for the across-line coordinate in repeat keys (~0.9 km in NZ).
    private static let CROSS_GRID = 32_768.0

    private let specs: [[String: JavaValue]]

    init(_ json: String) throws {
        guard let data = json.data(using: .utf8), let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            throw JSONError(description: "style is not a JSON array")
        }
        specs = rows.map { row -> [String: JavaValue] in
            var spec = JavaValue(json: row).objectValue ?? [:]
            let id = spec["id"]?.javaString ?? ""
            // Performance: river names start later than in Capacitor (1.5 zooms for
            // rivers, 1.5 for lake-river polygons). Track names follow Capacitor.
            if let later = TopographyStyle.LATER_NAMES[id] { spec["minzoom"] = .double(later) }
            // Track names one zoom earlier than Capacitor: other tracks from zoom 13
            // (was 14). Great Walks and large DOC walks start at the layer's zoom 12
            // here, and at zoom 11 from DOC's own walk lines (MapLayers).
            if id == TopographyStyle.TRACK_LABELS, let filter = spec["filter"] { spec["filter"] = TopographyStyle.earlierTrackNames(filter).0 }
            return spec
        }
    }
    /// The track name filter's [">=",["zoom"],["case",…,12,14]]: its last value to
    /// TRACK_NAME_ZOOM (the first such, depth first, as the Kotlin walk). Returns the
    /// new filter and whether it was changed.
    private static func earlierTrackNames(_ filter: JavaValue) -> (JavaValue, Bool) {
        guard var a = filter.arrayValue else { return (filter, false) }
        if a.first?.stringValue == ">=", a.count > 2, a[1].arrayValue?.first?.stringValue == "zoom" {
            if var c = a[2].arrayValue, c.first?.stringValue == "case", c.count >= 4 {
                c[c.count - 1] = .int(Int32(TRACK_NAME_ZOOM)); a[2] = .array(c)
                return (.array(a), true)
            }
        }
        for i in a.indices {
            let (changed, done) = earlierTrackNames(a[i])
            a[i] = changed
            if done { return (.array(a), true) }
        }
        return (.array(a), false)
    }
    /// Where [path] crosses the world grid lines of zoom [g] (cells of 512 px at
    /// camera zoom g), with a key that names the line at its coarsest zoom. Crossings
    /// of zoom g's lines are also crossings at g+1, with the same key, so zooming in
    /// only adds names and those already placed keep their identity (no reloading)
    /// whichever source tile they come from.
    static func crossings(_ path: [VectorTile.Point], _ g: Int, _ limit: Int = MAX_REPEATS) -> [(VectorTile.Point, String)] {
        let n = Double(Int64(1) << Int64(g.coerceIn(0, 30)))
        var out: [(VectorTile.Point, String)] = []
        func line(_ k: Int64) -> String { var kk = k, gg = g; while gg > 0 && kk % 2 == 0 { kk /= 2; gg -= 1 }; return "\(gg)/\(kk)" }
        if path.count < 2 { return out }
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            for vertical in [true, false] {
                let a0 = vertical ? a.x : a.y, b0 = vertical ? b.x : b.y
                let ka = Int64((a0 * n).rounded(.down)), kb = Int64((b0 * n).rounded(.down))
                if ka == kb { continue }
                for k in (min(ka, kb) + 1)...max(ka, kb) {
                    let t = (Double(k) / n - a0) / (b0 - a0)
                    let p = VectorTile.Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                    let across = Int64(((vertical ? p.y : p.x) * CROSS_GRID).rounded(.down))
                    out.append((p, "\(vertical ? "v" : "h")\(line(k)):\(across)"))
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }
    private func truth(_ value: JavaValue) -> Bool {
        switch value {
        case .null: return false
        case .bool(let b): return b
        case .int, .long, .double: return value.doubleValue! != 0.0
        case .string(let s): return !s.isEmpty
        default: return true
        }
    }
    private func number(_ value: JavaValue, _ fallback: Double = 0.0) -> Double {
        if let d = value.doubleValue { return d }
        if value.isNull { return fallback }
        return Double(value.javaString) ?? fallback
    }
    private func eval(_ value: JavaValue?, _ p: [String: JavaValue], _ zoom: Double, _ vars: [String: JavaValue] = [:]) -> JavaValue {
        guard let value else { return .null }
        guard let a = value.arrayValue else { return value }
        func arg(_ i: Int) -> JavaValue { eval(i < a.count ? a[i] : .null, p, zoom, vars) }
        func num(_ i: Int) -> Double { number(arg(i)) }
        func eq(_ x: JavaValue, _ y: JavaValue) -> Bool { x.javaEquals(y) || (x.isNumber && y.isNumber && x.doubleValue! == y.doubleValue!) }
        let op = a.first.map { $0.isNull ? "" : $0.javaString } ?? ""
        switch op {
        case "literal": return a.count > 1 ? a[1] : .null
        case "get": return p[a.count > 1 ? a[1].javaString : ""] ?? .null
        case "has": return .bool(p[a.count > 1 ? a[1].javaString : ""] != nil)
        case "zoom": return .double(zoom)
        case "var": return vars[a.count > 1 ? a[1].javaString : ""] ?? .null
        case "let":
            var local = vars
            var i = 1
            while i < a.count - 1 { local[a[i].javaString] = eval(a[i + 1], p, zoom, local); i += 2 }
            return eval(a[a.count - 1], p, zoom, local)
        case "all": return .bool((1..<max(1, a.count)).allSatisfy { truth(arg($0)) })
        case "any": return .bool((1..<max(1, a.count)).contains { truth(arg($0)) })
        case "!": return .bool(!truth(arg(1)))
        case "==": return .bool(eq(arg(1), arg(2)))
        case "!=": return .bool(!eq(arg(1), arg(2)))
        case ">=": return .bool(num(1) >= num(2))
        case "<=": return .bool(num(1) <= num(2))
        case ">": return .bool(num(1) > num(2))
        case "<": return .bool(num(1) < num(2))
        case "in":
            let target = arg(1), list = arg(2)
            if let items = list.arrayValue { return .bool(items.contains { $0.javaEquals(target) }) }
            if list.isNull { return .bool(false) }
            return .bool(list.javaString.contains(target.isNull ? "" : target.javaString))
        case "coalesce":
            for i in 1..<max(1, a.count) { let v = arg(i); if !v.isNull { return v } }
            return .null
        case "to-number": return .double(number(arg(1), number(arg(2))))
        case "to-string":
            let v = arg(1)
            if v.isNull { return .string("") }
            if let d = v.doubleValue, d == d.rounded(.down) {
                // Kotlin's toLong() saturates (Swift's Int64(_:) would trap).
                let l: Int64 = d >= 9.223372036854775807e18 ? .max : d <= -9.223372036854775808e18 ? .min : Int64(d)
                return .string(String(l))
            }
            return .string(v.javaString)
        case "concat": return .string((1..<max(1, a.count)).map { let v = arg($0); return v.isNull ? "" : v.javaString }.joined())
        case "+": return .double(num(1) + num(2))
        case "/": return .double(num(1) / num(2))
        case "case":
            var i = 1
            while i < a.count - 1 { if truth(arg(i)) { return arg(i + 1) }; i += 2 }
            return arg(a.count - 1)
        case "interpolate":
            let input = num(2)
            var i = 3
            while i + 2 < a.count && input > number(a[i + 2]) { i += 2 }
            if i + 2 >= a.count { return arg(a.count - 1) }
            let t = ((input - number(a[i])) / (number(a[i + 2]) - number(a[i]))).coerceIn(0.0, 1.0)
            return .double(number(arg(i + 1)) + (number(arg(i + 3)) - number(arg(i + 1))) * t)
        default: return .null
        }
    }
    private var colors: [String: Int32] = [:]
    private let colorLock = NSLock()
    /// Kotlin's roundToInt (half up).
    private static func roundToInt(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
    private func color(_ value: JavaValue, _ fallback: Int32 = Int32(bitPattern: 0xffffffff)) -> Int32 {
        if value.isNull { return fallback }
        let text = value.javaString
        colorLock.lock(); defer { colorLock.unlock() }
        if let c = colors[text] { return c }
        var result = fallback
        if text.hasPrefix("rgba(") {
            let inner = text.split(separator: "(", maxSplits: 1).last.map { $0.split(separator: ")", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" } ?? ""
            let parts = inner.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count >= 4, parts.allSatisfy({ $0 != nil }) {
                let p = parts.map { $0! }
                let alpha = TopographyStyle.roundToInt(p[3] * 255).coerceIn(0, 255)
                let v = (alpha << 24) | (Int(p[0]).coerceIn(0, 255) << 16) | (Int(p[1]).coerceIn(0, 255) << 8) | Int(p[2]).coerceIn(0, 255)
                result = Int32(truncatingIfNeeded: v)
            }
        } else if text.hasPrefix("#") && text.count == 7, let rgb = Int(text.dropFirst(), radix: 16) {
            result = Int32(truncatingIfNeeded: 0xff000000 | rgb)
        }
        colors[text] = result
        return result
    }
    private func group(_ id: String) -> String {
        if id.hasPrefix("nz-peaks") { return "peaks" }
        if id.contains("roads") { return "roads" }
        if id.contains("tracks") { return "tracks" }
        if id.contains("huts") { return "huts" }
        if id.contains("contours") { return "contours" }
        return "names"
    }
    private func optDouble(_ spec: [String: JavaValue], _ key: String, _ fallback: Double) -> Double {
        guard let v = spec[key], !v.isNull else { return fallback }
        return v.doubleValue ?? Double(v.javaString) ?? fallback
    }
    private func id(_ spec: [String: JavaValue]) -> String { spec["id"]?.javaString ?? "" }
    func sourceLayers(_ state: MapSettings.State, _ zoom: Double) -> Set<String> {
        Set(specs.filter { state.enabled(group(id($0))) && zoom >= optDouble($0, "minzoom", 0.0) && zoom < optDouble($0, "maxzoom", 30.0) }
            .map { $0["source-layer"]?.javaString ?? "" })
    }
    /// Same name, layer and place (to ~10 m) is the same label whichever source tile
    /// it came from. With the feature id and exact point in the key, a hut from the
    /// next tile zoom was a new label: it lost its placement and visibly reloaded
    /// while zooming.
    func labelKey(_ layer: String, _ text: String, _ point: VectorTile.Point) -> String {
        "\(layer):\(text):\(Int64((point.x * TopographyStyle.LABEL_GRID).rounded(.down))):\(Int64((point.y * TopographyStyle.LABEL_GRID).rounded(.down)))"
    }
    /// String.take(256): the first 256 UTF-16 units.
    private static func take256(_ s: String) -> String {
        let units = Array(s.utf16)
        return units.count <= 256 ? s : String(decoding: units[0..<256], as: UTF16.self)
    }
    /// [zoom] is the camera zoom: layer min/max zoom, paint and layout, as in
    /// MapLibre. [tileZoom] is the source tile's zoom: MapLibre evaluates ["zoom"]
    /// inside filters per tile, so distant coarser tiles in a pitched view omit minor
    /// peaks, huts and track names exactly as the Capacitor app does.
    /// [withLines] false: names only (the lines are cached apart; see MapLayers).
    func build(_ features: [VectorTile.Feature], _ state: MapSettings.State, _ zoom: Double, tileZoom: Double? = nil, withLines: Bool = true) -> Output {
        let tileZoom = tileZoom ?? zoom.rounded(.down)
        var lines: [Line] = [], labels: [Label] = []
        var grouped: [String: [VectorTile.Feature]] = [:]
        for f in features { grouped[f.layer, default: []].append(f) }
        var named = Set<String>()
        // Track names: one at the middle of each named track per tile (kept at every
        // camera zoom), plus candidates where it crosses the grid.
        var repeats: [String: Int] = [:]
        var single: [String: Label] = [:], singleOrder: [String] = []
        for (order, spec) in specs.enumerated() {
            let id = id(spec), group = group(id)
            if !state.enabled(group) || zoom < optDouble(spec, "minzoom", 0.0) || zoom >= optDouble(spec, "maxzoom", 30.0) { continue }
            let kind = spec["type"]?.javaString ?? ""
            let paint = spec["paint"]?.objectValue ?? [:]
            let layout = spec["layout"]?.objectValue ?? [:]
            if kind == "line" && !withLines { continue }
            for f in grouped[spec["source-layer"]?.javaString ?? ""] ?? [] {
                let props = f.properties.mapValues { JavaValue(property: $0) }
                // A piece of a large DOC walk is named like a Great Walk (from tile zoom 12).
                let walk: String? = id == TopographyStyle.TRACK_LABELS ? f.properties[DocWalks.WALK] as? String : nil
                if !truth(eval(spec["filter"] ?? .bool(true), props, walk != nil ? max(tileZoom, 14.0) : tileZoom)) { continue }
                if kind == "line" {
                    let c = color(eval(paint["line-color"], props, zoom))
                    let opacity = number(eval(paint["line-opacity"] ?? .double(1.0), props, zoom), 1.0)
                    let alpha = TopographyStyle.roundToInt(Double(UInt32(bitPattern: c) >> 24) * opacity).coerceIn(0, 255)
                    let rgba = Int32(truncatingIfNeeded: (Int(UInt32(bitPattern: c)) & 0x00ffffff) | (alpha << 24))
                    let width = Float(number(eval(paint["line-width"] ?? .int(1), props, zoom), 1.0))
                    let dash = paint["line-dasharray"]?.arrayValue
                    func dashAt(_ i: Int) -> Float { guard let d = dash, i < d.count, let v = d[i].doubleValue else { return .nan }; return Float(v) }
                    for path in f.paths where path.count >= 2 {
                        lines.append(Line(points: path, color: rgba, width: width, dash: dash != nil ? dashAt(0) * width : 0, gap: dash != nil ? dashAt(1) * width : 0, order: order))
                    }
                } else {
                    guard let path = f.paths.maxByOrNull({ $0.count }) else { continue }
                    let ownValue = kind == "circle" ? JavaValue.null : eval(layout["text-field"], props, zoom)
                    let own = kind == "circle" ? "" : (ownValue.isNull ? "" : ownValue.javaString.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                    if kind != "circle" && own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    // Sections show their walk's name until CHILD_NAMES, then their own.
                    let asWalk = walk != nil && (zoom < DocWalks.CHILD_NAMES || own == walk)
                    let text = asWalk ? walk! : own
                    // A name that is a DOC walk's opens that walk's summary: the walk's name
                    // on a section, or a track that is the walk itself. A section under its
                    // own name opens as a section of the walk.
                    let ref = (f.properties[DocWalks.WALK_ID] as? String) ?? ""
                    let section = walk != nil && !asWalk
                    let size: Float = kind == "circle" ? Float(number(paint["circle-radius"] ?? .null, 4.0)) : asWalk ? 12 : Float(number(eval(layout["text-size"] ?? .int(12), props, zoom), 12.0))
                    let spacing: Float = layout["symbol-placement"]?.javaString == "line" ? Float(optDouble(layout, "symbol-spacing", 250.0)) : 0
                    let c = color(eval(paint[kind == "circle" ? "circle-color" : "text-color"], props, zoom))
                    let priority = asWalk ? TopographyStyle.WALK_PRIORITY : number(eval(layout["symbol-sort-key"] ?? .int(100), props, zoom), 100.0)
                    let bold = layout["text-font"]?.arrayValue.map { JavaValue.array($0).javaString.contains("Bold") } ?? false
                    let anchor = layout["text-anchor"].map { $0.isNull ? "center" : $0.javaString } ?? "center"
                    if id == TopographyStyle.TRACK_LABELS && f.type != 3 {
                        for p in f.paths {
                            if repeats[text, default: 0] >= TopographyStyle.MAX_REPEATS { break }
                            for (point, place) in TopographyStyle.crossings(p, Int(zoom.rounded(.down)), TopographyStyle.MAX_REPEATS - repeats[text, default: 0]) {
                                if !named.insert(id + "\u{0}" + text + "\u{0}" + place).inserted { continue }
                                labels.append(Label(point: point, text: TopographyStyle.take256(text), size: size, color: c, priority: priority, bold: bold, circle: false,
                                                    key: "\(id):\(text):\(place)", anchor: anchor, variable: false, spacing: spacing, ref: ref, section: section))
                                repeats[text, default: 0] += 1
                            }
                        }
                        if single[text] == nil, let point = anchorOf(path) {
                            single[text] = Label(point: point, text: TopographyStyle.take256(text), size: size, color: c, priority: priority, bold: bold, circle: false,
                                                 key: labelKey(id, text, point), anchor: anchor, variable: false, spacing: spacing, ref: ref, section: section)
                            singleOrder.append(text)
                        }
                        continue
                    }
                    // Line labels: one candidate per name per tile, however many pieces the
                    // road or river is split into.
                    if (TopographyStyle.ONE_PER_NAME.contains(id) || spacing > 0) && !named.insert(id + "\u{0}" + text).inserted { continue }
                    guard let point = f.type == 3 ? polygonAnchor(f.paths) : anchorOf(path) else { continue }
                    labels.append(Label(point: point, text: TopographyStyle.take256(text), size: size, color: c, priority: priority, bold: bold, circle: kind == "circle",
                                        key: labelKey(id, text, point), anchor: anchor, variable: layout["text-variable-anchor"] != nil, spacing: spacing,
                                        gap: id == TopographyStyle.HUT_LABELS ? TopographyStyle.HUT_NAME_GAP : -1,
                                        symbol: id != TopographyStyle.HUT_DOTS ? "" : (f.properties["amenity"] as? String) == "bivouac" ? "bivouac" : "hut"))
                }
            }
        }
        labels += singleOrder.map { single[$0]! }
        return Output(lines: lines, labels: labels)
    }
    private func polygonAnchor(_ paths: [[VectorTile.Point]]) -> VectorTile.Point? {
        let all = paths.flatMap { $0 }
        if all.isEmpty { return nil }
        let minY = all.map { $0.y }.min()!, maxY = all.map { $0.y }.max()!
        var best: VectorTile.Point?
        var bestWidth = 0.0
        // Scan interior spans across all rings; even/odd intersections preserve holes.
        for fraction in [0.5, 0.35, 0.65, 0.2, 0.8] {
            let y = minY + (maxY - minY) * fraction
            var hits: [Double] = []
            for path in paths where path.count > 1 {
                for i in 1..<path.count {
                    let a = path[i - 1], b = path[i]
                    if (a.y > y) != (b.y > y) { hits.append(a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)) }
                }
            }
            hits.sort()
            var i = 0
            while i < hits.count - 1 {
                let width = hits[i + 1] - hits[i]
                if width > bestWidth { bestWidth = width; best = VectorTile.Point((hits[i] + hits[i + 1]) / 2, y) }
                i += 2
            }
        }
        return best ?? anchorOf(paths.maxByOrNull { $0.count } ?? [])
    }
    private func anchorOf(_ path: [VectorTile.Point]) -> VectorTile.Point? {
        if path.isEmpty { return nil }
        if path.count == 1 { return path[0] }
        var sum = 0.0
        for i in 1..<path.count { sum += hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y) }
        var remaining = sum / 2
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i], span = hypot(b.x - a.x, b.y - a.y)
            if remaining <= span && span > 0 { let t = remaining / span; return VectorTile.Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
            remaining -= span
        }
        return path[0]
    }
}
