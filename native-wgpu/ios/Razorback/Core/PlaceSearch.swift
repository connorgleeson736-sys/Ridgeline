import Foundation

/// Offline search over the bundled NZ Gazetteer and DOC huts, campsites and
/// walks (assets/search/places.tsv). Macron- and case-insensitive, word
/// prefixes in any order ("gilles pass"), "Mt" for "Mount", and one typo per
/// longer word. Ranked by match quality, importance, then distance. (PlaceSearch.kt)
final class PlaceSearch {
    struct Place: Equatable {
        let kind: String, name: String, alternatives: [String], latitude: Double, longitude: Double, rank: Double, detail: String, link: String
    }
    struct Result: Equatable { let place: Place; let score: Double; let distanceKm: Double }
    private final class Entry {
        let place: Place, words: [String], full: [String]
        init(_ place: Place, _ words: [String], _ full: [String]) { self.place = place; self.words = words; self.full = full }
    }
    private let entries: [Entry]
    init<S: Sequence>(_ lines: S) where S.Element == String {
        var list: [Entry] = []
        for line in lines {
            let f = line.ksplit("\t")
            if f.count < 8 { continue }
            guard let lat = Double(f[3]), let lon = Double(f[4]) else { continue }
            let alts = f[2].isEmpty ? [] : f[2].ksplit("|")
            let place = Place(kind: f[0], name: f[1], alternatives: alts, latitude: lat, longitude: lon, rank: Double(f[5]) ?? 5.0, detail: f[6], link: f[7])
            // Each name normalised once; its words come from the same string.
            let full = (0...alts.count).map { PlaceSearch.normalize($0 == 0 ? place.name : alts[$0 - 1]) }
            var words: [String] = [], seen = Set<String>()
            for n in full where !n.isEmpty { for w in n.ksplit(" ") where seen.insert(w).inserted { words.append(w) } }
            list.append(Entry(place, words, full))
        }
        entries = list
    }
    var size: Int { entries.count }
    /// The place called exactly [name] (macron- and case-insensitive, "Mt" as
    /// "Mount") nearest [near], within [maxKm]: where a DOC walk's leg starts
    /// or ends ("Makarora", "Kerin Forks Hut").
    func locate(_ name: String, _ near: Coordinate, _ maxKm: Double) -> Place? {
        let key = PlaceSearch.normalize(name)
        if key.isEmpty { return nil }
        func nearest(_ match: (String) -> Bool) -> Place? {
            var best: (Place, Double)?
            for e in entries where e.full.contains(where: match) {
                let d = PlaceSearch.distanceKm(near, e.place.latitude, e.place.longitude)
                if d <= maxKm && (best == nil || d < best!.1) { best = (e.place, d) }
            }
            return best?.0
        }
        // Exact; else a longer name that starts with it ("Anchorage" → "Anchorage Bay");
        // else without generic words ("Kepler Track carpark", "Lewis Pass picnic area").
        let bare = key.ksplit(" ").filter { !PlaceSearch.GENERIC.contains($0) }.joined(separator: " ")
        if let p = nearest({ $0 == key }) ?? nearest({ $0.hasPrefix(key + " ") }) { return p }
        if !bare.isEmpty && bare != key { return nearest({ $0 == bare }) ?? nearest({ $0.hasPrefix(bare + " ") }) }
        return nil
    }
    /// Places within longitude/latitude [box] (west, south, east, north).
    func within(_ box: [Double]) -> [Place] {
        entries.map { $0.place }.filter { $0.longitude >= box[0] && $0.longitude <= box[2] && $0.latitude >= box[1] && $0.latitude <= box[3] }
    }
    /// Every place called exactly [name] (or so without generic words) within [maxKm] of [near].
    func locateAll(_ name: String, _ near: Coordinate, _ maxKm: Double) -> [Place] {
        let key = PlaceSearch.normalize(name)
        if key.isEmpty { return [] }
        let bare = key.ksplit(" ").filter { !PlaceSearch.GENERIC.contains($0) }.joined(separator: " ")
        return entries.filter { e in e.full.contains { $0 == key || (!bare.isEmpty && $0 == bare) } }.map { $0.place }
            .filter { PlaceSearch.distanceKm(near, $0.latitude, $0.longitude) <= maxKm }
    }
    private static let GENERIC: Set<String> = ["carpark", "car", "park", "road", "end", "roadend", "shelter", "picnic", "area", "village", "settlement", "township", "track", "entrance", "start", "the"]
    func search(_ query: String, _ near: Coordinate?, _ limit: Int = 30) -> [Result] {
        let q = PlaceSearch.words(query)
        if q.isEmpty { return [] }
        let phrase = PlaceSearch.normalize(query)
        var out: [Result] = []
        func scan(_ typosAllowed: Bool) {
            for e in entries {
                var typos = 0, matched = true
                for word in q {
                    if e.words.contains(where: { $0.hasPrefix(word) }) { continue }
                    if typosAllowed && word.utf16.count >= 4 && e.words.contains(where: { PlaceSearch.close($0, word) }) { typos += 1; continue }
                    matched = false; break
                }
                if !matched || (typosAllowed && typos == 0) { continue }
                let quality = (e.full.contains { $0 == phrase } ? 0.0 : e.full.contains { $0.hasPrefix(phrase) } ? 1.0 : 2.0) + Double(typos) * 1.5
                let km = near.map { PlaceSearch.distanceKm($0, e.place.latitude, e.place.longitude) } ?? 0.0
                // Importance first, then a gentle preference for nearby places.
                out.append(Result(place: e.place, score: quality * 2 + e.place.rank + log(1 + km / 50) * 0.6, distanceKm: km))
            }
        }
        scan(false)
        // Typo-tolerant pass only when exact prefixes find little.
        if out.count < 10 { scan(true) }
        return Array(out.sortedBy { $0.score }.prefix(limit))
    }

