import Foundation

/// Which map tracks belong to a larger DOC walk (a circuit, traverse or
/// multi-day walk), from DOC's walk lines (CC BY 4.0). The map (LINZ) names
/// each piece on its own: part of the Gillespie Pass Circuit is "Siberia
/// Track". A piece mostly within [NEAR_METERS] of a large walk's line carries
/// that walk's name until [CHILD_NAMES], then its own. (DocWalks.kt)
enum DocWalks {
    /// Camera zoom from which a section shows its own name instead of its walk's.
    static let CHILD_NAMES = 15.0
    /// Walk lines are fetched per tile of this zoom (about 40 km in NZ).
    static let DATA_ZOOM = 10
    /// Walks are matched to map tracks from this camera zoom.
    static let MIN_ZOOM = 11.5
    static let NEAR_METERS = 50.0
    /// A track named like a DOC walk whose line is this close is that walk.
    static let NAMED_METERS = 3000.0
    /// Share of a map track that must lie along the walk.
    static let COVER = 0.7
    /// Feature properties set on map tracks that belong to a walk.
    static let WALK = "ridgeline:walk"
    static let WALK_ID = "ridgeline:walkId"

    final class Info {
        let guid: String, name: String, difficulty: String, time: String, page: String
        init(_ guid: String, _ name: String, _ difficulty: String, _ time: String, _ page: String) {
            self.guid = guid; self.name = name; self.difficulty = difficulty; self.time = time; self.page = page
        }
        /// A circuit, traverse, crossing or multi-day walk: not a collection
        /// ("Wilkin Valley tracks") or a short walk.
        var large: Bool { !DocWalks.collection(name) && (DocWalks.DAYS.containsMatchIn(time) || DocWalks.LARGE.containsMatchIn(name)) }
    }
    fileprivate static let DAYS = JRegex("\\bdays?\\b", ignoreCase: true)
    fileprivate static let LARGE = JRegex("\\b(circuit|traverse|crossing|walkway|great walk)\\b", ignoreCase: true)
    private static let COLLECTION = JRegex("\\b(tracks|routes|walks|trails)\\b", ignoreCase: true)
    /// A DOC page for several tracks ("Wilkin Valley tracks"), not one walk.
    static func collection(_ name: String) -> Bool { COLLECTION.containsMatchIn(name) && !PAIR.containsMatchIn(name) }
    /// "Greenstone and Caples tracks": two tracks walked as one (a loop), not a collection.
    private static let PAIR = JRegex("^[^,]+\\s+and\\s+[^,]+\\s+(tracks|walks|routes)$", ignoreCase: true)

    /// Every DOC walk (about 1,350; ~50 KB compressed), keyed by its line id.
    static func listUrl() -> String { DocTracks.ORG + "DOC_Walking_Experiences/FeatureServer/0/query?where=1%3D1&outFields=name%2Cdifficulty%2CcompletionTime%2CwalkingAndTrampingWebPage&returnGeometry=false&f=json" }
    static func parseList(_ json: String) -> [String: Info] {
        guard let root = try? JSONObject(json), let list = root.optJSONArray("features") else { return [:] }
        var out: [String: Info] = [:]
        for i in 0..<list.length() {
            guard let a = list.optJSONObject(i)?.optJSONObject("attributes") else { continue }
            func t(_ k: String) -> String { a.isNull(k) ? "" : a.optString(k).ktrim }
            let page = t("walkingAndTrampingWebPage")
            guard let guid = DocTracks.guidOf(page) else { continue }
            out[guid] = Info(guid, t("name"), t("difficulty"), t("completionTime"), page)
        }
        return out
    }
    /// Walk lines crossing a data tile, generalised to about 10 m, in WGS84.
    /// The [DATA_ZOOM] tiles under a download: its painted cells' tiles, else its box's.
    static func dataTiles(_ west: Double, _ south: Double, _ east: Double, _ north: Double, _ cells: [Int: Int]?) -> [(Int, Int)] {
        if let c = cells {
            let shift = PaintedArea.CELL_ZOOM - DATA_ZOOM
            var seen = Set<Int>(), out: [(Int, Int)] = []
            for k in c.keys { let x = (k & 0xffff) >> shift, y = (k >> 16) >> shift; if seen.insert(y << 16 | x).inserted { out.append((x, y)) } }
            return out
        }
        let n = 1 << DATA_ZOOM
        let x0 = Int(floor((west + 180) / 360 * Double(n))).coerceIn(0, n - 1), x1 = Int(floor((east + 180) / 360 * Double(n))).coerceIn(0, n - 1)
        let y0 = Int(floor(CameraMath.mercatorY(north) * Double(n))).coerceIn(0, n - 1), y1 = Int(floor(CameraMath.mercatorY(south) * Double(n))).coerceIn(0, n - 1)
        return (y0...y1).flatMap { y in (x0...x1).map { x in (x, y) } }
    }
    static func linesUrl(_ z: Int, _ x: Int, _ y: Int) -> String { DocTracks.linesNearUrl(tileBox(z, x, y)) }
    /// A tile's [west, south, east, north] in degrees.
    static func tileBox(_ z: Int, _ x: Int, _ y: Int) -> [Double] {
        let n = Double(1 << z)
        func lon(_ v: Double) -> Double { v / n * 360 - 180 }
        func lat(_ v: Double) -> Double { CameraMath.latitude(v / n) }
        return [lon(Double(x)), lat(Double(y) + 1.0), lon(Double(x) + 1.0), lat(Double(y))]
    }

