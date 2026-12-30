import Foundation

/// A DOC walk followed the way DOC's description tells it: the map's tracks and the
/// places the description names, in the order it names them, followed over the map's
/// tracks from the walk's start. Used only when within [WalkOptions.MATCH] of DOC's
/// length and covering [COVERED] of DOC's line. (WalkDirections.kt)
enum WalkDirections {
    static let COVERED = 0.8
    static let NEAR_METERS = 400.0
    static let LOOSE = 0.5
    static let LONGER = 1.6
    static let DETOUR = 3.0
    private static let HOURS = JRegex("([0-9]+(?:\\.[0-9]+)?)\\s*(?:[-–]|to)?\\s*(?:([0-9]+(?:\\.[0-9]+)?)\\s*)?(h|hr|hrs|hour|hours|min|mins|minutes)\\b", ignoreCase: true)
    /// [pieces]: the map's named tracks it follows.
    final class Result {
        let line: [Coordinate], waypoints: [String], loop: Bool, pieces: [WalkOptions.Named]
        init(_ line: [Coordinate], _ waypoints: [String], _ loop: Bool, _ pieces: [WalkOptions.Named] = []) { self.line = line; self.waypoints = waypoints; self.loop = loop; self.pieces = pieces }
    }
    /// Why the last [route] was not used (surveys).
    private(set) static var notes = ""
    private static let SKIP_SENTENCE = JRegex("\\b(side ?trips?|alternatively|alternative|optional|options?|can also|for a (?:longer|shorter)|if you (?:have|want|wish|prefer|are|would)|you (?:can|could|may|might)|extend (?:your|the)|detour|extension|instead)\\b", ignoreCase: true)
    private static let SKIP_HEADING = JRegex("\\b(side ?trips?|options?|alternative|extension|continue on|mountain bik|biking|other (?:walks|tracks)|nearby|history|wildlife|nature|plants|birds)\\b", ignoreCase: true)
    private static let OUT_AND_BACK = JRegex("\\b(return (?:the same way|via the same|by the same|along the same|back the same)|retrace|same way back|back the way you came)\\b", ignoreCase: true)
    private static let LOOP = JRegex("\\b(loop|circuit|round trip)\\b", ignoreCase: true)
    private static let SEEN = JRegex("\\b(views?|view of|overlook(?:s|ing)?|looking|towards?|across to|see|seen|glimpses?|vistas?|panorama|named after|beyond|behind)\\W+(?:\\w+\\W+){0,4}$", ignoreCase: true)
    private static let KINDS: Set<String> = ["hut", "camp", "lake", "peak", "pass", "waterfall", "coast", "place", "walk"]
    private static let sentenceSplit = JRegex("(?<=[.!?])\\s+")
    private static let WALKED = JRegex("\\b(follow|follows|following|continue|continues|continuing|take|takes|taking|join|joins|joining|along|via|onto|on to|back on|up|down|walk|walking|climb|climbs|on)\\W+(?:\\w+\\W+){0,3}$", ignoreCase: true)
    private static let RETURN = JRegex("\\breturn\\b", ignoreCase: true)