    private static let lock = NSLock()
    private static var loaded: PlaceSearch?
    /// The bundled index, read once and shared by search and walk routes (blocking).
    static func get(_ assets: AssetSource) -> PlaceSearch? {
        lock.lock(); defer { lock.unlock() }
        if let l = loaded { return l }
        guard let text = assets.text("search/places.tsv") else { return nil }
        let s = PlaceSearch(text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).map(String.init))
        loaded = s
        return s
    }
    /// Lowercase, macrons and other accents removed, anything that is not a
    /// letter or digit as one space, "mt" as "mount" and "st" as "saint".
    static func normalize(_ s: String) -> String {
        let ascii = s.utf8.allSatisfy { $0 < 128 }
        var out = String.UnicodeScalarView()
        var space = true
        let text = ascii ? s : s.decomposedStringWithCanonicalMapping
        for scalar in text.unicodeScalars {
            var c = scalar
            if c.value >= 65 && c.value <= 90 { c = UnicodeScalar(c.value + 32)! }
            if (c.value >= 97 && c.value <= 122) || (c.value >= 48 && c.value <= 57) { out.append(c); space = false }
            else if !ascii && c.properties.generalCategory == .nonspacingMark { continue }
            else if !ascii && isLetterOrDigit(c) { out.append(contentsOf: c.properties.lowercaseMapping.unicodeScalars); space = false }
            else if !space { out.append(" "); space = true }
        }
        var result = String(out)
        if result.hasSuffix(" ") { result.removeLast() }
        // Whole-word abbreviations.
        if !result.contains("mt") && !result.contains("st") { return result }
        return result.ksplit(" ").map { $0 == "mt" ? "mount" : $0 == "st" ? "saint" : $0 }.joined(separator: " ")
    }
    /// Java's Character.isLetterOrDigit.
    private static func isLetterOrDigit(_ c: UnicodeScalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
    static func words(_ s: String) -> [String] { let n = normalize(s); return n.isEmpty ? [] : n.ksplit(" ") }
    /// A word within one edit of [word]'s length-prefix (a typo while typing).
    private static func close(_ candidate: String, _ word: String) -> Bool {
        let cl = candidate.utf16.count, wl = word.utf16.count
        if cl < wl - 1 { return false }
        let target = candidate.take(wl)
        return edits(target, word) <= 1 || (cl >= wl + 1 && edits(candidate.take(wl + 1), word) <= 1) || edits(candidate.take(max(1, wl - 1)), word) <= 1
    }
    private static func edits(_ a: String, _ b: String) -> Int {
        let x = Array(a.utf16), y = Array(b.utf16)
        if abs(x.count - y.count) > 1 { return 2 }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        if x.isEmpty { return prev[y.count] }
        for i in 1...x.count {
            cur[0] = i; var best = cur[0]
            if !y.isEmpty {
                for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)); best = min(best, cur[j]) }
            }
            if best > 1 { return 2 }
            swap(&prev, &cur)
        }
        return prev[y.count]
    }
    static func distanceKm(_ a: Coordinate, _ lat: Double, _ lon: Double) -> Double {
        let p1 = a.latitude.radians, p2 = lat.radians, dp = p2 - p1, dl = (lon - a.longitude).radians
        let h = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 6371 * 2 * asin(min(1.0, sqrt(h)))
    }
    static func label(_ kind: String) -> String {
        switch kind {
        case "walk": return "Track"; case "hut": return "Hut"; case "camp": return "Campsite"; case "peak": return "Peak"; case "pass": return "Pass"
        case "lake": return "Lake"; case "glacier": return "Glacier"; case "river": return "River"; case "place": return "Place"; case "valley": return "Valley"
        case "ridge": return "Ridge"; case "waterfall": return "Waterfall"; case "coast": return "Coast"; case "area": return "Area"
        case "te-araroa": return "Te Araroa"; case "te-araroa-section": return "Te Araroa section"
        default: return "Place"
        }
    }
    /// Zoom to fly to for a result: wide for tracks and places, close for huts.
    static func zoom(_ kind: String) -> Double {
        switch kind {
        case "walk": return 12.0
        case "place", "area", "lake", "river", "valley", "coast": return 12.5
        case "glacier", "ridge": return 13.0
        case "peak", "pass", "waterfall": return 13.5
        default: return 14.5
        }
    }
}
