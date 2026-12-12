import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Current Capacitor GPX semantics: 2MiB, one continuous track/route, 2..2000 NZ points. (GpxCodec.kt)
enum GpxCodec {
    struct Imported: Equatable { let name: String; let points: [Coordinate] }
    struct Failure: Error, CustomStringConvertible, LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
    private static func require(_ ok: Bool, _ message: String) throws { if !ok { throw Failure(description: message) } }

    /// The elements by local name (any namespace), in document order, with their
    /// attributes, and each one's text (textContent).
    private final class Reader: NSObject, XMLParserDelegate {
        struct Element { let name: String; let attributes: [String: String]; var text = "" }
        var elements: [Element] = []
        private var open: [Int] = []
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            open.append(elements.count)
            elements.append(Element(name: local, attributes: attributeDict))
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = open.popLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) { for i in open { elements[i].text += string } }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { let s = String(decoding: CDATABlock, as: UTF8.self); for i in open { elements[i].text += s } }
    }

    static func decode(_ bytes: Data, _ fileName: String) throws -> Imported {
        try require(bytes.count <= 2 * 1024 * 1024, "Choose a GPX file smaller than 2 MB.")
        // GPX does not require DTDs/entities; block declarations before parsing,
        // including UTF16 input, and forbid external resolution.
        let probe = String(bytes.filter { $0 != 0 }.map { Character(UnicodeScalar($0)) })
        try require(!probe.contains("<!DOCTYPE") && !probe.contains("<!ENTITY"), "GPX document declarations are not supported.")
        let parser = XMLParser(data: bytes)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        let reader = Reader()
        parser.delegate = reader
        guard parser.parse() else { throw Failure(description: "This GPX file could not be read.") }
        func find(_ tag: String) -> [Reader.Element] { reader.elements.filter { $0.name == tag } }
        let segments = find("trkseg")
        try require(segments.count <= 1, "Import one continuous track segment to avoid connecting separate routes.")
        try require(segments.count > 0 || find("rte").count <= 1, "Import one route at a time.")
        var elements = find("trkpt")
        if elements.isEmpty { elements = find("rtept") }
        if elements.isEmpty { elements = find("wpt") }
        try require(elements.count >= 2, "The GPX needs at least two points.")
        try require(elements.count <= 2000, "This prototype accepts up to 2,000 GPX points.")
        var points: [Coordinate] = []
        for e in elements {
            guard let lon = e.attributes["lon"].flatMap({ javaParseDouble($0.ktrim) }), let lat = e.attributes["lat"].flatMap({ javaParseDouble($0.ktrim) }),
                  let c = Coordinate.valid(lon, lat) else { throw Failure(description: "The GPX contains invalid coordinates.") }
            points.append(c)
        }
        try require(points.allSatisfy { $0.inNewZealand() }, "Choose a route on New Zealand’s main islands.")
        let first = find("name").first?.text ?? ""
        let name = (first.isEmpty ? JRegex("\\.gpx$", ignoreCase: true).replace(fileName, "") : first).take(80)
        return Imported(name: name, points: points)
    }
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
    private static func escape(_ value: String) -> String {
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
        s += title + "</name><desc>User-drawn sketch. Unverified direct connections between waypoints.</desc></metadata><trk><name>" + title + "</name><trkseg>"
        for p in points { s += "<trkpt lat=\"\(JavaValue.doubleString(p.latitude))\" lon=\"\(JavaValue.doubleString(p.longitude))\"/>" }
        s += "</trkseg></trk></gpx>"
        return Data(s.utf8)
    }
    static func exportName(_ name: String) -> String {
        let base = JRegex("[^a-zA-Z0-9_-]+").replace(name.ktrim.ifEmpty("Mountain route"), "-").take(60)
        return base.ifEmpty("route") + ".gpx"
    }
}
