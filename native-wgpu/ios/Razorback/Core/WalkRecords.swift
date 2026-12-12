import Foundation

/// DOC walks compiled offline (native-wgpu/tools/walks): each walk read from
/// its DOC page (where it starts and ends, the places and tracks it goes
/// through, loop or out and back, the way round, its huts), followed over the
/// map's tracks and checked against DOC's own line and time. Bundled as
/// assets/walks/walks.json. A walk is [Walk.verified] only when every check
/// passed; the app then shows it as compiled, and otherwise DOC's own line.
/// (WalkRecords.kt)
enum WalkRecords {
    static let ASSET = "walks/walks.json"
    /// One way to walk it: [from] to [to] ([shape]: one_way, out_and_back or
    /// loop; an out-and-back [line] is the way out), DOC's [time] and
    /// [distance] for it when the page gives them.
    final class Way {
        let label: String, from: String, to: String, shape: String, main: Bool, line: [Coordinate], time: String, distance: String
        /// The places named on the way, in order, and where each is along [line] (metres).
        let stops: [(String, Double)]
        init(_ label: String, _ from: String, _ to: String, _ shape: String, _ main: Bool, _ line: [Coordinate], _ time: String, _ distance: String, _ stops: [(String, Double)] = []) {
            self.label = label; self.from = from; self.to = to; self.shape = shape; self.main = main; self.line = line; self.time = time; self.distance = distance; self.stops = stops
        }
    }
    /// A hut on the walk, from DOC's own link on the page.
    final class Hut {
        let name: String, point: Coordinate, link: String
        init(_ name: String, _ point: Coordinate, _ link: String) { self.name = name; self.point = point; self.link = link }
    }
    /// [line]: for a walk that is not verified, the way along DOC's own line that passes
    /// the places its page names (chosen when compiled), else empty.
    final class Walk {
        let guid: String, verified: Bool, flags: [String], kind: String, ways: [Way], huts: [Hut], line: [Coordinate]
        init(_ guid: String, _ verified: Bool, _ flags: [String], _ kind: String, _ ways: [Way], _ huts: [Hut], _ line: [Coordinate] = []) {
            self.guid = guid; self.verified = verified; self.flags = flags; self.kind = kind; self.ways = ways; self.huts = huts; self.line = line
        }
    }

    static func parse(_ json: String) throws -> [String: Walk] {
        let root = try JSONObject(json), walks = try root.getJSONObject("walks")
        var out: [String: Walk] = [:]
        for guid in walks.keys() {
            let w = try walks.getJSONObject(guid)
            var ways: [Way] = []
            if let a = w.optJSONArray("ways") {
                for i in 0..<a.length() {
                    let x = try a.getJSONObject(i)
                    var stops: [(String, Double)] = []
                    if let st = x.optJSONArray("stops") {
                        for k in 0..<st.length() { let o = try st.getJSONObject(k); stops.append((try o.getString("name"), try o.getDouble("at"))) }
                    }
                    ways.append(Way(x.optString("label"), x.optString("from"), x.optString("to"), x.optString("shape"), x.optBoolean("main"), decode(x.optString("line")), x.optString("time"), x.optString("distance"), stops))
                }
            }
            var huts: [Hut] = []
            if let a = w.optJSONArray("huts") {
                for i in 0..<a.length() {
                    let h = try a.getJSONObject(i)
                    guard let p = Coordinate.valid(try h.getDouble("lon"), try h.getDouble("lat")) else { throw JSONError(description: "hut position") }
                    huts.append(Hut(try h.getString("name"), p, h.optString("link")))
                }
            }
            var flags: [String] = []
            if let a = w.optJSONArray("flags") { for i in 0..<a.length() { flags.append(try a.getString(i)) } }
            out[guid] = Walk(guid, w.optString("status") == "verified", flags, w.optString("kind"), ways, huts, decode(w.optString("line")))
        }
        return out
    }

    /// A line as text: longitude/latitude in millionths of a degree, each the
    /// difference from the last, zigzag base-64 varints (Google's polyline
    /// scheme at 1e-6, about 0.1 m).
    static func encode(_ line: [Coordinate]) -> String {
        var b: [UInt16] = []
        var lx: Int64 = 0, ly: Int64 = 0
        func put(_ v: Int64) {
            var z = v < 0 ? ~(v << 1) : v << 1
            while z >= 0x20 { b.append(UInt16((0x20 | (z & 0x1f)) + 63)); z >>= 5 }
            b.append(UInt16(z + 63))
        }
        for c in line { let x = jround(c.longitude * 1e6), y = jround(c.latitude * 1e6); put(y - ly); put(x - lx); lx = x; ly = y }
        return String(decoding: b, as: UTF16.self)
    }
    static func decode(_ s: String) -> [Coordinate] {
        let u = Array(s.utf16)
        var out: [Coordinate] = []
        var i = 0, x: Int64 = 0, y: Int64 = 0
        func next() -> Int64? {
            var r: Int64 = 0, shift: Int64 = 0
            while true {
                guard i < u.count, shift < 64 else { return nil }
                let c = Int64(u[i]) - 63; i += 1
                r |= (c & 0x1f) << shift; shift += 5
                if c < 0x20 { break }
            }
            return r & 1 == 1 ? ~(r >> 1) : r >> 1
        }
        while i < u.count {
            guard let dy = next(), let dx = next() else { break }
            y &+= dy; x &+= dx
            if let c = Coordinate.valid(Double(x) / 1e6, Double(y) / 1e6) { out.append(c) }
        }
        return out
    }
}

