import Foundation
import SQLite3
import CryptoKit

/// Explicit offline downloads (OfflineStore.kt): durable and separate from the evictable
/// HTTP cache, in an application-private SQLite database with Android's schema.
/// Thread-safe: reads and writes are serialised on one connection.
final class OfflineStore {
    /// [overlays]: NZ Topo and mapped overlays were included. [cells]: painted cells
    /// (PaintedArea.encode); nil for a rectangular region.
    struct Metadata { let bounds: GeoBounds; let zoom: Int; let basemap: String; var overlays = true; var cells: String? = nil
        /// More imagery saved with it (base names: the region holds several maps).
        var also: [String] = []
        /// NZ Topo saved with an aerial or satellite map (nil: as [overlays], older regions).
        var topo: Bool? = nil
        /// When it was saved (or its edit made), ms since 1970; nil for regions saved before dates were kept.
        var saved: Int64? = nil
        /// The cells painted along a track or route (PaintedArea.encode), so an edit still knows the line.
        var line: String? = nil
        /// The saved region this one is an edit of: it takes that one's place once complete
        /// (kept so a stopped edit, resumed later, still replaces it).
        var replaces: String? = nil }
    struct Region { let id: String; let name: String; let status: String; let bytes: Int64; let resources: Int; let metadata: Metadata? }
    private var db: OpaquePointer?
    private let lock = NSLock()
    /// -1 unknown, 0 none stored, 1 some stored: reads skip the database while empty.
    private var resourceState = -1
    private static let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(name: String = "offline-v1.sqlite") {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir.appendingPathComponent(name)
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            NSLog("Razorback: offline store could not be opened"); sqlite3_close(db); db = nil; return
        }
        // Downloads are the user's: kept out of iCloud backups, as large re-downloadable data.
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try? url.setResourceValues(values)
        exec("PRAGMA journal_mode=WAL")
        var version: Int32 = 0
        if let s = prepare("PRAGMA user_version") { if sqlite3_step(s) == SQLITE_ROW { version = sqlite3_column_int(s, 0) }; sqlite3_finalize(s) }
        if version == 0 {
            exec("CREATE TABLE IF NOT EXISTS regions(id TEXT PRIMARY KEY,name TEXT NOT NULL,status TEXT NOT NULL,metadata TEXT)")
            exec("CREATE TABLE IF NOT EXISTS resources(key TEXT PRIMARY KEY,body BLOB NOT NULL)")
            exec("CREATE TABLE IF NOT EXISTS membership(region TEXT NOT NULL,key TEXT NOT NULL,PRIMARY KEY(region,key))")
            exec("CREATE INDEX IF NOT EXISTS membership_key ON membership(key)")
            exec("PRAGMA user_version=2")
        }
        // A download the app was closed during: interrupted, keeping how far it got ("Downloading · 41%").
        exec("UPDATE regions SET status='Partial · interrupted'||substr(status,12) WHERE status LIKE 'Downloading%'")
    }
    deinit { if db != nil { sqlite3_close(db) } }
    @discardableResult private func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }
    private func prepare(_ sql: String) -> OpaquePointer? {
        var s: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK ? s : nil
    }
    private func bind(_ s: OpaquePointer, _ i: Int32, _ text: String) { sqlite3_bind_text(s, i, text, -1, OfflineStore.TRANSIENT) }
    private func text(_ s: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
    /// A stored file's key: its address without the API key (OfflineStore.storedUrl).
    private func key(_ url: String) -> String { digest(OfflineStore.storedUrl(url)) }
    private func digest(_ url: String) -> String { SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined() }
    /// A file's address as stored offline: without its API key (LINZ's "api=" parameter),
    /// so a new key still finds the regions saved with an earlier one (as Android's storedUrl).
    static func storedUrl(_ url: String) -> String {
        let r = url.replacingOccurrences(of: "([?&])api=[^&#]*&?", with: "$1", options: .regularExpression)
        var end = r.endIndex
        while end > r.startIndex, "?&".contains(r[r.index(before: end)]) { end = r.index(before: end) }
        return String(r[..<end])
    }
    private func encode(_ m: Metadata) -> String {
        var o: [String: Any] = ["west": m.bounds.west, "south": m.bounds.south, "east": m.bounds.east, "north": m.bounds.north, "zoom": m.zoom, "basemap": m.basemap, "overlays": m.overlays]
        if let c = m.cells { o["cells"] = c }
        if !m.also.isEmpty { o["also"] = m.also }
        if let t = m.topo { o["topo"] = t }
        if let d = m.saved { o["saved"] = d }
        if let l = m.line { o["line"] = l }
        if let r = m.replaces { o["replaces"] = r }
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    private func decode(_ text: String?) -> Metadata? {
        guard let t = text, let o = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [String: Any] else { return nil }
        guard let w = (o["west"] as? NSNumber)?.doubleValue, let s = (o["south"] as? NSNumber)?.doubleValue,
              let e = (o["east"] as? NSNumber)?.doubleValue, let n = (o["north"] as? NSNumber)?.doubleValue,
              let z = (o["zoom"] as? NSNumber)?.intValue else { return nil }
        let b = GeoBounds(w, s, e, n)
        guard b.inNewZealand else { return nil }
        let cells = (o["cells"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Metadata(bounds: b, zoom: z.coerceIn(8, 19), basemap: o["basemap"] as? String ?? "LINZ", overlays: (o["overlays"] as? NSNumber)?.boolValue ?? true, cells: cells,
                        also: o["also"] as? [String] ?? [], topo: (o["topo"] as? NSNumber)?.boolValue, saved: (o["saved"] as? NSNumber)?.int64Value,
                        line: (o["line"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        replaces: (o["replaces"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
    private func hasResources() -> Bool {
        if resourceState >= 0 { return resourceState == 1 }
        guard let s = prepare("SELECT 1 FROM resources LIMIT 1") else { return false }
        defer { sqlite3_finalize(s) }
        resourceState = sqlite3_step(s) == SQLITE_ROW ? 1 : 0
        return resourceState == 1
    }

    /// The stored body for [url], if a saved region has it.
    func read(_ url: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard db != nil, hasResources() else { return nil }
        func find(_ k: String) -> Data? {
            guard let s = prepare("SELECT body FROM resources WHERE key=?") else { return nil }
            defer { sqlite3_finalize(s) }
            bind(s, 1, k)
            guard sqlite3_step(s) == SQLITE_ROW else { return nil }
            let n = Int(sqlite3_column_bytes(s, 0))
            return n > 0 ? Data(bytes: sqlite3_column_blob(s, 0), count: n) : Data()
        }
        // Files saved before keys left out the API key were keyed by the whole address.
        return find(key(url)) ?? (OfflineStore.storedUrl(url) != url ? find(digest(url)) : nil)
    }
    func begin(_ name: String, _ metadata: Metadata?) -> String {
        lock.lock(); defer { lock.unlock() }
        let id = UUID().uuidString.lowercased()
        if let s = prepare("INSERT INTO regions(id,name,status,metadata) VALUES(?,?,'Downloading',?)") {
            bind(s, 1, id); bind(s, 2, name)
            if let m = metadata { bind(s, 3, encode(m)) } else { sqlite3_bind_null(s, 3) }
            sqlite3_step(s); sqlite3_finalize(s)
        }
        return id
    }
    /// Downloaded files in one transaction (far fewer commits on slow storage).
    /// False when they could not be written (the phone's storage is full).
    @discardableResult func keepAll(_ region: String, _ rows: [(String, Data)]) -> Bool {
        if rows.isEmpty { return true }
        lock.lock(); defer { lock.unlock() }
        guard exec("BEGIN IMMEDIATE") else { return false }
        guard let r = prepare("INSERT OR IGNORE INTO resources(key,body) VALUES(?,?)"), let m = prepare("INSERT OR IGNORE INTO membership(region,key) VALUES(?,?)") else { exec("ROLLBACK"); return false }
        defer { sqlite3_finalize(r); sqlite3_finalize(m) }
        var ok = true
        for (url, body) in rows {
            let k = key(url)
            sqlite3_reset(r); bind(r, 1, k)
            _ = body.withUnsafeBytes { sqlite3_bind_blob(r, 2, $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32(body.count), OfflineStore.TRANSIENT) }
            sqlite3_reset(m); bind(m, 1, region); bind(m, 2, k)
            if sqlite3_step(r) != SQLITE_DONE || sqlite3_step(m) != SQLITE_DONE { ok = false; break }
        }
        if ok && exec("COMMIT") { resourceState = 1; return true } // Published only once committed.
        exec("ROLLBACK"); return false
    }
    func keep(_ region: String, _ url: String, _ body: Data) { keepAll(region, [(url, body)]) }
    /// Stored keys of [urls] (as [read] finds them).
    func keysOf(_ urls: [String]) -> [String] { urls.map { key($0) } }
    /// Which of [keys] are already stored (in any region).
    func existing(_ keys: [String]) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        guard db != nil, !keys.isEmpty, hasResources() else { return [] }
        let unique = Array(Set(keys)); var out = Set<String>(), start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(unique.count, start + 400)]); start += 400
            guard let st = prepare("SELECT key FROM resources WHERE key IN (" + chunk.map { _ in "?" }.joined(separator: ",") + ")") else { continue }
            for (i, k) in chunk.enumerated() { bind(st, Int32(i + 1), k) }
            while sqlite3_step(st) == SQLITE_ROW { if let k = text(st, 0) { out.insert(k) } }
            sqlite3_finalize(st)
        }
        return out
    }
    /// Stored files (by key) joining [region] without being written again.
    func join(_ region: String, _ keys: [String]) {
        if keys.isEmpty { return }
        lock.lock(); defer { lock.unlock() }
        guard exec("BEGIN IMMEDIATE") else { return }
        guard let m = prepare("INSERT OR IGNORE INTO membership(region,key) VALUES(?,?)") else { exec("ROLLBACK"); return }
        defer { sqlite3_finalize(m) }
        var ok = true
        for k in keys { sqlite3_reset(m); bind(m, 1, region); bind(m, 2, k); if sqlite3_step(m) != SQLITE_DONE { ok = false; break } }
        if !(ok && exec("COMMIT")) { exec("ROLLBACK") }
    }
    func rename(_ id: String, _ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("UPDATE regions SET name=? WHERE id=?") else { return }
        bind(s, 1, name); bind(s, 2, id); sqlite3_step(s); sqlite3_finalize(s)
    }
    /// Continues an existing region in place (its stored files are reused).
    func reopen(_ id: String) -> String { status(id, "Downloading"); return id }
    func status(_ id: String, _ status: String) {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("UPDATE regions SET status=? WHERE id=? AND status<>'Deleted'") else { return }
        bind(s, 1, status); bind(s, 2, id); sqlite3_step(s); sqlite3_finalize(s)
    }
    /// One region's metadata.
    func metadataOf(_ id: String) -> Metadata? {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("SELECT metadata FROM regions WHERE id=? AND status<>'Deleted'") else { return nil }
        defer { sqlite3_finalize(s) }
        bind(s, 1, id)
        return sqlite3_step(s) == SQLITE_ROW ? decode(text(s, 0)) : nil
    }
    /// The region's metadata, changed by [edit].
    func updateMetadata(_ id: String, _ edit: (Metadata) -> Metadata) {
        guard let m = metadataOf(id) else { return }
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("UPDATE regions SET metadata=? WHERE id=?") else { return }
        bind(s, 1, encode(edit(m))); bind(s, 2, id); sqlite3_step(s); sqlite3_finalize(s)
    }
    /// Saved regions' metadata only (no size sums over every stored tile).
    func metadata() -> [Metadata] {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("SELECT metadata FROM regions WHERE status<>'Deleted'") else { return [] }
        defer { sqlite3_finalize(s) }
        var out: [Metadata] = []
        while sqlite3_step(s) == SQLITE_ROW { if let m = decode(text(s, 0)) { out.append(m) } }
        return out
    }
    func regions() -> [Region] {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("SELECT r.id,r.name,r.status,COALESCE(SUM(length(b.body)),0),COUNT(m.key),r.metadata FROM regions r LEFT JOIN membership m ON m.region=r.id LEFT JOIN resources b ON b.key=m.key WHERE r.status<>'Deleted' GROUP BY r.id ORDER BY r.rowid DESC") else { return [] }
        defer { sqlite3_finalize(s) }
        var out: [Region] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(Region(id: text(s, 0) ?? "", name: text(s, 1) ?? "", status: text(s, 2) ?? "", bytes: sqlite3_column_int64(s, 3), resources: Int(sqlite3_column_int(s, 4)), metadata: decode(text(s, 5))))
        }
        return out
    }
    /// An edited region [new] takes the place of [old]: map files only [old] used go; its text
    /// files (a Te Araroa download's huts, DOC pages: JSON or HTML, which an edit does not fetch
    /// again) move to [new]. Images and vector tiles are binary, never text.
    func replace(_ old: String, _ new: String) {
        lock.lock(); defer { lock.unlock() }
        // The edit was itself deleted while it downloaded: the region it was of stays.
        guard let there = prepare("SELECT 1 FROM regions WHERE id=? AND status<>'Deleted'") else { return }
        bind(there, 1, new)
        let kept = sqlite3_step(there) == SQLITE_ROW
        sqlite3_finalize(there)
        guard kept else { return }
        guard exec("BEGIN IMMEDIATE") else { return }
        var ok = false
        if let s = prepare("INSERT OR IGNORE INTO membership(region,key) SELECT ?,m.key FROM membership m JOIN resources r ON r.key=m.key WHERE m.region=? AND hex(substr(r.body,1,1)) IN ('7B','5B','3C','20','09','0A','0D','EF')") {
            bind(s, 1, new); bind(s, 2, old); ok = sqlite3_step(s) == SQLITE_DONE; sqlite3_finalize(s)
        }
        for sql in ["DELETE FROM membership WHERE region=?", "DELETE FROM regions WHERE id=?"] {
            guard ok, let s = prepare(sql) else { ok = false; break }
            bind(s, 1, old); ok = ok && sqlite3_step(s) == SQLITE_DONE; sqlite3_finalize(s)
        }
        ok = ok && exec("DELETE FROM resources WHERE NOT EXISTS(SELECT 1 FROM membership m WHERE m.key=resources.key)")
        if ok && exec("COMMIT") { resourceState = -1 } else { exec("ROLLBACK") }
    }
    /// Deletes a region at once: only its row is marked, and it is listed and drawn no more.
    /// Its files go in [sweep], as erasing thousands takes a while.
    func delete(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        guard let s = prepare("UPDATE regions SET status='Deleted' WHERE id=?") else { return }
        bind(s, 1, id); sqlite3_step(s); sqlite3_finalize(s)
    }
    /// Erases deleted regions' files that no other region uses, a few at a time so that the map
    /// can still read; what an app closed part way leaves goes next time. Never alongside a
    /// download, which counts on the files it finds staying (TileLoader.downloadQueue).
    func sweep() {
        var ids: [String] = []
        lock.lock()
        if let s = prepare("SELECT id FROM regions WHERE status='Deleted'") {
            while sqlite3_step(s) == SQLITE_ROW { if let id = text(s, 0) { ids.append(id) } }
            sqlite3_finalize(s)
        }
        lock.unlock()
        // The pause lets the map's reads in: the lock is not a fair one.
        for id in ids { while sweepSome(id) { usleep(2000) } }
    }
    /// Files erased in one transaction.
    private static let SWEEP = 100
    /// False when nothing is left to erase, or it could not be.
    private func sweepSome(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard exec("BEGIN IMMEDIATE") else { return false }
        var keys: [String] = [], ok = false
        if let s = prepare("SELECT key FROM membership WHERE region=? LIMIT \(OfflineStore.SWEEP)") {
            bind(s, 1, id); ok = true
            while sqlite3_step(s) == SQLITE_ROW { if let k = text(s, 0) { keys.append(k) } }
            sqlite3_finalize(s)
        }
        if keys.isEmpty {
            if ok, let s = prepare("DELETE FROM regions WHERE id=? AND status='Deleted'") { bind(s, 1, id); sqlite3_step(s); sqlite3_finalize(s) }
        } else if let m = prepare("DELETE FROM membership WHERE region=? AND key=?"),
                  let r = prepare("DELETE FROM resources WHERE key=? AND NOT EXISTS(SELECT 1 FROM membership m WHERE m.key=resources.key)") {
            for k in keys {
                sqlite3_reset(m); bind(m, 1, id); bind(m, 2, k)
                guard sqlite3_step(m) == SQLITE_DONE else { ok = false; break }
                sqlite3_reset(r); bind(r, 1, k)
                guard sqlite3_step(r) == SQLITE_DONE else { ok = false; break }
            }
            sqlite3_finalize(m); sqlite3_finalize(r)
        } else { ok = false }
        guard ok, exec("COMMIT") else { exec("ROLLBACK"); return false }
        resourceState = -1
        return !keys.isEmpty
    }
}
