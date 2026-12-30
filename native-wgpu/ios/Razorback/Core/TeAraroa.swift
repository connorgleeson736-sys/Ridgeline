import Foundation

/// Te Araroa, the trail the length of the country, as the Te Araroa Trust publishes it
/// (CC BY 4.0), bundled in assets/te-araroa: the trail in pieces, its sections and
/// options, the huts, campsites and holiday parks on it, the usual food stops and the
/// shops at them (OpenStreetMap, ODbL). (TeAraroa.kt)
final class TeAraroa {
    final class Piece {
        let index: Int, name: String, from: Double, to: Double, land: String, section: String, line: [Coordinate]
        /// West, south, east, north.
        let box: [Double]
        init(_ index: Int, _ name: String, _ from: Double, _ to: Double, _ land: String, _ section: String, _ line: [Coordinate]) {
            self.index = index; self.name = name; self.from = from; self.to = to; self.land = land; self.section = section; self.line = line
            box = [line.map { $0.longitude }.min() ?? 0, line.map { $0.latitude }.min() ?? 0, line.map { $0.longitude }.max() ?? 0, line.map { $0.latitude }.max() ?? 0]
        }
    }
    final class Section: Equatable {
        let slug: String, n: Int, name: String, region: String, island: String, length: Double, time: String
        let grade: Int, from: Double, to: Double, alternative: Bool, parts: [[Coordinate]]
        init(_ slug: String, _ n: Int, _ name: String, _ region: String, _ island: String, _ length: Double, _ time: String, _ grade: Int, _ from: Double, _ to: Double, _ alternative: Bool, _ parts: [[Coordinate]]) {
            self.slug = slug; self.n = n; self.name = name; self.region = region; self.island = island; self.length = length; self.time = time
            self.grade = grade; self.from = from; self.to = to; self.alternative = alternative; self.parts = parts
        }
        static func == (a: Section, b: Section) -> Bool { a === b }
    }
    final class Place {
        let name: String, type: String, category: String, facilities: String, booking: Bool, pass: Bool, page: String
        let website: String, phone: String, address: String, point: Coordinate?, km: Double, off: Double, section: String
        let approx: Bool, town: String, fromNotes: Bool
        init(_ name: String, _ type: String, _ category: String, _ facilities: String, _ booking: Bool, _ pass: Bool, _ page: String, _ website: String, _ phone: String, _ address: String, _ point: Coordinate?, _ km: Double, _ off: Double, _ section: String, _ approx: Bool, _ town: String, _ fromNotes: Bool) {
            self.name = name; self.type = type; self.category = category; self.facilities = facilities; self.booking = booking; self.pass = pass; self.page = page
            self.website = website; self.phone = phone; self.address = address; self.point = point; self.km = km; self.off = off; self.section = section
            self.approx = approx; self.town = town; self.fromNotes = fromNotes
        }
        var hut: Bool { type.lowercased() == "hut" }
    }
    final class Stop: Equatable {
        let name: String, point: Coordinate, km: Double, off: Double, level: String, note: String, bounce: Bool, via: Bool, shops: [String], kind: String
        init(_ name: String, _ point: Coordinate, _ km: Double, _ off: Double, _ level: String, _ note: String, _ bounce: Bool, _ via: Bool, _ shops: [String], _ kind: String) {
            self.name = name; self.point = point; self.km = km; self.off = off; self.level = level; self.note = note; self.bounce = bounce; self.via = via; self.shops = shops; self.kind = kind
        }
        /// On the trail (within 3 km, or on its way, as Picton by ferry); further off it is a hitch.
        var onTrail: Bool { off <= 3000 || via }
        static func == (a: Stop, b: Stop) -> Bool { a === b }
    }
    final class Shop {
        let name: String, kind: String, point: Coordinate, stop: Int, address: String, hours: String, phone: String, website: String
        init(_ name: String, _ kind: String, _ point: Coordinate, _ stop: Int, _ address: String, _ hours: String, _ phone: String, _ website: String) {
            self.name = name; self.kind = kind; self.point = point; self.stop = stop; self.address = address; self.hours = hours; self.phone = phone; self.website = website
        }
    }
    final class Carry {
        let from: Stop, to: Stop, km: Double, days: (Double, Double), hitch: [Stop]
        init(_ from: Stop, _ to: Stop, _ km: Double, _ days: (Double, Double), _ hitch: [Stop]) { self.from = from; self.to = to; self.km = km; self.days = days; self.hitch = hitch }
    }

