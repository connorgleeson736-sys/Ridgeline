import Foundation
import SQLite3

/// Saved routes (RouteDatabase.kt): an application-private SQLite database with
/// Android's schema; each transaction changes one route; summaries never decode points.
/// Called from the route controller's I/O queue.
final class RouteDatabase: RouteStorage {
    private var db: OpaquePointer?
    private let lock = NSLock()
    struct Failure: Error, CustomStringConvertible { let description: String }
    private static let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(name: String = "routes-v1.sqlite") throws {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(name).path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Failure(description: "The route database could not be opened.") }
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=FULL")
        try exec("""
            CREATE TABLE IF NOT EXISTS routes (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL,
                coords BLOB NOT NULL,
                updated INTEGER NOT NULL,
                point_count INTEGER NOT NULL CHECK(point_count BETWEEN 0 AND 2000),
                length_m REAL NOT NULL CHECK(length_m>=0)
            )
            """)
    }
    private func message() -> String { db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "no database" }
    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(description: message()) }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let st = s else { throw Failure(description: message()) }
        return st
    }
    private func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    private func summary(_ s: OpaquePointer) -> RouteSummary {
        RouteSummary(id: text(s, 0), name: text(s, 1), pointCount: Int(sqlite3_column_int(s, 2)), lengthMeters: sqlite3_column_double(s, 3), updatedMillis: sqlite3_column_int64(s, 4))
    }
    func summaries() throws -> [RouteSummary] {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare("SELECT id, name, point_count, length_m, updated FROM routes ORDER BY updated DESC, seq DESC")
        defer { sqlite3_finalize(s) }
        var out: [RouteSummary] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(summary(s)) }
        return out
    }
    func load(_ id: String) throws -> SavedRoute? {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare("SELECT id, name, point_count, length_m, updated, coords FROM routes WHERE id=?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, id, -1, RouteDatabase.TRANSIENT)
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        let metadata = summary(s)
        let count = Int(sqlite3_column_bytes(s, 5))
        let data = count > 0 ? Data(bytes: sqlite3_column_blob(s, 5), count: count) : Data()
        let (points, shape) = try RouteBlob.decodeAll(data)
        guard metadata.pointCount == points.count else { throw Failure(description: "A saved route is damaged.") }
        return SavedRoute(summary: metadata, points: points, shape: shape)
    }
    func save(_ id: String?, _ name: String, _ points: [Coordinate], now: Int64, shape: [Bool]) throws -> RouteSummary {
        lock.lock(); defer { lock.unlock() }
        let data = try RouteBlob.encode(points, shape)
        let trimmed = name.ktrim
        let title = (trimmed.isEmpty ? "Untitled route" : trimmed).take(80)
        try exec("BEGIN IMMEDIATE")
        do {
            var existing = false
            if let key = id {
                let q = try prepare("SELECT id FROM routes WHERE id=?"); defer { sqlite3_finalize(q) }
                sqlite3_bind_text(q, 1, key, -1, RouteDatabase.TRANSIENT)
                existing = sqlite3_step(q) == SQLITE_ROW
            }
            if !existing {
                let c = try prepare("SELECT COUNT(*) FROM routes"); defer { sqlite3_finalize(c) }
                if sqlite3_step(c) == SQLITE_ROW && sqlite3_column_int(c, 0) >= Int32(ROUTE_LIMIT) { throw RouteLimitError() }
            }
            let key = id ?? UUID().uuidString.lowercased()
            let length = NativeGeo.length(points)
            let sql = existing ? "UPDATE routes SET name=?, coords=?, point_count=?, length_m=?, updated=? WHERE id=?"
                : "INSERT INTO routes (name, coords, point_count, length_m, updated, id) VALUES (?, ?, ?, ?, ?, ?)"
            let w = try prepare(sql); defer { sqlite3_finalize(w) }
            sqlite3_bind_text(w, 1, title, -1, RouteDatabase.TRANSIENT)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(w, 2, $0.baseAddress, Int32(data.count), RouteDatabase.TRANSIENT) }
            sqlite3_bind_int(w, 3, Int32(points.count)); sqlite3_bind_double(w, 4, length); sqlite3_bind_int64(w, 5, now)
            sqlite3_bind_text(w, 6, key, -1, RouteDatabase.TRANSIENT)
            guard sqlite3_step(w) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure(description: message()) }
            try exec("COMMIT")
            return RouteSummary(id: key, name: title, pointCount: points.count, lengthMeters: length, updatedMillis: now)
        } catch { try? exec("ROLLBACK"); throw error }
    }
    func rename(_ id: String, _ name: String, now: Int64) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let title = name.ktrim
        guard !title.isEmpty && title.count <= 80 else { throw Failure(description: "Use a route name of 1–80 characters.") }
        let s = try prepare("UPDATE routes SET name=?, updated=? WHERE id=?"); defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, title, -1, RouteDatabase.TRANSIENT); sqlite3_bind_int64(s, 2, now); sqlite3_bind_text(s, 3, id, -1, RouteDatabase.TRANSIENT)
        return sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1
    }
    func touch(_ id: String, now: Int64) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare("UPDATE routes SET updated=? WHERE id=?"); defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, now); sqlite3_bind_text(s, 2, id, -1, RouteDatabase.TRANSIENT)
        return sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1
    }
    func delete(_ id: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare("DELETE FROM routes WHERE id=?"); defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, id, -1, RouteDatabase.TRANSIENT)
        guard sqlite3_step(s) == SQLITE_DONE && sqlite3_changes(db) == 1 else { return false }
        try? FileManager.default.removeItem(at: TrackLog.file(id))
        return true
    }
    func close() { lock.lock(); defer { lock.unlock() }; if db != nil { sqlite3_close(db); db = nil } }
    deinit { close() }
}
