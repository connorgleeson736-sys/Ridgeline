import Foundation

/// Department of Conservation track details, queried live from DOC's open
/// ArcGIS services (CC BY 4.0) when a track name is tapped: the walk (summary,
/// difficulty, time, photo, page), the track asset (status, type, dogs), the
/// walk's own line for the elevation profile, and huts beside the track. (DocTracks.kt)
enum DocTracks {
    static let ORG = "https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/"
    private static let WALKS = "DOC_Walking_Experiences"
    private static let LINES = "DOC_WebsiteWalkingandTrampingLns_DTO"
    private static let TRACKS = "DOC_Tracks_Open_Data"
    private static let HUTS = "DOC_Huts_Open_Data"
    private static let HUT_PAGES = "DOC_Huts"
    /// Walks and tracks with the tapped name are searched this far (degrees).
    private static let SEARCH = 0.35
    /// Huts this close to the track are listed.
    static let HUT_METERS = 350.0
    static func isUrl(_ url: String) -> Bool { url.hasPrefix(ORG) }

    final class Walk {
        let name: String, introduction: String, difficulty: String, time: String, thumbnail: String, page: String, point: Coordinate?
        init(_ name: String, _ introduction: String, _ difficulty: String, _ time: String, _ thumbnail: String, _ page: String, _ point: Coordinate?) {
            self.name = name; self.introduction = introduction; self.difficulty = difficulty; self.time = time; self.thumbnail = thumbnail; self.page = page; self.point = point
        }
        /// DOC's page link carries the walk's id, which keys its line.
        var guid: String? { DocTracks.guidOf(page) }
    }
    final class Track {
        let name: String, status: String, category: String, dogs: String, type: String, meters: Double, paths: [[Coordinate]], duration: String
        init(_ name: String, _ status: String, _ category: String, _ dogs: String, _ type: String, _ meters: Double, _ paths: [[Coordinate]], _ duration: String = "") {
            self.name = name; self.status = status; self.category = category; self.dogs = dogs; self.type = type; self.meters = meters; self.paths = paths; self.duration = duration
        }
        var closed: Bool { !status.isBlank && status.uppercased() != "OPEN" }
    }
    final class Hut {
        let name: String, category: String, bunks: String, facilities: String, point: Coordinate
        var page = "", bookable = false
        init(_ name: String, _ category: String, _ bunks: String, _ facilities: String, _ point: Coordinate) {
            self.name = name; self.category = category; self.bunks = bunks; self.facilities = facilities; self.point = point
        }
    }
    /// A hut beside the track, [along] metres from its start.
    final class Stop { let hut: Hut; let along: Double; init(_ hut: Hut, _ along: Double) { self.hut = hut; self.along = along } }