    let name: String, total: Double, pieces: [Piece], sections: [Section], places: [Place], stops: [Stop], shops: [Shop]
    /// Stops (by index) with shops listed at them: on the map, their shops replace them closer in.
    let stocked: Set<Int>
    let bySlug: [String: Section]
    let mains: [Section], options: [Section]
    private init(_ name: String, _ total: Double, _ pieces: [Piece], _ sections: [Section], _ places: [Place], _ stops: [Stop], _ shops: [Shop]) {
        self.name = name; self.total = total; self.pieces = pieces; self.sections = sections; self.places = places; self.stops = stops; self.shops = shops; stocked = Set(shops.map { $0.stop })
        var m: [String: Section] = [:]
        for s in sections { m[s.slug] = s }
        bySlug = m
        mains = sections.filter { !$0.alternative }; options = sections.filter { $0.alternative }
    }

    /// A section as one line, southbound: the trail's pieces in order, or an option's longest part.
    func line(_ s: Section) -> [Coordinate] {
        if s.alternative { return s.parts.maxByOrNull { $0.count } ?? [] }
        var out: [Coordinate] = []
        for p in pieces where p.section == s.slug { for q in p.line where out.last != q { out.append(q) } }
        return out
    }
    /// Everything to draw for a section: its line, or all of an option's parts.
    func lines(_ s: Section) -> [[Coordinate]] { s.alternative ? s.parts.filter { $0.count >= 2 } : [line(s)].filter { $0.count >= 2 } }
    /// The point on the main trail at a (southbound) km, or nil in a gap (a ferry).
    func pointAt(_ k: Double) -> Coordinate? {
        guard let p = pieces.first(where: { k >= $0.from && k <= $0.to }) else { return nil }
        if p.line.isEmpty { return nil }
        if p.line.count < 2 { return p.line[0] }
        let t = (k - p.from) / max(1e-9, p.to - p.from) * Double(p.line.count - 1)
        let i = min(p.line.count - 2, jint(t.rounded(.down))), f = t - Double(i)
        return Coordinate(p.line[i].longitude + (p.line[i + 1].longitude - p.line[i].longitude) * f, p.line[i].latitude + (p.line[i + 1].latitude - p.line[i].latitude) * f)
    }
    /// The section and southbound km of the main trail nearest a point within [reach] metres.
    func nearest(_ p: Coordinate, _ reach: Double) -> (Piece, Double)? {
        let tol = reach / 111_320.0, k = cos(p.latitude.radians)
        var best: Piece?, bd = tol, at = 0.0
        for piece in pieces {
            let b = piece.box
            if p.longitude < b[0] - tol / k || p.longitude > b[2] + tol / k || p.latitude < b[1] - tol || p.latitude > b[3] + tol { continue }
            let l = piece.line
            if l.count < 2 { continue }
            var run = 0.0, total = 0.0
            for i in 1..<l.count { total += hypot((l[i].longitude - l[i - 1].longitude) * k, l[i].latitude - l[i - 1].latitude) }
            for i in 1..<l.count {
                let a = l[i - 1], c = l[i], dx = (c.longitude - a.longitude) * k, dy = c.latitude - a.latitude, len = dx * dx + dy * dy
                let t = len > 0 ? ((((p.longitude - a.longitude) * k) * dx + (p.latitude - a.latitude) * dy) / len).coerceIn(0.0, 1.0) : 0.0
                let d = hypot((a.longitude - p.longitude) * k + dx * t, a.latitude - p.latitude + dy * t)
                if d < bd { bd = d; best = piece; at = piece.from + (total > 0 ? (piece.to - piece.from) * (run + sqrt(len) * t) / total : 0.0) }
                run += sqrt(len)
            }
        }
        return best.map { ($0, at) }
    }
    /// Te Araroa sections a line runs along: those holding at least a few of its points
    /// within 60 m of the trail, in trail order.
    func sectionsAlong(_ line: [Coordinate]) -> [Section] {
        if line.count < 2 { return [] }
        let step = max(1, line.count / 40)
        let pts = line.enumerated().filter { $0.offset % step == 0 }.map { $0.element }
        var count: [String: Int] = [:], order: [String] = []
        for p in pts { if let s = nearest(p, 60.0)?.0.section, !s.isEmpty { if count[s] == nil { order.append(s) }; count[s, default: 0] += 1 } }
        let need = max(2, jint((Double(pts.count) * 0.15).rounded(.up)))
        return javaHashOrder(order, hash: javaHash).filter { count[$0]! >= need }.compactMap { bySlug[$0] }.sortedBy { $0.from }
    }

