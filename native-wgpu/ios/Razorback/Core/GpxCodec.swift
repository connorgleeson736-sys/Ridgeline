import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// GPX files (GpxCodec.kt): tracks (every segment and track, joined in order), else routes,
/// else waypoints. A line of more than a route's 2,000 points is thinned to the points that shape it.
enum GpxCodec {
    struct Imported: Equatable { let name: String; let points: [Coordinate] }
    struct Failure: Error, CustomStringConvertible, LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
    private static func require(_ ok: Bool, _ message: String) throws { if !ok { throw Failure(description: message) } }

    static let MAX_BYTES = 25 * 1024 * 1024, MAX_POINTS = 250_000

    /// Reads the file as it goes past.
    private final class Reader: NSObject, XMLParserDelegate {
        var track: [Coordinate] = [], route: [Coordinate] = [], waypoints: [Coordinate] = []
        var name: String?, problem: String?
        private var nameRank = 0, rank = 0
        private var path: [String] = [], text: String?
        private func tag(_ name: String) -> String { name.contains(":") ? name.split(separator: ":").last.map(String.init) ?? name : name }
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            let tag = self.tag(elementName), parent = path.last
            path.append(tag)
            let list: ReferenceWritableKeyPath<Reader, [Coordinate]>
            switch tag {
            case "trkpt": list = \.track
            case "rtept": list = \.route
            case "wpt": list = \.waypoints
            case "name":
                // The track's own name first, then the file's; never a waypoint's.
                rank = parent == "trk" || parent == "rte" ? 2 : parent == "metadata" || parent == "gpx" ? 1 : 0
                if rank > nameRank { text = "" }
                return
            default: return
            }
            guard let lon = a["lon"].flatMap({ GpxCodec.number($0.ktrim) }), let lat = a["lat"].flatMap({ GpxCodec.number($0.ktrim) }), let c = Coordinate.valid(lon, lat) else {
                problem = "The GPX contains invalid coordinates."; parser.abortParsing(); return
            }
            if self[keyPath: list].count >= GpxCodec.MAX_POINTS { problem = "This GPX has more than 250,000 points."; parser.abortParsing(); return }
            self[keyPath: list].append(c)
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if let t = text, t.count < 500 { text = t + string } }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { if let t = text, t.count < 500 { text = t + String(decoding: CDATABlock, as: UTF8.self) } }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = path.popLast()
            if tag(elementName) == "name", let t = text { let n = t.ktrim; if !n.isEmpty { name = n; nameRank = rank }; text = nil }
        }
    }

    static func decode(_ bytes: Data, _ fileName: String) throws -> Imported {
        try require(bytes.count <= MAX_BYTES, "Choose a GPX file smaller than 25 MB.")
        // GPX does not require DTDs/entities; block declarations before parsing,
        // including UTF16 input, and forbid external resolution.
        let probe = String(decoding: bytes.prefix(65536).filter { $0 != 0 }, as: UTF8.self)
        try require(!probe.contains("<!DOCTYPE") && !probe.contains("<!ENTITY"), "GPX document declarations are not supported.")
        let parser = XMLParser(data: bytes)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        let reader = Reader()
        parser.delegate = reader
        let read = parser.parse()
        if let p = reader.problem { throw Failure(description: p) }
        try require(read, "This GPX file could not be read.")
        let all = !reader.track.isEmpty ? reader.track : !reader.route.isEmpty ? reader.route : reader.waypoints
        try require(all.count >= 2, "The GPX needs at least two points.")
        let points = all.filter { $0.inNewZealand() }
        try require(points.count >= 2, "Choose a route on New Zealand’s main islands.")
        let name = (reader.name ?? JRegex("\\.gpx$", ignoreCase: true).replace(fileName, "")).take(80)
        return Imported(name: name, points: DocTracks.simplify(points))
    }
    /// A plain decimal, quickly; anything unusual by Java's rules.
    private static func number(_ s: String) -> Double? { Double(s).flatMap { $0.isFinite ? $0 : nil } ?? javaParseDouble(s) }
    /// Java's Double.parseDouble for the forms GPX files use (no hex, no NaN/Infinity words other than Java's).
    static func javaParseDouble(_ s: String) -> Double? {
        var t = s
        if t.hasSuffix("d") || t.hasSuffix("D") || t.hasSuffix("f") || t.hasSuffix("F") { t.removeLast() }
        if t == "NaN" || t == "+NaN" || t == "-NaN" { return .nan }
        if t == "Infinity" || t == "+Infinity" { return .infinity }
        if t == "-Infinity" { return -.infinity }
        guard JRegex("^[+-]?(\\d+\\.?\\d*|\\.\\d+)([eE][+-]?\\d+)?$").matches(t) else { return nil }
        return Double(t)
    }
    static func escape(_ value: String) -> String {
        var out = ""
        for c in value {
            switch c { case "<": out += "&lt;"; case ">": out += "&gt;"; case "&": out += "&amp;"; case "\"": out += "&quot;"; case "'": out += "&apos;"; default: out.append(c) }
        }
        return out
    }
    static func encode(_ name: String, _ points: [Coordinate]) throws -> Data {
        try require((2...2000).contains(points.count), "A route needs 2 to 2,000 points.")
        let title = escape(name.ktrim.ifEmpty("Mountain route"))
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>"
        s += title + "</name><desc>Planned route.</desc></metadata><trk><name>" + title + "</name><trkseg>"
        for p in points { s += "<trkpt lat=\"\(JavaValue.doubleString(p.latitude))\" lon=\"\(JavaValue.doubleString(p.longitude))\"/>" }
        s += "</trkseg></trk></gpx>"
        return Data(s.utf8)
    }
    static func exportName(_ name: String) -> String {
        let base = JRegex("[^a-zA-Z0-9_-]+").replace(name.ktrim.ifEmpty("Mountain route"), "-").take(60)
        return base.ifEmpty("route") + ".gpx"
    }
}