    /// A walk line in Web Mercator world units (0..1). [whole]: DOC's entire line of a
    /// large walk, side trips included: for matching a track to its walk by name,
    /// never for naming others.
    final class Line {
        let guid: String, meters: Double, paths: [[VectorTile.Point]], whole: Bool
        init(_ guid: String, _ meters: Double, _ paths: [[VectorTile.Point]], _ whole: Bool = false) { self.guid = guid; self.meters = meters; self.paths = paths; self.whole = whole }
    }
    static func lines(_ walkLines: [DocTracks.WalkLine], _ whole: Bool = false) -> [Line] {
        walkLines.map { w in Line(w.guid, w.meters, w.paths.map { p in p.map { VectorTile.Point(($0.longitude + 180) / 360, CameraMath.mercatorY($0.latitude)) } }, whole) }
    }

    /// Segments of [lines] bucketed on a grid (cells of zoom [GRID_ZOOM], about
    /// 440 m in NZ), so "which walks pass within 50 m" checks a few segments.
    final class Index {
        static let GRID_ZOOM = 16
        let lines: [Line]
        private var cells: [Int64: [Int]] = [:]
        private var segs: [(Double, Double, Double, Double, Int)] = []
        init(_ lines: [Line]) {
            self.lines = lines
            let n = Double(1 << Index.GRID_ZOOM)
            for (li, l) in lines.enumerated() {
                for p in l.paths where p.count >= 2 {
                    for i in 1..<p.count {
                        let a = p[i - 1], b = p[i], s = segs.count
                        segs.append((a.x, a.y, b.x, b.y, li))
                        for cx in jint((min(a.x, b.x) * n).rounded(.down))...jint((max(a.x, b.x) * n).rounded(.down)) {
                            for cy in jint((min(a.y, b.y) * n).rounded(.down))...jint((max(a.y, b.y) * n).rounded(.down)) {
                                cells[Index.key(cx, cy), default: []].append(s)
                            }
                        }
                    }
                }
            }
        }
        var isEmpty: Bool { lines.isEmpty }
        /// Lines (indexes) within [r] world units of ([x], [y]).
        func near(_ x: Double, _ y: Double, _ r: Double, _ out: inout Set<Int>) {
            let n = Double(1 << Index.GRID_ZOOM)
            for cx in jint(((x - r) * n).rounded(.down))...jint(((x + r) * n).rounded(.down)) {
                for cy in jint(((y - r) * n).rounded(.down))...jint(((y + r) * n).rounded(.down)) {
                    guard let list = cells[Index.key(cx, cy)] else { continue }
                    for s in list {
                        let g = segs[s]
                        if out.contains(g.4) { continue }
                        if Index.distance(x, y, g.0, g.1, g.2, g.3) <= r { out.insert(g.4) }
                    }
                }
            }
        }
        private static func key(_ x: Int, _ y: Int) -> Int64 { (Int64(x) << 32) | (Int64(y) & 0xffffffff) }
        static func distance(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
            let dx = bx - ax, dy = by - ay, l = dx * dx + dy * dy
            let t = l == 0.0 ? 0.0 : (((px - ax) * dx + (py - ay) * dy) / l).coerceIn(0.0, 1.0)
            return hypot(ax + dx * t - px, ay + dy * t - py)
        }
    }
    /// World units for [meters] at world y [y].
    static func worldMeters(_ meters: Double, _ y: Double) -> Double { let lat = CameraMath.latitude(y); return meters / (40_075_016.686 * max(0.05, cos(lat.radians))) }