    // ---- Direction: southbound (Cape Reinga to Bluff) or northbound ----
    /// A southbound km as the walker counts it.
    func kmIn(_ v: Double, _ nobo: Bool) -> Double { nobo ? max(0.0, total - v) : v }
    func walking<T>(_ list: [T], _ nobo: Bool) -> [T] { nobo ? list.reversed() : list }
    /// The sections before and after a main section along the trail, in walking order.
    func neighbours(_ s: Section, _ nobo: Bool) -> (Section?, Section?) {
        if s.alternative { return (nil, nil) }
        let order = walking(mains.sortedBy { $0.from }, nobo)
        guard let i = order.firstIndex(where: { $0 === s }) else { return (nil, nil) }
        return (order.getOrNull(i - 1), order.getOrNull(i + 1))
    }

    // ---- Food ----
    /// Rough days to walk the trail from km a to km b.
    func days(_ a: Double, _ b: Double) -> (Double, Double) {
        var lo = 0.0, hi = 0.0
        for s in mains {
            let part = max(0.0, min(b, s.to) - max(a, s.from))
            if part <= 0 || s.to <= s.from { continue }
            let f = part / (s.to - s.from)
            if let t = TeAraroa.daysOf(s.time) { lo += t.0 * f; hi += t.1 * f } else { lo += part / 28; hi += part / 20 }
        }
        return (lo, hi)
    }
    /// The food carries, in walking order.
    func carries(_ nobo: Bool) -> [Carry] {
        let on = stops.filter { $0.onTrail }
        var out: [Carry] = []
        if on.count >= 2 {
            for i in 1..<on.count {
                let a = on[i - 1], b = on[i]
                if b.km - a.km < 0.5 { continue }
                let hitch = stops.filter { !$0.onTrail && $0.km >= a.km && $0.km < b.km }
                out.append(nobo ? Carry(b, a, b.km - a.km, days(a.km, b.km), hitch.reversed()) : Carry(a, b, b.km - a.km, days(a.km, b.km), hitch))
            }
        }
        return nobo ? out.reversed() : out
    }
    /// The nearest stops on the trail with food behind and ahead of [km], in walking order.
    func foodAround(_ km: Double, _ nobo: Bool) -> (Stop?, Stop?) {
        let on = stops.filter { $0.onTrail }
        let south = on.first { $0.km >= km + 0.05 }, north = on.last { $0.km <= km - 0.05 }
        return nobo ? (south, north) : (north, south)
    }
    /// The next place to buy food from the start of a section (or [at]); and towns a hitch away before it.
    func nextFood(_ s: Section, _ nobo: Bool, _ at: Double? = nil) -> (Stop?, Double, [Stop]) {
        let start = at ?? (nobo ? s.to : s.from)
        guard let next = foodAround(nobo ? start + 1.5 : start - 1.5, nobo).1 else { return (nil, 0.0, []) }
        let ahead = nobo ? start - next.km : next.km - start
        let lo = min(start, next.km), hi = max(start, next.km)
        return (next, max(0.0, ahead), walking(stops.filter { !$0.onTrail && $0.km > lo && $0.km < hi }, nobo))
    }
    /// Where to put the trail's name on each island.
    func namePoints() -> [(String, Coordinate)] {
        let split = mains.first { $0.island == "SI" }?.from ?? total / 2
        var best = split / 2, bd = Double.greatestFiniteMagnitude
        let cx = 175.75, cy = -39.0, k = cos(cy.radians)
        var km = 1.0
        while km < split - 1 { if let p = pointAt(km) { let d = pow((p.longitude - cx) * k, 2) + pow(p.latitude - cy, 2); if d < bd { bd = d; best = km } }; km += 2.0 }
        var out: [(String, Coordinate)] = []
        if let n = pointAt(best) { out.append(("north", n)) }
        if let s = pointAt((split + total) / 2) { out.append(("south", s)) }
        return out
    }
    /// The North Island's name offset per band: km along the trail from the island's middle, km east.
    private let NORTH_NAME: [(Double, Double)] = [(0.0, 28.0), (-60.0, 8.0), (-90.0, 1.5)]
    /// The trail's name on each island as gentle curves, one per zoom band (see TeAraroa.kt).
    func nameCurves(_ points: Int = 24) -> [(String, [[Coordinate]])] {
        let split = mains.first { $0.island == "SI" }?.from ?? total / 2
        var northMid = split / 2
        do {
            var bd = Double.greatestFiniteMagnitude
            let k = cos((-39.0).radians)
            var km = 1.0
            while km < split - 1 { if let p = pointAt(km) { let d = pow((p.longitude - 175.75) * k, 2) + pow(p.latitude + 39.0, 2); if d < bd { bd = d; northMid = km } }; km += 2.0 }
        }
        let bands: [(Double, Double, Double)] = [(3.0, 480.0, 1700.0), (1.0, 135.0, 640.0), (0.25, 36.0, 200.0)]
        func fit(_ c: Double, _ span: Double, _ step: Double) -> [Coordinate] {
            var pts: [Coordinate] = []
            var k = c - span / 2
            while k <= c + span / 2 { if let p = pointAt(k) { pts.append(p) }; k += step }
            if pts.count < 8 { return [] }
            var ts = [Double](repeating: 0, count: pts.count)
            for i in 1..<pts.count { ts[i] = ts[i - 1] + hypot(pts[i].longitude - pts[i - 1].longitude, pts[i].latitude - pts[i - 1].latitude) }
            let t = ts.last! > 0 ? ts.last! : 1.0
            func cubic(_ axis: (Coordinate) -> Double) -> [Double] {
                var a = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 4)
                for (i, p) in pts.enumerated() {
                    let u = ts[i] / t
                    for r in 0...3 { for q in 0...3 { a[r][q] += pow(u, Double(r + q)) }; a[r][4] += axis(p) * pow(u, Double(r)) }
                }
                for col in 0...3 {
                    var piv = col
                    if col < 3 { for r in (col + 1)...3 where abs(a[r][col]) > abs(a[piv][col]) { piv = r } }
                    a.swapAt(col, piv)
                    for r in 0...3 where r != col { let f = a[r][col] / a[col][col]; for q in col...4 { a[r][q] -= f * a[col][q] } }
                }
                return (0..<4).map { a[$0][4] / a[$0][$0] }
            }
            let cx = cubic { $0.longitude }, cy = cubic { $0.latitude }
            // The ends trimmed a little: a fitted curve strays most there.
            return (0..<points).map { i in
                let u = 0.06 + 0.88 * Double(i) / Double(points - 1)
                return Coordinate(cx[0] + cx[1] * u + cx[2] * u * u + cx[3] * u * u * u, cy[0] + cy[1] * u + cy[2] * u * u + cy[3] * u * u * u)
            }
        }
        func km(_ line: [Coordinate]) -> Double {
            var s = 0.0
            if line.count >= 2 { for i in 1..<line.count { let k = cos(line[i].latitude.radians); s += hypot((line[i].longitude - line[i - 1].longitude) * 111.32 * k, (line[i].latitude - line[i - 1].latitude) * 111.32) } }
            return s
        }
        return [("north", (0.0, split), northMid), ("south", (split, total), (split + total) / 2)].map { island, range, centre in
            (island, bands.enumerated().map { band, b -> [Coordinate] in
                let (step, least, most) = b
                let north = island == "north"
                let mid = centre + (north ? NORTH_NAME[band].0 : 0.0)
                var line: [Coordinate] = [], span = least * 1.6
                while span <= most {
                    let lo = max(range.0 + 1, mid - span / 2), hi = min(range.1 - 1, mid + span / 2)
                    line = fit((lo + hi) / 2, hi - lo, step)
                    if km(line) >= least { break }
                    span *= 1.15
                }
                return north ? line.map { Coordinate($0.longitude + NORTH_NAME[band].1 / (111.32 * cos($0.latitude.radians)), $0.latitude) } : line
            })
        }
    }

    static let KINDS: [(String, String)] = [("supermarket", "Supermarket"), ("store", "Store"), ("cafe", "Café only"), ("box", "No shop: send a box")]
    static let LEVELS: [(String, String)] = [("full", "Supermarket"), ("limited", "Small store"), ("box", "Send a box")]
    static func kindName(_ k: String) -> String? { KINDS.first { $0.0 == k }?.1 }
    static func levelName(_ k: String) -> String? { LEVELS.first { $0.0 == k }?.1 }
    static let SITE = "https://www.teararoa.org.nz/"
    static func sectionPage(_ slug: String) -> String { "https://www.teararoa.org.nz/sections/\(slug)/" }
    static let ALERTS_PAGE = "https://www.teararoa.org.nz/trail-alerts/"
    static let TRUST_API = "https://www.teararoa.org.nz/wp-json/ta/v1/"
    static func trackApi(_ slug: String) -> String { "\(TRUST_API)track/\(slug)" }

    private static func unpack(_ c: JSONArray) throws -> [Coordinate] {
        var out: [Coordinate] = []
        var x: Int64 = 0, y: Int64 = 0, k = 0
        while k + 1 < c.length() {
            x &+= try c.getLong(k); y &+= try c.getLong(k + 1)
            guard let q = Coordinate.valid(Double(x) / 1e5, Double(y) / 1e5) else { throw JSONError(description: "trail point") }
            out.append(q); k += 2
        }
        return out
    }
    private static func str(_ o: JSONObject, _ key: String) -> String { o.isNull(key) ? "" : o.optString(key, "") }
    private static func num(_ o: JSONObject, _ key: String) -> Double { o.isNull(key) ? .nan : o.optDouble(key, .nan) }
    private static func point(_ o: JSONObject, _ key: String) throws -> Coordinate? {
        guard let a = o.optJSONArray(key), a.length() >= 2 else { return nil }
        guard let c = Coordinate.valid(try a.getDouble(0), try a.getDouble(1)) else { throw JSONError(description: "point") }
        return c
    }

    static func parse(_ text: String) throws -> TeAraroa {
        let j = try JSONObject(text)
        let jp = try j.getJSONArray("pieces")
        var pieces: [Piece] = []
        for i in 0..<jp.length() { let a = try jp.getJSONArray(i); pieces.append(Piece(i, a.optString(0), try a.getDouble(1), try a.getDouble(2), a.optString(3), a.optString(4), try unpack(try a.getJSONArray(5)))) }
        let js = try j.getJSONArray("sections")
        var sections: [Section] = []
        for i in 0..<js.length() {
            let s = try js.getJSONObject(i)
            var parts: [[Coordinate]] = []
            if let l = s.optJSONArray("line") { for k in 0..<l.length() { parts.append(try unpack(try l.getJSONArray(k))) } }
            sections.append(Section(str(s, "slug"), s.optInt("n"), str(s, "name"), str(s, "region"), str(s, "island"), s.optDouble("length", 0.0), str(s, "time"), s.optInt("grade", 0),
                                    s.optDouble("from", 0.0), s.optDouble("to", 0.0), s.optBoolean("alternative"), parts))
        }
        let jl = j.optJSONArray("places") ?? JSONArray()
        var places: [Place] = []
        for i in 0..<jl.length() {
            let p = try jl.getJSONObject(i)
            places.append(Place(str(p, "name"), str(p, "type"), str(p, "category"), str(p, "facilities"), p.optBoolean("booking"), p.optBoolean("pass"), str(p, "page"), str(p, "website"),
                                str(p, "phone"), str(p, "address"), try point(p, "point"), num(p, "km"), p.optDouble("off", 0.0), str(p, "section"), p.optBoolean("approx"), str(p, "town"), str(p, "from") == "notes"))
        }
        let jr = j.optJSONArray("resupply") ?? JSONArray()
        var stops: [Stop] = []
        for i in 0..<jr.length() {
            let r = try jr.getJSONObject(i)
            guard let pt = try point(r, "point") else { continue }
            let shops = r.optJSONArray("shops").map { a in (0..<a.length()).map { a.optString($0) } } ?? []
            let level = str(r, "level")
            let kind = str(r, "kind").ifEmpty(level == "full" ? "supermarket" : level == "box" ? "box" : "store")
            stops.append(Stop(str(r, "name"), pt, r.optDouble("km", 0.0), r.optDouble("off", 0.0), level, str(r, "note"), r.optBoolean("bounce"), r.optBoolean("via"), shops, kind))
        }
        let jh = j.optJSONArray("shops") ?? JSONArray()
        var shops: [Shop] = []
        for i in 0..<jh.length() {
            let x = try jh.getJSONObject(i)
            guard let pt = try point(x, "point") else { continue }
            shops.append(Shop(str(x, "name"), str(x, "kind"), pt, x.optInt("stop", -1), str(x, "address"), str(x, "hours"), str(x, "phone"), str(x, "website")))
        }
        return TeAraroa(str(j, "name"), j.optDouble("total", 0.0), pieces, sections, places, stops, shops)
    }
    private static let daysRe = JRegex("(\\d+(?:\\.\\d+)?)(?:\\s*(?:-|–|to)\\s*(\\d+(?:\\.\\d+)?))?\\s*(days?|hours?|hrs?|h\\b|mins?)", ignoreCase: true)
    /// The Trust's time for a section as least and most days ("2–3 days", "6 hours"), or nil.
    static func daysOf(_ time: String) -> (Double, Double)? {
        guard let m = daysRe.find(time), let lo = m[1].flatMap({ Double($0) }) else { return nil }
        let hi = m[2].flatMap { Double($0) } ?? lo, unit = (m[3] ?? "").lowercased()
        if unit.hasPrefix("d") { return (lo, hi) }
        if unit.hasPrefix("m") { return (lo / 480, hi / 480) }
        return (min(lo, 10.0) / 8, min(hi, 10.0) / 8)
    }
    static func daysText(_ d: (Double, Double)) -> String {
        func r(_ v: Double) -> Double { max(0.5, Double(jroundInt(v * 2)) / 2.0) }
        func f(_ v: Double) -> String { v.truncatingRemainder(dividingBy: 1.0) == 0.0 ? String(jint(v)) : JavaValue.doubleString(v) }
        if d.1 < 0.75 { return "under a day" }
        return r(d.0) == r(d.1) ? "≈ \(f(r(d.0))) day\(r(d.0) == 1.0 ? "" : "s")" : "≈ \(f(r(d.0)))–\(f(r(d.1))) days"
    }
    /// What kind of option a bypass, water or ferry leg is: its label and why.
    static func optionKind(_ s: Section) -> (String, String) {
        let n = s.name.lowercased()
        if n.contains("hazard zone") { return ("Flood bypass", "For when the river is high: the Trust advises against crossing it then.") }
        if n.contains("interislander") || n.contains("ferry") { return ("Ferry", "The crossing of Cook Strait.") }
        if n.contains("water taxi") { return ("Water taxi", "By boat to the start of the Queen Charlotte Track.") }
        if n.contains("kayak") || n.contains("by water") || n.contains("canoe") { return ("By water", "Paddled rather than walked.") }
        if n.contains("road bypass") { return ("Road bypass", "A road route around this part of the trail.") }
        if n.contains("lake wakatipu") { return ("Bypass", "Around Lake Wakatipu by road, instead of the boat across it.") }
        return ("Bypass", "An alternative way around this part of the trail.")
    }
    /// A distance in km: "1,234" or "12.5" (thousands grouped, as Java's "%,d"/"%,.1f").
    static func km(_ v: Double) -> String {
        let r = Double(jroundInt(v * 10)) / 10.0
        if r.truncatingRemainder(dividingBy: 1.0) == 0.0 { return grouped(String(jlong(r))) }
        let s = javaFixed(r, 1), dot = s.firstIndex(of: ".")!
        return grouped(String(s[..<dot])) + String(s[dot...])
    }
    private static func grouped(_ digits: String) -> String {
        let negative = digits.hasPrefix("-"), d = negative ? String(digits.dropFirst()) : digits
        var out = ""
        for (i, c) in d.reversed().enumerated() { if i > 0 && i % 3 == 0 { out.append(",") }; out.append(c) }
        return (negative ? "-" : "") + String(out.reversed())
    }

    /// A section's notes from the Trust (HTML), bundled.
    final class Notes {
        let intro: String, walk: String, access: String, transport: String, accommodation: String, food: String, conditions: String
        init(_ intro: String, _ walk: String, _ access: String, _ transport: String, _ accommodation: String, _ food: String, _ conditions: String) {
            self.intro = intro; self.walk = walk; self.access = access; self.transport = transport; self.accommodation = accommodation; self.food = food; self.conditions = conditions
        }
        static func parseAll(_ text: String) throws -> [String: Notes] {
            let j = try JSONObject(text)
            var out: [String: Notes] = [:]
            for k in j.keys() {
                guard let o = j.optJSONObject(k) else { continue }
                func s(_ key: String) -> String { o.isNull(key) ? "" : o.optString(key, "") }
                out[k] = Notes(s("intro"), s("walk"), s("access"), s("transport"), s("accommodation"), s("food"), s("conditions"))
            }
            return out
        }
    }
    /// One live alert from the Trust or DOC.
    final class Alert {
        let title: String, status: String, from: Double?, to: Double?, text: String, date: String
        init(_ title: String, _ status: String, _ from: Double?, _ to: Double?, _ text: String, _ date: String = "") {
            self.title = title; self.status = status; self.from = from; self.to = to; self.text = text; self.date = date
        }
        /// The Trust's section data reduced to its alerts: what is kept for offline. Nil when unreadable.
        static func trustAlertsOnly(_ text: String) -> String? {
            guard let o = try? JSONObject(text) else { return nil }
            let a = o.optJSONObject("data")?.optJSONArray("alerts")?.list ?? []
            guard let data = try? JSONSerialization.data(withJSONObject: ["data": ["alerts": a]]) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        private static let img = JRegex("<img\\b[^>]*>", ignoreCase: true), closure = JRegex("closure", ignoreCase: true), warning = JRegex("warning", ignoreCase: true)
        /// The Trust's alerts for a section (its track API), images left out.
        static func parseTrust(_ text: String) -> [Alert] {
            guard let root = try? JSONObject(text), let d = root.optJSONObject("data"), let a = d.optJSONArray("alerts") else { return [] }
            var out: [Alert] = []
            for i in 0..<min(30, a.length()) {
                guard let o = a.optJSONObject(i) else { continue }
                func s(_ k: String) -> String { o.isNull(k) ? "" : o.optString(k, "") }
                func n(_ k: String) -> Double? { o.isNull(k) ? nil : Double(o.optString(k, "")) }
                out.append(Alert(s("title").take(300), s("status").take(40), n("fromKm"), n("toKm"), Html.text(img.replace(s("description"), "")).take(8000)))
            }
            return out.sortedBy { closure.containsMatchIn($0.status) ? 0 : warning.containsMatchIn($0.status) ? 1 : 2 }
        }
        /// DOC's alerts for a walk, track or hut (www.doc.govt.nz/api/alerts/guid/…).
        /// DOC's own list, or the site's relay of it ({"alerts":[{summary, description, date, note}]}).
        static func parseDoc(_ text: String) -> [Alert] {
            let t = text.ktrim
            let relayed = t.hasPrefix("{")
            let list: JSONArray?
            if relayed { list = (try? JSONObject(t))?.optJSONArray("alerts") } else if t.hasPrefix("[") { list = try? JSONArray(t) } else { list = nil }
            guard let a = list else { return [] }
            var out: [Alert] = []
            for i in 0..<min(30, a.length()) {
                guard let o = a.optJSONObject(i) else { continue }
                func s(_ k: String) -> String { o.isNull(k) ? "" : o.optString(k, "") }
                let summary = s("summary").take(400), body = Html.text(s("description")).take(8000)
                if summary.isBlank && body.isBlank { continue }
                out.append(Alert(summary.isBlank ? "Alert" : summary, s(relayed ? "note" : "subText").take(300), nil, nil, body, s(relayed ? "date" : "displayDate").take(80)))
            }
            return out
        }
    }
    /// Plain text and paragraphs from the small HTML the Trust and DOC publish.
    enum Html {
        private static let ENTITIES: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "hellip": "…", "eacute": "é", "amacr": "ā", "emacr": "ē", "imacr": "ī", "omacr": "ō", "umacr": "ū", "Amacr": "Ā", "Emacr": "Ē", "Imacr": "Ī", "Omacr": "Ō", "Umacr": "Ū", "deg": "°"]
        private static let entity = JRegex("&(#x?[0-9a-fA-F]+|[a-zA-Z]+);")
        static func decode(_ s: String) -> String {
            entity.replace(s) { g in
                let e = g[1] ?? "", whole = g[0] ?? ""
                func ch(_ v: UInt32?) -> String? { v.flatMap { UnicodeScalar($0) }.map { String(Character($0)) } }
                if e.hasPrefix("#x") || e.hasPrefix("#X") { return ch(UInt32(e.dropFirst(2), radix: 16)) ?? whole }
                if e.hasPrefix("#") { return ch(UInt32(e.dropFirst())) ?? whole }
                return ENTITIES[e] ?? whole
            }
        }
        private static let scripts = JRegex("(?is)<(script|style)\\b.*?</\\1>"), br = JRegex("(?i)<br\\s*/?>")
        private static let tag = JRegex("(?is)<(h[1-6]|p|li|div|tr)\\b[^>]*>(.*?)</\\1>"), anyTag = JRegex("<[^>]+>"), spaces = JRegex("[ \\t\\u00a0]+")
        /// Blocks: (kind, text): "h" heading, "p" paragraph, "li" list item.
        static func blocks(_ html: String) -> [(String, String)] {
            let cleaned = br.replace(scripts.replace(html, ""), "\n")
            let ns = cleaned as NSString
            var out: [(String, String)] = []
            func add(_ kind: String, _ raw: String) {
                let t = spaces.replace(decode(anyTag.replace(raw, " ")), " ").klines().map { $0.ktrim }.joined(separator: "\n").ktrim
                if !t.isEmpty { out.append((kind.hasPrefix("h") ? "h" : kind == "li" ? "li" : "p", t)) }
            }
            var last = 0
            for m in tag.re.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
                let gap = ns.substring(with: NSRange(location: last, length: m.range.location - last))
                if !anyTag.replace(gap, "").isBlank { add("p", gap) }
                let kind = ns.substring(with: m.range(at: 1)).lowercased(), inner = ns.substring(with: m.range(at: 2))
                if kind == "div" || kind == "tr" { if tag.containsMatchIn(inner) { out += blocks(inner) } else { add("p", inner) } } else { add(kind, inner) }
                last = m.range.location + m.range.length
            }
            if last < ns.length { let rest = ns.substring(from: last); if !anyTag.replace(rest, "").isBlank { add("p", rest) } }
            return out
        }
        static func text(_ html: String) -> String { blocks(html).map { $0.0 == "li" ? "• \($0.1)" : $0.1 }.joined(separator: "\n\n") }
    }
}