    private static func enc(_ s: String) -> String { javaUrlEncode(s).replacingOccurrences(of: "+", with: "%20") }
    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
    private static func f(_ v: Double) -> String { javaFixed(v, 6) }
    private static func query(_ service: String, _ whereClause: String, _ fields: String, _ geometry: Bool, _ extra: String = "") -> String {
        ORG + service + "/FeatureServer/0/query?where=" + enc(whereClause) + "&outFields=" + enc(fields) + "&returnGeometry=\(geometry)&outSR=4326\(extra)&f=json"
    }
    private static func near(_ lon: Double, _ lat: Double, _ r: Double) -> String {
        "&geometry=\(f(lon - r)),\(f(lat - r)),\(f(lon + r)),\(f(lat + r))&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects"
    }
    private static let spaces = JRegex("\\s+"), mt = JRegex("\\bMt\\.?(?= )"), mount = JRegex("\\bMount(?= )")
    /// The map's name and DOC's spellings of it: case, and "Mt"/"Mount" (the
    /// map's "Mt Iron Track" is DOC's "Mount Iron Track").
    static func names(_ name: String) -> [String] {
        let n = spaces.replace(name.ktrim, " ")
        var out: [String] = []
        func add(_ s: String) { if !out.contains(s) { out.append(s) } }
        add(n)
        add(mt.replace(n, "Mount")); add(mount.replace(n, "Mt"))
        // DOC groups a valley's tracks as one walk: "Wilkin Valley Track" is DOC's "Wilkin Valley tracks".
        for v in out where v.lowercased().hasSuffix(" track") { add(v + "s") }
        return out
    }
    private static func anyOf(_ field: String, _ name: String) -> String {
        "UPPER(\(field)) IN (\(names(name).map { quote($0.uppercased()) }.joined(separator: ",")))"
    }
    static func walkUrl(_ name: String, _ lon: Double, _ lat: Double) -> String {
        query(WALKS, anyOf("name", name), "name,introduction,difficulty,completionTime,introductionThumbnail,walkingAndTrampingWebPage", true, near(lon, lat, SEARCH))
    }
    static func trackUrl(_ name: String, _ lon: Double, _ lat: Double) -> String {
        query(TRACKS, anyOf("TechObjectName", name), "*", true, near(lon, lat, SEARCH) + "&maxAllowableOffset=0.0001")
    }
    /// DOC's walk lines crossing [b] (generalised to ~10 m), to find the walk a
    /// track belongs to whatever either is called.
    static func linesNearUrl(_ b: [Double]) -> String {
        query(LINES, "1=1", "EPISERVERGUID,Shape__Length", true, "&geometry=\(f(b[0])),\(f(b[1])),\(f(b[2])),\(f(b[3]))&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects&maxAllowableOffset=0.0001")
    }
    /// The walk whose DOC page link carries [guid].
    static func walkByGuidUrl(_ guid: String) -> String {
        query(WALKS, "walkingAndTrampingWebPage LIKE \(quote("%" + guid.replacingOccurrences(of: "-", with: "").lowercased() + "%"))", "name,introduction,difficulty,completionTime,introductionThumbnail,walkingAndTrampingWebPage", true)
    }
    static func lineUrl(_ guid: String) -> String { query(LINES, "EPISERVERGUID=\(quote(guid))", "EPISERVERGUID", true, "&maxAllowableOffset=0.00002") }
    static func hutsUrl(_ b: [Double]) -> String {
        query(HUTS, "1=1", "*", true, "&geometry=\(f(b[0])),\(f(b[1])),\(f(b[2])),\(f(b[3]))&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects")
    }
    static func hutPagesUrl(_ b: [Double]) -> String {
        query(HUT_PAGES, "1=1", "name,bookable,staticLink", true, "&geometry=\(f(b[0])),\(f(b[1])),\(f(b[2])),\(f(b[3]))&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects")
    }

