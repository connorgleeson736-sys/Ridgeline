import Foundation

/// Finished tiles kept on disk (PreparedTerrainCache.kt): a terrain tile's heights or a
/// composed imagery tile's pixels, so a place seen before is not rebuilt from its
/// sources. Each file carries the time its sources stay fresh until; an expired file
/// is rebuilt (its sources revalidated) unless the map is offline-only. A disposable
/// cache: a damaged or unreadable file is removed and rebuilt, never shown. Least
/// recently used files go first past [limit] bytes. Thread-safe; file I/O happens
/// outside the index lock and replacements are atomic.
final class PreparedCache {
    static let MAGIC: UInt32 = 0x5247_5431 // "RGT1"
    private let directory: URL
    let limit: Int
    private let prefix: String
    private let payloadBytes: Int
    private let lock = NSLock()
    /// File name → size, least recently used first.
    private var entries: [String: Int] = [:], order: [String] = []
    private(set) var bytes = 0
    private var hits = 0, misses = 0

    init(directory: URL, limit: Int, namespace: String, payloadBytes: Int) {
        self.directory = directory; self.limit = limit; self.payloadBytes = payloadBytes
        prefix = PreparedCache.digest(namespace)
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        // Kept out of backups: the system may clear it, as any cache.
        var dir = directory, values = URLResourceValues(); values.isExcludedFromBackup = true; try? dir.setResourceValues(values)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let listed = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        var found: [(String, Int, Date)] = []
        for url in listed {
            let name = url.lastPathComponent
            if name.hasSuffix(".tmp") { try? files.removeItem(at: url); continue }
            guard name.hasSuffix(".prep") else { continue }
            let v = try? url.resourceValues(forKeys: Set(keys))
            found.append((name, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast))
        }
        for (name, size, _) in found.sorted(by: { $0.2 < $1.2 }) { entries[name] = size; order.append(name); bytes += size }
        lock.lock(); trim(); lock.unlock()
    }
    /// A short stable hash of [text] (FNV-1a, 64-bit) in hex: the namespace's file prefix.
    static func digest(_ text: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(format: "%016llx", h)
    }
    private func name(_ id: TileId, _ variant: String) -> String {
        "\(prefix)\(variant.isEmpty ? "" : "-" + PreparedCache.digest(variant).prefix(8))-\(id.z)-\(id.x)-\(id.y).prep"
    }
    /// Under the lock.
    private func remove(_ name: String) {
        if let size = entries.removeValue(forKey: name) { bytes -= size; order.removeAll { $0 == name } }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
    private func trim() { while bytes > limit, let first = order.first { remove(first) } }

    static func encode(_ payload: Data, until: Int64) -> Data {
        var out = Data(capacity: payload.count + 16)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        put(MAGIC); put(until); put(UInt32(payload.count))
        out.append(payload)
        return out
    }
    /// The payload and its freshness, or nil unless the file is whole and of [payloadBytes].
    static func decode(_ data: Data, payloadBytes: Int) -> (payload: Data, until: Int64)? {
        guard data.count == payloadBytes + 16 else { return nil }
        let b = [UInt8](data.prefix(16))
        func u(_ i: Int, _ n: Int) -> UInt64 { (0..<n).reduce(UInt64(0)) { $0 | UInt64(b[i + $1]) << (8 * UInt64($1)) } }
        guard UInt32(u(0, 4)) == MAGIC, Int(u(12, 4)) == payloadBytes else { return nil }
        return (data.subdata(in: 16..<data.count), Int64(bitPattern: u(4, 8)))
    }

    /// The stored tile while its sources are fresh at [now] (or at all, with [acceptExpired]).
    func get(_ id: TileId, _ variant: String = "", now: Int64, acceptExpired: Bool = false) -> Data? {
        let file = name(id, variant)
        lock.lock()
        guard entries[file] != nil else { misses += 1; lock.unlock(); return nil }
        lock.unlock()
        guard let raw = try? Data(contentsOf: directory.appendingPathComponent(file)), let entry = PreparedCache.decode(raw, payloadBytes: payloadBytes) else {
            lock.lock(); remove(file); misses += 1; lock.unlock(); return nil
        }
        lock.lock(); defer { lock.unlock() }
        if entry.until <= now && !acceptExpired { misses += 1; return nil }
        if entries[file] != nil { order.removeAll { $0 == file }; order.append(file) }
        hits += 1
        return entry.payload
    }
    /// Keeps [payload] for [id] while its sources stay fresh ([until], epoch milliseconds).
    func put(_ id: TileId, _ payload: Data, _ variant: String = "", until: Int64, now: Int64) {
        guard limit > 0, until > now, payload.count == payloadBytes else { return }
        let file = name(id, variant), target = directory.appendingPathComponent(file)
        let data = PreparedCache.encode(payload, until: until)
        if data.count > limit { return }
        let temp = directory.appendingPathComponent(file + "-" + UUID().uuidString + ".tmp")
        do {
            try data.write(to: temp)
            lock.lock(); defer { lock.unlock() }
            guard rename(temp.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            if let old = entries[file] { bytes -= old; order.removeAll { $0 == file } }
            entries[file] = data.count; order.append(file); bytes += data.count
            trim()
        } catch { try? FileManager.default.removeItem(at: temp) }
    }
    func clear() {
        lock.lock(); defer { lock.unlock() }
        for name in order { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
        entries.removeAll(); order.removeAll(); bytes = 0
    }
    /// "files · MB · hits/misses" for loading diagnostics.
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        return "\(entries.count) files · \(bytes / 1_048_576) MB · hits \(hits)/\(hits + misses)"
    }
}

/// How long a response stays fresh (HttpFreshness.kt, RFC 9111's expiration model):
/// epoch milliseconds, or 0 when it must be revalidated (no-cache, no-store, or no
/// lifetime given).
enum HttpFreshness {
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"; f.isLenient = false
        return f
    }()
    private static let formatLock = NSLock()
    static func date(_ value: String?) -> Int64? {
        guard let v = value else { return nil }
        formatLock.lock(); defer { formatLock.unlock() }
        return format.date(from: v).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }
    /// [headers]: names in any case. [received]: when the response arrived (epoch ms).
    static func deadline(_ headers: [String: String], received: Int64, now: Int64) -> Int64 {
        var h: [String: String] = [:]
        for (k, v) in headers { h[k.lowercased()] = v }
        let directives = (h["cache-control"] ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if directives.contains("no-cache") || directives.contains("no-store") { return 0 }
        let serverDate = date(h["date"]) ?? received
        let lifetime: Int64
        if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }).flatMap({ Int64($0.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }), maxAge >= 0 {
            lifetime = maxAge * 1000
        } else if let expires = date(h["expires"]) { lifetime = expires - serverDate }
        else { return 0 }
        let apparent = max(0, received - serverDate)
        let age = (h["age"].flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) } ?? 0).coerceIn(0, Int64(Int32.max)) * 1000
        let current = max(apparent, age) + max(0, now - received)
        return now + max(0, lifetime - current)
    }
}