    private static let generic: Set<String> = ["track", "tracks", "walk", "walks", "walkway", "route", "routes", "circuit", "loop", "the", "great", "trail", "and"]
    private static func words(_ name: String) -> [String] { PlaceSearch.normalize(name).ksplit(" ").filter { !$0.isEmpty && !generic.contains($0) } }
    /// The map's name and a DOC walk's name are the same walk: equal without
    /// generic words ("Gillespie Pass Circuit Track" and "Gillespie Pass Circuit").
    static func sameName(_ a: String, _ b: String) -> Bool { let x = words(a), y = words(b); return !x.isEmpty && x == y }
    /// The DOC walk a map track belongs to, and whether the track shows that
    /// walk's name until [CHILD_NAMES] (see DocWalks.kt for the rules).
    static func walkFor(_ path: [VectorTile.Point], _ own: String, _ index: Index, _ infos: [String: Info]) -> (Line, Bool)? {
        if path.count < 2 || index.isEmpty { return nil }
        let step = max(1, path.count / 40)
        var counts: [Int: Int] = [:], countOrder: [Int] = [], samples = 0, near = Set<Int>()
        let r = worldMeters(NEAR_METERS, path[0].y)
        var i = 0
        while i < path.count {
            let p = path[i]; near.removeAll(); index.near(p.x, p.y, r, &near)
            // A HashSet's order (Java's, for these small ints) decides first insertion.
            for li in javaHashOrder(near.sorted()) { if counts[li] == nil { countOrder.append(li) }; counts[li, default: 0] += 1 }
            samples += 1; i += step
        }
        // In Java's HashMap order, as Kotlin filters and maps it.
        let along = javaHashOrder(countOrder).filter { Double(counts[$0]!) >= Double(samples) * COVER }.map { index.lines[$0] }.filter { infos[$0.guid] != nil }
        // DOC's line can stop short of the walk: a track with a nearby DOC walk's own name is that walk.
        if along.isEmpty {
            if own.isBlank { return nil }
            var close = Set<Int>()
            index.near(path[path.count / 2].x, path[path.count / 2].y, worldMeters(NAMED_METERS, path[0].y), &close)
            return javaHashOrder(close.sorted()).map { index.lines[$0] }.filter { infos[$0.guid].map { sameName(own, $0.name) } == true }.minByOrNull { $0.meters }.map { ($0, infos[$0.guid]!.large) }
        }
        if let l = along.filter({ !own.isBlank && sameName(own, infos[$0.guid]!.name) }).minByOrNull({ $0.meters }) { return (l, infos[l.guid]!.large) }
        // Its name is part of a walk's: "Greenstone Track" in "Greenstone and
        // Caples tracks", "Rees Track" in "Rees-Dart Track" (of two, the walk naming it first).
        let ownWords = words(own)
        if !ownWords.isEmpty {
            var best: (Line, Int, Int, Double)?
            for l in along {
                let w = words(infos[l.guid]!.name)
                guard Set(w).isSuperset(of: ownWords) else { continue }
                let k = (l, w.count - ownWords.count, w.firstIndex(of: ownWords[0]) ?? -1, l.meters)
                if best == nil || (k.1, k.2) < (best!.1, best!.2) || ((k.1, k.2) == (best!.1, best!.2) && k.3 < best!.3) { best = k }
            }
            if let b = best { return (b.0, infos[b.0.guid]!.large) }
        }
        // Large walks take precedence over a track's own section name; of several, the most specific.
        if let l = along.filter({ !$0.whole && infos[$0.guid]!.large }).minByOrNull({ $0.meters }) { return (l, true) }
        // Otherwise it opens the most specific DOC walk along it, under its own name.
        return along.minByOrNull { $0.meters }.map { ($0, false) }
    }
    /// [features] with each map track marked by its DOC walk ([WALK_ID], for
    /// taps) and, for large walks, the walk's name ([WALK]); unnamed pieces of
    /// a large walk take its name.
    static func mark(_ features: [VectorTile.Feature], _ index: Index?, _ infos: [String: Info]) -> [VectorTile.Feature] {
        guard let index = index, !index.isEmpty, !infos.isEmpty else { return features }
        return features.map { f in
            if f.layer != "streets" || (f.properties["kind"] as? String) != "track" { return f }
            let own = (f.properties["name"] as? String) ?? ""
            guard let longest = f.paths.maxByOrNull({ $0.count }), let (line, named) = walkFor(longest, own, index, infos), let info = infos[line.guid] else { return f }
            var props = f.properties
            props[WALK_ID] = info.guid
            if named { props[WALK] = info.name; if own.isBlank { props["name"] = info.name } }
            return VectorTile.Feature(layer: f.layer, id: f.id, type: f.type, properties: props, paths: f.paths)
        }
    }
}
