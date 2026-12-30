import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Esri World Imagery with the ArcGIS Location Platform key (Info.plist's ESRIApiKey, from
/// the build's ESRI_API_KEY), as Android's EsriImagery. The app keeps the public address
/// everywhere (saved regions, caches, coverage, gap imagery); only the request itself goes
/// to the keyed host. Without a key: the public address, as before.
enum EsriImagery {
    static let PUBLIC = "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/"
    static let KEYED = "https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/"
    /// Only a key's own characters: a stray newline or quote from the build would make every tile fail.
    static func clean(_ key: String) -> String {
        String(key.unicodeScalars.filter { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "-_.".unicodeScalars.contains($0) }.map(Character.init))
    }
    static let key = clean(Bundle.main.object(forInfoDictionaryKey: "ESRIApiKey") as? String ?? "")
    /// Set once Esri refuses the key (expired, revoked or restricted): the rest of this run
    /// uses the public address, so an old install never loses the imagery when its key ends.
    private static let lock = NSLock()
    private static var refusedFlag = false
    static var refused: Bool { lock.lock(); defer { lock.unlock() }; return refusedFlag }
    static func refuse() {
        lock.lock(); let first = !refusedFlag; refusedFlag = true; lock.unlock()
        if first { NSLog("Razorback: Esri refused the key: World Imagery uses the public address for this run") }
    }
    static var active: String { refused ? "" : key }
    /// Esri's refusal of a key: an auth status, or an error document where a tile was expected.
    static func rejection(status: Int, contentType: String?) -> Bool {
        [401, 403, 498, 499].contains(status) || ((200...299).contains(status) && (contentType?.lowercased().contains("json") ?? false))
    }
    /// Sent with keyed requests: the key's allowed referrer in ArcGIS, so a copied key
    /// does not work on another website (a browser sends that site's own address).
    static let REFERER = "https://razorbackmaps.co.nz/"
    static func keyed(_ url: String, key: String = EsriImagery.active) -> Bool { !key.isEmpty && url.hasPrefix(PUBLIC) }
    /// The address to request for [url]: keyed when it is a World Imagery tile and a key is set.
    static func network(_ url: String, key: String = EsriImagery.active) -> String {
        keyed(url, key: key) ? KEYED + url.dropFirst(PUBLIC.count) + "?token=" + key : url
    }
    /// [url]'s request: its network address, with [REFERER] when keyed.
    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: URL(string: network(url.absoluteString)) ?? url)
        if keyed(url.absoluteString) { r.setValue(REFERER, forHTTPHeaderField: "Referer") }
        return r
    }
}