    /// The sentences DOC's description gives as the way to walk it, in order.
    static func sentences(_ sections: [DocPages.Section]) -> [String] {
        guard let d = sections.first(where: { $0.title.range(of: "description", options: .caseInsensitive) != nil }) else { return [] }
        var out: [String] = [], skip = false
        for b in DocPages.words(d.blocks) {
            if case .heading(let t) = b { skip = SKIP_HEADING.containsMatchIn(t); continue }
            if skip { continue }
            for s in sentenceSplit.split(b.text) where !s.isBlank && !SKIP_SENTENCE.containsMatchIn(s) { out.append(s) }
        }
        return out
    }
    /// Names (map tracks and places) in [sentences], in the order mentioned: the longest
    /// name at each place in the text; things seen are left out.
    static func mentions(_ sentences: [String], _ names: [String], _ tracks: Set<String> = [], _ blocked: [String] = []) -> [String] {
        // associateBy: the first key's place, the last name with it.
        var keyOrder: [String] = [], byKey: [String: String] = [:]
        for n in names where !n.isBlank { let k = PlaceSearch.normalize(n); if byKey[k] == nil { keyOrder.append(k) }; byKey[k] = n }
        let keys = keyOrder.filter { $0.utf16.count >= 4 }.map { ($0, byKey[$0]!) }
        let blocks = blocked.map { PlaceSearch.normalize($0) }.filter { $0.utf16.count >= 4 }
        var out: [String] = []
        for s in sentences {
            let text = " " + PlaceSearch.normalize(s) + " "
            let u = Array(text.utf16)
            func indexes(_ k: String) -> [Int] {
                let needle = Array((" " + k + " ").utf16)
                var found: [Int] = []
                if needle.count > u.count { return found }
                for i in 0...(u.count - needle.count) where u[i] == needle[0] && Array(u[i..<(i + needle.count)]) == needle { found.append(i) }
                return found
            }
            var found: [(Int, Int, String?)] = []
            for (k, n) in keys { for i in indexes(k) { found.append((i, i + k.utf16.count + 1, n)) } }
            for k in blocks { for i in indexes(k) { found.append((i, i + k.utf16.count + 1, nil)) } }
            var end = -1
            let sorted = found.enumerated().sorted { x, y in
                if x.element.0 != y.element.0 { return x.element.0 < y.element.0 }
                let lx = x.element.1 - x.element.0, ly = y.element.1 - y.element.0
                if lx != ly { return lx > ly }
                return x.offset < y.offset
            }.map { $0.element }
            for (a, b, n) in sorted {
                if a < end { continue }
                end = b
                guard let name = n else { continue }
                let before = String(decoding: u[0..<(a + 1)], as: UTF16.self)
                if SEEN.containsMatchIn(before) { continue }
                if tracks.contains(name) && !WALKED.containsMatchIn(before) { continue }
                if !out.contains(name) { out.append(name) }
            }
        }
        return out
    }
    /// The walk as DOC's [sections] describe it over the map's tracks in [area].
    static func route(_ sections: [DocPages.Section], _ walk: String, _ distance: String, _ time: String, _ doc: [[Coordinate]], _ area: WalkOptions.Area, _ places: [(String, String, Coordinate)], _ current: [Coordinate] = []) -> Result? {
        notes = ""
        let target = WalkRoutes.stated(distance)
        if doc.isEmpty || area.tracks.isEmpty { return fail("no line or map") }
        if DocWalks.collection(walk) { return fail("several tracks") }
        let text = sentences(sections)
        if text.isEmpty { return fail("no description") }
        let all = text.joined(separator: " ")
        let loop = LOOP.containsMatchIn(distance) || (LOOP.containsMatchIn(walk) && !OUT_AND_BACK.containsMatchIn(all))
        let net = WalkOptions.Network(area.tracks)
        if net.points.count < 2 { return fail("no map") }
        var trackNames: [String] = []
        for t in area.tracks where !t.0.isBlank && !DocWalks.sameName(t.0, walk) && !trackNames.contains(t.0) { trackNames.append(t.0) }
        let trackSet = Set(trackNames)
        let walkKey = PlaceSearch.normalize(walk)
        // HashMap<String, Coordinate> with putIfAbsent: Java's iteration order below.
        var points: [String: Coordinate] = [:], pointOrder: [String] = []
        func put(_ n: String, _ c: Coordinate) { if points[n] == nil { points[n] = c; pointOrder.append(n) } }
        for (kind, n, c) in places where KINDS.contains(kind) && !(kind == "walk" && DocWalks.sameName(n, walk)) { put(n, c) }
        for (n, c) in area.peaks { put(n, c) }
        var candidates = trackNames
        for k in javaHashOrder(pointOrder, hash: javaHash) where PlaceSearch.normalize(k) != walkKey && !candidates.contains(k) { candidates.append(k) }
        let named = mentions(text, candidates, trackSet, [walk])
        var trackNodes: [String: [Int]] = [:]
        func nodesOf(_ n: String) -> [Int] {
            if let c = trackNodes[n] { return c }
            let ids = Set(area.tracks.enumerated().filter { $0.element.0 == n }.map { $0.offset })
            let r = net.points.indices.filter { v in net.edges[v].contains { ids.contains($0.third) } }
            trackNodes[n] = r
            return r
        }
        var ends: [Int] = []
        for c in doc.filter({ $0.count >= 2 }).flatMap({ [$0.first!, $0.last!] }) { if let n = net.nearest(c, 150.0), !ends.contains(n) { ends.append(n) } }
        if ends.isEmpty { return fail("DOC's line is off the map's tracks") }
        let reach = net.from(ends[0]).0
        func joined(_ v: Int) -> Bool { reach[v] < WalkOptions.INFINITE }
        var targets: [(String, [Int])] = []
        for n in named {
            if trackSet.contains(n) {
                let nodes = nodesOf(n).filter(joined)
                if !nodes.isEmpty { targets.append((n, nodes)) }
            } else if let c = points[n] {
                if let v = net.points.indices.filter(joined).minByOrNull({ DocTracks.meters(net.points[$0], c) }), DocTracks.meters(net.points[v], c) <= NEAR_METERS { targets.append((n, [v])) }
            }
        }
        if targets.isEmpty && !loop { return fail("names nothing on the map (\(named))") }
        func road(_ v: Int) -> Double { area.roads.map { DocTracks.distanceTo($0.1, net.points[v]) }.min() ?? WalkOptions.INFINITE }
        let first = targets.first?.1
        func firstD(_ e: Int) -> Double { first.map { f in f.map { DocTracks.meters(net.points[$0], net.points[e]) }.min()! } ?? 0.0 }
        var start = ends[0]
        for e in ends.dropFirst() {
            let a = (min(road(e), 1000.0), firstD(e)), b = (min(road(start), 1000.0), firstD(start))
            if a.0 < b.0 || (a.0 == b.0 && a.1 < b.1) { start = e }
        }
        var walked = Set<Int64>(), path = [start], at = start, detour = ""
        func go(_ to: [Int], _ again: Double) -> Bool {
            let (dist, prev) = net.from(at, [], walked, again)
            guard let v = to.minByOrNull({ dist[$0] }), dist[v] < WalkOptions.INFINITE else { return false }
            let p = net.path(prev, v)
            let m = DocTracks.length(p.map { net.points[$0] }), direct = DocTracks.meters(net.points[at], net.points[v])
            if m > DETOUR * direct + 1500 { detour = "\(jroundInt(m)) m for \(jroundInt(direct)) m" }
            if p.count >= 2 { for i in 1..<p.count { walked.insert(net.step(p[i - 1], p[i])) } }
            path += p.dropFirst(); at = v
            return true
        }
        let again = OUT_AND_BACK.containsMatchIn(all) ? 1.0 : 4.0
        var reached: [String] = []
        for (n, to) in targets { if to.contains(at) { reached.append(n); continue }; if go(to, again) { reached.append(n) } }
        if !detour.isEmpty { return fail("a long way round: \(detour) (\(reached))") }
        if loop { if at != start && !go([start], again) { return fail("cannot close the loop") } }
        else {
            let far = ends.filter { $0 != start }.maxByOrNull { DocTracks.meters(net.points[$0], net.points[start]) }
            if let f = far, !path.contains(where: { DocTracks.meters(net.points[$0], net.points[f]) < 50 }) { _ = go([f], again) }
        }
        if loop && !detour.isEmpty { return fail("a long way round: \(detour)") }
        let line = path.map { net.points[$0] }
        if line.count < 2 { return fail("no route") }
        let m = DocTracks.length(line), cover = WalkOptions.covered(doc, line)
        if cover < COVERED { return fail("covers \(jroundInt(cover * 100))% of DOC's line (\(reached))") }
        let h = HOURS.find(time)
        let back = RETURN.containsMatchIn(time) && !LOOP.containsMatchIn(time) ? 2.0 : 1.0
        let minutes = (h?[3] ?? "").lowercased().hasPrefix("m")
        let low = h?[1].flatMap { Double($0) }.map { (minutes ? $0 / 60 : $0) / back }
        let high = (h?[2].flatMap { Double($0) } ?? h?[1].flatMap { Double($0) }).map { (minutes ? $0 / 60 : $0) / back }
        if let lo = low, let hi = high, m < lo * 750 || m > hi * 6000 { return fail("\(jroundInt(m)) m in \(time) (\(reached))") }
        if let t = target, abs(m - t) > LOOSE * t { return fail("\(jroundInt(m)) m, DOC \(jroundInt(t)) m (\(reached))") }
        let agrees = target.map { abs(m - $0) <= WalkOptions.MATCH * $0 } ?? false
        let docM = doc.sumOf { DocTracks.length($0) }, share = WalkOptions.onLine(line, doc)
        if !agrees && m > LONGER * docM { return fail("\(jroundInt(m)) m for DOC's \(jroundInt(docM)) m line (\(reached))") }
        if !agrees && share < WalkOptions.ON_LINE { return fail("\(jroundInt(share * 100))% on DOC's line (\(reached))") }
        if let t = target, current.count >= 2 { let before = abs(DocTracks.length(current) - t); if abs(m - t) > before + 0.1 * t { return fail("further from DOC's length than before (\(reached))") } }
        if target == nil && h == nil { return fail("no length or time to check") }
        return Result(WalkOptions.turn(line, loop ? DocPages.clockwise(sections) : nil), reached, loop, net.trackNames(path))
    }
    private static func fail(_ why: String) -> Result? { notes += why; return nil }
}
