import Foundation

/// DOC's own summaries, bundled (assets/doc-summaries.json, tools/package-assets.mjs): a
/// walk's introduction by its id and a hut's page lead by where it is, so the track and hut
/// sheets show them offline and before DOC's services answer. As Android's DocSummaries.
final class DocSummaries {
    private struct Hut { let at: Coordinate; let name: String; let text: String }
    private let walks: [String: String]
    private let huts: [Hut]
    private static let lock = NSLock()
    private static var shared: DocSummaries?

    private init(_ assets: AssetSource) {
        var w: [String: String] = [:], h: [Hut] = []
        if let data = assets.data("doc-summaries.json"), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for (k, v) in j["walks"] as? [String: Any] ?? [:] { if let t = v as? String { w[k] = t } }
            for row in j["huts"] as? [[Any]] ?? [] where row.count >= 4 {
                if let lon = (row[0] as? NSNumber)?.doubleValue, let lat = (row[1] as? NSNumber)?.doubleValue, let name = row[2] as? String, let text = row[3] as? String {
                    h.append(Hut(at: Coordinate(lon, lat), name: name, text: text))
                }
            }
        }
        walks = w; huts = h
    }
    static func get(_ assets: AssetSource) -> DocSummaries {
        lock.lock(); defer { lock.unlock() }
        if let s = shared { return s }
        let s = DocSummaries(assets); shared = s; return s
    }
    /// Reads the file off the main thread, before a sheet first needs it.
    static func preload(_ assets: AssetSource) { DispatchQueue.global(qos: .utility).async { _ = get(assets) } }

    /// A walk's summary by its id (DOC's page GUID), or "".
    func walk(_ guid: String?) -> String { guid.flatMap { walks[$0.lowercased()] } ?? "" }
    /// The summary of the hut at `at`: the same name within 300 m, else the nearest within 60 m.
    func hut(_ name: String, _ at: Coordinate) -> String {
        let same = huts.filter { $0.name.lowercased() == name.lowercased() }.map { ($0, DocTracks.meters($0.at, at)) }.filter { $0.1 < 300 }.min { $0.1 < $1.1 }?.0
        let near = same ?? huts.map { ($0, DocTracks.meters($0.at, at)) }.filter { $0.1 < 60 }.min { $0.1 < $1.1 }?.0
        return near?.text ?? ""
    }
}