    // Hut cards: DOC's hut assets (category, bunks, walk from the road end;
    // DOC_Huts_DTO) and hut pages (place, bookings, facilities, photo, page;
    // DOC_Huts), both CC BY 4.0, searched about 1 km around the tapped hut.
    private static let HUT_ASSETS = "DOC_Huts_DTO"
    /// Around a hut, from a grid point (0.01°) a little wider: the same request for the
    /// same hut whether it was tapped on the map or chosen from a list.
    private static func nearHut(_ lon: Double, _ lat: Double, _ r: Double) -> String {
        near(Double(jround(lon * 100)) / 100.0, Double(jround(lat * 100)) / 100.0, r + 0.005)
    }
    static func hutAssetsUrl(_ lon: Double, _ lat: Double) -> String {
        query(HUT_ASSETS, "1=1", "TechObjectName,SubObjectType,CharName1,CharValue1,CharName2,CharValue2,CharName3,CharValue3,CharName4,CharValue4,CharName5,CharValue5,CharName6,CharValue6,CharName7,CharValue7,CharName8,CharValue8", true, nearHut(lon, lat, 0.012))
    }
    static func hutPagesNearUrl(_ lon: Double, _ lat: Double) -> String {
        query(HUT_PAGES, "1=1", "name,place,bookable,facilities,introductionThumbnail,staticLink", true, nearHut(lon, lat, 0.012))
    }
    final class HutAsset {
        let name: String, category: String, bunks: String, roadEnd: String, facilities: String, status: String, point: Coordinate
        init(_ name: String, _ category: String, _ bunks: String, _ roadEnd: String, _ facilities: String, _ status: String, _ point: Coordinate) {
            self.name = name; self.category = category; self.bunks = bunks; self.roadEnd = roadEnd; self.facilities = facilities; self.status = status; self.point = point
        }
        var closed: Bool { !status.isBlank && status.uppercased() != "OPEN" }
    }
    final class HutPage {
        let name: String, place: String, bookable: Bool, facilities: [String], thumbnail: String, page: String, point: Coordinate
        init(_ name: String, _ place: String, _ bookable: Bool, _ facilities: [String], _ thumbnail: String, _ page: String, _ point: Coordinate) {
            self.name = name; self.place = place; self.bookable = bookable; self.facilities = facilities; self.thumbnail = thumbnail; self.page = page; self.point = point
        }
    }
    static func parseHutAssets(_ json: String) -> [HutAsset] {
        features(json).compactMap { f in
            guard let a = try? f.getJSONObject("attributes") else { return nil }
            let c = characteristics(a)
            guard let p = point(f.optJSONObject("geometry")) else { return nil }
            if c["PUBLIC_USE"]?.uppercased() == "NO" { return nil }
            let sub = text(a, "SubObjectType")
            return HutAsset(text(a, "TechObjectName"), c["WEB_CATEGORY_HUT"] ?? (sub.hasSuffix(" Hut") ? String(sub.dropLast(4)) : sub), c["WEB_HUT_BUNKS"] ?? "", c["WEB_WALK_ROADEND"] ?? "", c["WEB_FACILITIES_HUT"] ?? "", c["USER_STATUS"] ?? "", p)
        }
    }
    private static let facilitySplit = JRegex(",\\s+(?=[A-Z])")
    static func parseHutPages(_ json: String) -> [HutPage] {
        var seen = Set<String>(), out: [HutPage] = []
        for f in features(json) {
            guard let a = try? f.getJSONObject("attributes"), let p = point(f.optJSONObject("geometry")) else { continue }
            // "Heating, Water from tap - not treated, boil before use, Toilets": items start with a capital.
            let facilities = facilitySplit.split(text(a, "facilities")).map { $0.ktrim }.filter { !$0.isEmpty }
            let page = HutPage(text(a, "name"), text(a, "place"), text(a, "bookable").uppercased() == "YES", facilities, text(a, "introductionThumbnail"), text(a, "staticLink"), p)
            if seen.insert(page.page.ifEmpty(page.name)).inserted { out.append(page) }
        }
        return out
    }
    private static let bivWords = JRegex("\\b(bivouac|bivvy|biv)\\b"), hutWord = JRegex("\\bhut\\b"), nonAlnum = JRegex("[^a-z0-9]+")
    /// "Siberia Hut", "Siberia hut " and "Siberia" are one hut; "Biv", "Bivvy" and "Bivouac" are one word.
    static func hutKey(_ name: String) -> String {
        nonAlnum.replace(hutWord.replace(bivWords.replace(name.lowercased(), "biv"), ""), " ").ktrim
    }
    /// The record for the map's hut [name] at [at]: same name nearest, else the
    /// nearest within [within] metres (the map and DOC sometimes differ).
    static func matchHut<T>(_ items: [T], _ name: String, _ at: Coordinate, _ nameOf: (T) -> String, _ pointOf: (T) -> Coordinate, _ within: Double = 250.0) -> T? {
        let key = hutKey(name)
        return items.filter { hutKey(nameOf($0)) == key && meters(pointOf($0), at) < 3000 }.minByOrNull { meters(pointOf($0), at) }
            ?? items.filter { meters(pointOf($0), at) < within }.minByOrNull { meters(pointOf($0), at) }
    }
    private static let link = JRegex("/link/([0-9a-fA-F]{32})\\.")
    /// "https://www.doc.govt.nz/link/c073dc44e9aa4c369b8a75cb8365f047.aspx" →
    /// "c073dc44-e9aa-4c36-9b8a-75cb8365f047".
    static func guidOf(_ page: String) -> String? {
        guard let g = link.find(page), let h = g[1]?.lowercased() else { return nil }
        let c = Array(h)
        return String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-" + String(c[16..<20]) + "-" + String(c[20...])
    }
    private static func features(_ json: String) -> [JSONObject] {
        guard let root = try? JSONObject(json), let list = root.optJSONArray("features") else { return [] }
        return (0..<list.length()).compactMap { try? list.getJSONObject($0) }
    }
    private static func text(_ o: JSONObject, _ key: String) -> String { o.isNull(key) ? "" : o.optString(key).ktrim }
    /// Pairs of CharNameN/CharValueN as a map.
    private static func characteristics(_ a: JSONObject) -> [String: String] {
        var out: [String: String] = [:]
        for key in a.keys() where key.hasPrefix("CharName") {
            let name = text(a, key), value = text(a, "CharValue" + key.dropFirst("CharName".count))
            if !name.isEmpty && !value.isEmpty { out[name] = value }
        }
        return out
    }
    private static func paths(_ g: JSONObject?) -> [[Coordinate]] {
        guard let paths = g?.optJSONArray("paths") else { return [] }
        var out: [[Coordinate]] = []
        for i in 0..<paths.length() {
            guard let p = paths.optJSONArray(i) else { continue }
            var line: [Coordinate] = []
            for k in 0..<p.length() {
                guard let c = p.optJSONArray(k), let q = Coordinate.valid(c.optDouble(0), c.optDouble(1)) else { continue }
                line.append(q)
            }
            if line.count >= 2 { out.append(line) }
        }
        return out
    }
    private static func point(_ g: JSONObject?) -> Coordinate? {
        guard let g = g, g.has("x"), g.has("y") else { return nil }
        let x = g.optDouble("x"), y = g.optDouble("y")
        return x.isFinite && y.isFinite ? Coordinate.valid(x, y) : nil
    }
    static func parseWalks(_ json: String) -> [Walk] {
        features(json).compactMap { f in
            guard let a = try? f.getJSONObject("attributes") else { return nil }
            return Walk(text(a, "name"), text(a, "introduction"), text(a, "difficulty"), text(a, "completionTime"), text(a, "introductionThumbnail"), text(a, "walkingAndTrampingWebPage"), point(f.optJSONObject("geometry")))
        }
    }
    static func parseTracks(_ json: String) -> [Track] {
        features(json).compactMap { f in
            guard let a = try? f.getJSONObject("attributes") else { return nil }
            let c = characteristics(a)
            let len = a.optDouble("Shape__Length", 0.0)
            return Track(text(a, "TechObjectName"), c["USER_STATUS"] ?? "", c["WEB_CATEGORY_TRACK"] ?? "", c["WEB_DOGS_ALLOWED"] ?? "", c["WEB_TRACK_TYPE"] ?? "", len.isFinite ? len : 0, paths(f.optJSONObject("geometry")), c["WEB_WALKING_DURATION"] ?? "")
        }
    }
    final class WalkLine {
        let guid: String, meters: Double, paths: [[Coordinate]]
        init(_ guid: String, _ meters: Double, _ paths: [[Coordinate]]) { self.guid = guid; self.meters = meters; self.paths = paths }
    }
    static func parseWalkLines(_ json: String) -> [WalkLine] {
        features(json).compactMap { f in
            guard let a = try? f.getJSONObject("attributes") else { return nil }
            let guid = text(a, "EPISERVERGUID").lowercased()
            if guid.isEmpty { return nil }
            let len = a.optDouble("Shape__Length", 0.0)
            return WalkLine(guid, len.isFinite ? len : 0, paths(f.optJSONObject("geometry")))
        }
    }
    /// The DOC walk line that runs along [track]: the one within [near] metres
    /// of the largest share of it (sampled every ~50 m). A walk must cover half
    /// the track or 1 km of it; between near-equal shares the shorter, more
    /// specific walk wins (a side trip rather than a whole valley's tracks).
    static func alongTrack(_ lines: [WalkLine], _ track: [Coordinate], _ near: Double = 120.0) -> WalkLine? {
        let samples = resample(track, 50.0, 400)
        if samples.count < 2 { return nil }
        let step = length(track) / Double(samples.count - 1)
        var best: WalkLine?, bestShare = 0.0
        for l in lines {
            let segs = l.paths.filter { $0.count >= 2 }
            if segs.isEmpty { continue }
            let box = bounds(segs.flatMap { $0 }, near)!
            var covered = 0
            for p in samples {
                if p.longitude < box[0] || p.longitude > box[2] || p.latitude < box[1] || p.latitude > box[3] { continue }
                if segs.contains(where: { s in (1..<s.count).contains { segment(p, s[$0 - 1], s[$0]).0 <= near } }) { covered += 1 }
            }
            let share = Double(covered) / Double(samples.count)
            if share < 0.5 && Double(covered) * step < 1000 { continue }
            if best == nil || share > bestShare + 0.05 || (share > bestShare - 0.05 && l.meters < best!.meters) { if share > bestShare { bestShare = share }; best = l }
        }
        return best
    }
    /// Points every [spacing] metres along [line] (at most [limit]).
    static func resample(_ line: [Coordinate], _ spacing: Double, _ limit: Int) -> [Coordinate] {
        if line.count < 2 { return line }
        let total = length(line), step = max(spacing, total / Double(limit - 1))
        var out: [Coordinate] = [], next = 0.0, walked = 0.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], len = meters(a, b)
            while next <= walked + len && len > 0 {
                let t = (next - walked) / len
                out.append(Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t)); next += step
            }
            walked += len
        }
        if out.isEmpty || out.last! != line.last! { out.append(line.last!) }
        return out
    }
    static func parseLines(_ json: String) -> [[Coordinate]] { features(json).flatMap { paths($0.optJSONObject("geometry")) } }
    static func parseHuts(_ json: String) -> [Hut] {
        features(json).compactMap { f in
            guard let a = try? f.getJSONObject("attributes") else { return nil }
            let c = characteristics(a)
            guard let p = point(f.optJSONObject("geometry")) else { return nil }
            if let s = c["USER_STATUS"], s.uppercased() != "OPEN" { return nil }
            if c["PUBLIC_USE"]?.uppercased() == "NO" { return nil }
            return Hut(text(a, "TechObjectName"), text(a, "SubObjectType"), c["WEB_HUT_BUNKS"] ?? "", c["WEB_FACILITIES_HUT"] ?? "", p)
        }
    }
    /// DOC's hut pages (name, bookable, link), joined to [huts] by name.
    static func joinHutPages(_ huts: [Hut], _ json: String) {
        var pages: [String: JSONObject] = [:]
        for f in features(json) { if let a = try? f.getJSONObject("attributes") { pages[text(a, "name").lowercased()] = a } }
        for h in huts { guard let a = pages[h.name.lowercased()] else { continue }; h.page = text(a, "staticLink"); h.bookable = text(a, "bookable").uppercased() == "YES" }
    }

    /// The walk named as on the map nearest the tap.
    static func nearestWalk(_ walks: [Walk], _ at: Coordinate) -> Walk? { walks.minByOrNull { w in w.point.map { meters($0, at) } ?? Double.greatestFiniteMagnitude } }
    /// Joins pieces into one line through the piece nearest [at]: each step
    /// adds the piece whose end is closest to either end of the line (within
    /// [gap] metres), reversed as needed. Side branches stay out.
    static func chain(_ pieces: [[Coordinate]], _ at: Coordinate, _ gap: Double = 150.0) -> [Coordinate] {
        var left = pieces.filter { $0.count >= 2 }
        if left.isEmpty { return [] }
        let first = left.minByOrNull { distanceTo($0, at) }!
        left.remove(at: left.firstIndex(of: first)!)
        var line = first
        while !left.isEmpty {
            var best: Int?, bestD = gap, atEnd = true, reverse = false
            for (pi, p) in left.enumerated() {
                for (end, head) in [(true, p.first!), (true, p.last!), (false, p.first!), (false, p.last!)] {
                    let d = meters(end ? line.last! : line.first!, head)
                    if d < bestD { bestD = d; best = pi; atEnd = end; reverse = end ? head == p.last! : head == p.first! }
                }
            }
            guard let bi = best else { break }
            let p = left.remove(at: bi)
            let piece = reverse ? Array(p.reversed()) : p
            if atEnd { line.append(contentsOf: piece.dropFirst()) } else { line.insert(contentsOf: piece.dropLast(), at: 0) }
        }
        return line
    }
    /// Huts within [limit] metres of [line], in order along it. [pieces]: the walk's
    /// other lines (side trips): a hut near one of them is listed too, where its side
    /// trip leaves [line].
    static func stops(_ huts: [Hut], _ line: [Coordinate], _ limit: Double = HUT_METERS, _ pieces: [[Coordinate]] = []) -> [Stop] {
        if line.count < 2 { return [] }
        var out: [Stop] = [], seen = Set<String>()
        for h in huts {
            var best = Double.greatestFiniteMagnitude, along = 0.0, walked = 0.0
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i]; let (d, t) = segment(h.point, a, b); let len = meters(a, b)
                if d < best { best = d; along = walked + len * t }
                walked += len
            }
            let near = best <= limit || pieces.contains { $0.count >= 2 && distanceTo($0, h.point) <= limit }
            if near && seen.insert(h.name.lowercased()).inserted { out.append(Stop(h, along)) }
        }
        return out.sortedBy { $0.along }
    }
    private static let codePrefix = JRegex("^T\\d+\\s*:\\s*")
    private static let notes = JRegex("\\s*\\((?![^)]*\\b(?:historic|old|19\\d\\d)\\b)[^)]*\\)", ignoreCase: true)
    private static let assetNumber = JRegex("\\s*\\(\\d{6}\\)\\s*\\d{4}$"), year = JRegex("\\s+(?:-\\s*)?(?:19|20)\\d{2}$"), pm = JRegex("\\s+\\d+P[MO]$")
    /// A hut's name without the codes in DOC's asset data ("T3: South Ohau Hut",
    /// "Mintaro Hut (2021)", "Top Crooked Hut 3PM", "Iron Gate Hut - 2019",
    /// "Field Hut (H)", "Pinnacles Hut (Mt Somers Track)"); "(Historic)",
    /// "(Old 1958)" are kept: another hut.
    static func hutName(_ name: String) -> String {
        var s = name.ktrim
        s = codePrefix.replace(s, "")
        s = notes.replace(s, "")
        s = assetNumber.replace(s, "")
        s = year.replace(s, "")
        s = pm.replace(s, "")
        return s.ktrim.ifEmpty(name)
    }
    private static func hutWords(_ name: String) -> String { " " + bivWords.replace(PlaceSearch.normalize(hutName(name)), "biv") + " " }
    /// The [stops] DOC's page names in full ([page]: its text). All of them when the page names none.
    static func named(_ stops: [Stop], _ page: String) -> [Stop] {
        if page.isBlank { return stops }
        let text = hutWords(page)
        let named = stops.filter { text.contains(hutWords($0.hut.name)) }
        return named.isEmpty ? stops : named
    }
    /// Only the [stops] DOC's page names ([page]: its text); none when it names none.
    static func namedOnly(_ stops: [Stop], _ page: String) -> [Stop] {
        if page.isBlank { return [] }
        let text = hutWords(page)
        return stops.filter { text.contains(hutWords($0.hut.name)) }
    }
    /// Longitude/latitude bounds of [line] grown by [meters].
    static func bounds(_ line: [Coordinate], _ meters: Double = HUT_METERS) -> [Double]? {
        if line.isEmpty { return nil }
        let lat = line.sumOf { $0.latitude } / Double(line.count), dy = meters / 111_320.0, dx = dy / max(0.2, cos(lat.radians))
        var w = Double.infinity, s = Double.infinity, e = -Double.infinity, n = -Double.infinity
        for c in line { w = min(w, c.longitude); s = min(s, c.latitude); e = max(e, c.longitude); n = max(n, c.latitude) }
        return [w - dx, s - dy, e + dx, n + dy]
    }
    /// Distance along [line] of its point nearest [p], looking only from
    /// [after] metres on (keeps a loop's later legs after its earlier ones).
    static func along(_ line: [Coordinate], _ p: Coordinate, _ after: Double = 0.0) -> Double {
        var best = Double.greatestFiniteMagnitude, at = after, walked = 0.0
        if line.count < 2 { return at }
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], len = meters(a, b)
            if walked + len >= after { let (d, t) = segment(p, a, b); let pos = max(after, walked + len * t); if d < best { best = d; at = pos } }
            walked += len
        }
        return at
    }
    /// The point [d] metres along [line].
    static func pointAt(_ line: [Coordinate], _ d: Double) -> Coordinate {
        var walked = 0.0
        if line.count >= 2 {
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i], len = meters(a, b)
                if walked + len >= d && len > 0 { let t = ((d - walked) / len).coerceIn(0.0, 1.0); return Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t) }
                walked += len
            }
        }
        return line.last ?? Coordinate(0.0, 0.0)
    }
    /// [line] from [from] to [to] metres along it.
    static func slice(_ line: [Coordinate], _ from: Double, _ to: Double) -> [Coordinate] {
        if line.count < 2 || to <= from { return [] }
        var out = [pointAt(line, from)], walked = 0.0
        for i in 1..<line.count { walked += meters(line[i - 1], line[i]); if walked > from && walked < to { out.append(line[i]) } }
        out.append(pointAt(line, to))
        return out
    }
    /// Where map tracks with their own names lie along [line]: name to merged
    /// spans (metres), when the line is made of more than one named track.
    static func namedSpans(_ pieces: [(String, [Coordinate])], _ line: [Coordinate]) -> [(String, [(Double, Double)])] {
        let total = length(line)
        if total <= 0 { return [] }
        var raw: [String: [(Double, Double)]] = [:], order: [String] = []
        for (name, p) in pieces {
            if name.isBlank || p.count < 2 { continue }
            let a = along(line, p.first!), b = along(line, p.last!), m = along(line, p[p.count / 2])
            let lo = min(a, b, m), hi = max(a, b, m)
            if hi - lo < 20 { continue }
            if raw[name] == nil { order.append(name) }
            raw[name, default: []].append((lo, hi))
        }
        // In first-seen order (Kotlin's LinkedHashMap).
        var merged: [(String, [(Double, Double)])] = []
        for name in order {
            var out: [(Double, Double)] = []
            for s in raw[name]!.sortedBy({ $0.0 }) {
                if let last = out.last, s.0 <= last.1 + 300 { out[out.count - 1] = (last.0, max(last.1, s.1)) } else { out.append(s) }
            }
            if out.sumOf({ $0.1 - $0.0 }) >= 300 { merged.append((name, out)) }
        }
        // As Kotlin: none unless two or more names, or one name covering at most 90% of the line.
        if merged.count < 2 {
            guard let only = merged.first?.1, !(only.sumOf { $0.1 - $0.0 } > 0.9 * total) else { return [] }
        }
        return merged
    }
    /// [line] with at most [max] points for drawing (Douglas-Peucker, the
    /// smallest tolerance from 1 m that fits). Measuring and profiles keep every point.
    static func simplify(_ line: [Coordinate], _ maxPoints: Int = 2000) -> [Coordinate] {
        if line.count <= maxPoints { return line }
        var tolerance = 1.0
        while true { let out = thin(line, tolerance); if out.count <= maxPoints { return out }; tolerance *= 1.5 }
    }
    /// [line] without the points within [tolerance] metres of the line between those kept.
    static func thin(_ line: [Coordinate], _ tolerance: Double) -> [Coordinate] {
        if line.count < 3 { return line }
        var keep = [Bool](repeating: false, count: line.count); keep[0] = true; keep[line.count - 1] = true
        var stack = [(0, line.count - 1)]
        while let (a, b) = stack.popLast() {
            var far = -1, farD = tolerance
            if b > a + 1 { for i in (a + 1)..<b { let d = segment(line[i], line[a], line[b]).0; if d > farD { farD = d; far = i } } }
            if far >= 0 { keep[far] = true; stack.append((a, far)); stack.append((far, b)) }
        }
        return line.enumerated().filter { keep[$0.offset] }.map { $0.element }
    }
    static func length(_ line: [Coordinate]) -> Double {
        var s = 0.0
        if line.count >= 2 { for i in 1..<line.count { s += meters(line[i - 1], line[i]) } }
        return s
    }
    static func distanceTo(_ path: [Coordinate], _ p: Coordinate) -> Double {
        if path.count >= 2 { var best = Double.infinity; for i in 1..<path.count { best = min(best, segment(p, path[i - 1], path[i]).0) }; return best }
        return path.first.map { meters($0, p) } ?? Double.greatestFiniteMagnitude
    }
    /// Distance from [p] to segment [a]-[b] in metres, and the position along it (0..1).
    static func segment(_ p: Coordinate, _ a: Coordinate, _ b: Coordinate) -> (Double, Double) {
        let k = cos(p.latitude.radians) * 111_320.0, m = 111_320.0
        let ax = (a.longitude - p.longitude) * k, ay = (a.latitude - p.latitude) * m, bx = (b.longitude - p.longitude) * k, by = (b.latitude - p.latitude) * m
        let dx = bx - ax, dy = by - ay, l = dx * dx + dy * dy
        let t = l == 0.0 ? 0.0 : (-(ax * dx + ay * dy) / l).coerceIn(0.0, 1.0)
        return (hypot(ax + dx * t, ay + dy * t), t)
    }
    static func meters(_ a: Coordinate, _ b: Coordinate) -> Double {
        let k = cos(((a.latitude + b.latitude) / 2).radians)
        return hypot((a.longitude - b.longitude) * k, a.latitude - b.latitude) * 111_320.0
    }
    /// "Over 4 hours", "No Dogs" → sentence case for chips.
    static func tidy(_ value: String) -> String { value.ktrim.lowercased().capitalizedFirst }
}