/// The bundled compiled walks (WalkRecords), read once in the background;
/// [get] answers on the main thread, waiting for the first read if needed.
/// (WalkRecordStore.kt)
final class WalkRecordStore {
    private var records: [String: WalkRecords.Walk]?
    private var waiting: [(String, (WalkRecords.Walk?) -> Void)] = []
    init(_ assets: AssetSource) {
        DispatchQueue.global(qos: .utility).async {
            let read = (try? assets.text(WalkRecords.ASSET).map(WalkRecords.parse)) ?? nil
            DispatchQueue.main.async {
                let r = read ?? [:]
                self.records = r
                let w = self.waiting; self.waiting.removeAll()
                for (g, cb) in w { cb(r[g]) }
            }
        }
    }
    /// On the main thread.
    func get(_ guid: String, _ callback: @escaping (WalkRecords.Walk?) -> Void) {
        if let r = records { callback(r[guid]) } else { waiting.append((guid, callback)) }
    }
}

/// DOC's walk lines bundled with the app (tools/walk-lines.mjs), for when DOC's live
/// line service has none: it has dropped some walks' lines (the Routeburn Track among
/// them), and their summaries then had no line, profile or huts. Read once, on first
/// use (off the main thread); each walk's pieces decoded only when asked for.
/// (WalkLines.kt; iOS bundles the asset as it is in the source tree, gzipped.)
enum WalkLines {
    static let ASSET = "walks/lines.json.gz"
    static let PACKED = "walks/lines.json"
    private static let lock = NSLock()
    private static var pieces: [String: [String]]?
    private static var boxes: [String: [Double]]?
    /// The walk's pieces (lon/lat), or none. Blocks on the first read: call off the main thread.
    static func get(_ assets: AssetSource, _ guid: String) -> [[Coordinate]] {
        (map(assets)[guid.lowercased()] ?? []).map { WalkRecords.decode($0) }.filter { $0.count >= 2 }
    }
    /// The bundled walks crossing [box] (degrees, [west, south, east, north]), but for
    /// those in [except] (DOC's live answer has them). Blocks on the first read.
    static func crossing(_ assets: AssetSource, _ box: [Double], _ except: Set<String>) -> [DocTracks.WalkLine] { crossing(map(assets), box, except) }
    static func crossing(_ all: [String: [String]], _ box: [Double], _ except: Set<String>) -> [DocTracks.WalkLine] {
        let extents = boxesOf(all)
        var out: [DocTracks.WalkLine] = []
        // Kotlin walks a HashMap of string keys; the order is not relied on, but kept stable here.
        for guid in extents.keys.sorted() {
            let b = extents[guid]!
            if except.contains(guid) || b[0] > box[2] || b[2] < box[0] || b[1] > box[3] || b[3] < box[1] { continue }
            let paths = (all[guid] ?? []).map { WalkRecords.decode($0) }.filter { $0.count >= 2 }
            if !paths.isEmpty { out.append(DocTracks.WalkLine(guid, paths.sumOf { DocTracks.length($0) }, paths)) }
        }
        return out
    }
    private static func boxesOf(_ all: [String: [String]]) -> [String: [Double]] {
        lock.lock(); defer { lock.unlock() }
        if let b = boxes, let p = pieces, p.count == all.count, all.keys.first.map({ p[$0] != nil }) ?? true { return b }
        var out: [String: [Double]] = [:]
        for (guid, list) in all {
            var b = [180.0, 90.0, -180.0, -90.0]
            for p in list { for c in WalkRecords.decode(p) { b[0] = min(b[0], c.longitude); b[1] = min(b[1], c.latitude); b[2] = max(b[2], c.longitude); b[3] = max(b[3], c.latitude) } }
            if b[0] <= b[2] { out[guid] = b }
        }
        if let p = pieces, p.count == all.count { boxes = out }
        return out
    }
    private static func map(_ assets: AssetSource) -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        if let p = pieces { return p }
        var read: [String: [String]] = [:]
        if let json = assets.text(PACKED) ?? assets.data(ASSET).flatMap(Gzip.inflate).map({ String(decoding: $0, as: UTF8.self) }) {
            read = (try? parse(json)) ?? [:]
        }
        pieces = read
        return read
    }
    /// { "<guid>": ["<piece>", …] } as read from the asset.
    static func parse(_ json: String) throws -> [String: [String]] {
        let o = try JSONObject(json)
        var out: [String: [String]] = [:]
        for key in o.keys() {
            guard let a = o.optJSONArray(key) else { continue }
            out[key] = (0..<a.length()).map { a.optString($0) }.filter { !$0.isEmpty }
        }
        return out
    }
}
