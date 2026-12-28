import Foundation

/// Concurrent downloads: while moving, while still, and kept for out-of-view work.
/// Network transfers only; cache reads, decoding and uploads have separate caps. (DownloadLimits.kt)
struct DownloadLimits: Equatable {
    enum Mode: CaseIterable { case moving, stationary, background }
    var moving = 15, stationary = 20, background = 2
    static let MAX = 50
    static let DEFAULT = DownloadLimits()
    /// An offline download's files at once (DownloadLimits.kt); fewer while the map moves, which goes first.
    static let REGION = 32, REGION_MOVING = 4
    /// The same for DOC's own files, from its website: gentler.
    static let REGION_DOC = 16
    /// How far a download asks ahead: as many tiles as make this many files (OfflinePrefetch.kt).
    static let REGION_AHEAD_FILES = 80, REGION_AHEAD_TILES = 64
    func normalized() -> DownloadLimits {
        DownloadLimits(moving: moving.coerceIn(1, DownloadLimits.MAX), stationary: stationary.coerceIn(1, DownloadLimits.MAX), background: background.coerceIn(1, DownloadLimits.MAX))
    }
    func value(_ mode: Mode) -> Int { switch mode { case .moving: return moving; case .stationary: return stationary; case .background: return background } }
    func with(_ mode: Mode, _ value: Int) -> DownloadLimits {
        var c = self
        switch mode { case .moving: c.moving = value; case .stationary: c.stationary = value; case .background: c.background = value }
        return c.normalized()
    }
}

/// How fast an offline download may ask for files (DownloadLimits.kt's DownloadPace). The
/// app's LINZ key is a developer key, with no limit a minute beyond fair use: [PER_MINUTE] is a
/// ceiling a fast connection just reaches. A small download goes at full speed ([BURST]); after
/// that the rest of the minute's requests are spread over it.
enum DownloadPace {
    static let PER_MINUTE = 6000, BURST = 1000
    /// Whether another may start: [recent] started in the last minute, the first [age] seconds ago.
    static func allows(_ recent: Int, _ age: Double) -> Bool { Double(recent) < Double(BURST) + Double(PER_MINUTE - BURST) * min(60, max(0, age)) / 60 }
}

/// A retained blurry parent is not a successful fine-tile load: a still-wanted tile is
/// retried after transient outages without another gesture, at 1, 4 then 15 s; past
/// three attempts only transient failures (timeouts, rate limits, server errors,
/// network loss) keep retrying. (TileRetryPolicy.kt)
enum TileRetryPolicy {
    static func delayMillis(_ attempt: Int) -> Int64 { attempt == 1 ? 1000 : attempt == 2 ? 4000 : 15000 }
    /// [status]: the HTTP status, or nil for a network failure; 0 for anything else.
    static func shouldRetry(_ attempt: Int, status: Int?) -> Bool {
        if attempt <= 3 { return true }
        guard let s = status else { return true }
        return s == 408 || s == 429 || (500...599).contains(s)
    }
}

/// Leading-edge throttle: idle demand starts immediately, movement stays bounded. (PlanCadence.kt)
final class PlanCadence {
    private let interval: Int64
    private var lastStarted: Int64?
    init(intervalMs: Int64 = 50) { interval = intervalMs }
    func delay(_ now: Int64) -> Int64 { lastStarted.map { (interval - (now - $0)).coerceIn(0, interval) } ?? 0 }
    func started(_ now: Int64) { lastStarted = now }
}

/// Retained tile payloads in memory, one total split three ways (RamCacheBudget.kt):
/// encoded bodies (the HTTP cache's memory), decoded elevation, and finished tiles.
struct RamCacheBudget: Equatable {
    let encoded: Int64, decoded: Int64, prepared: Int64
    var total: Int64 { encoded + decoded + prepared }
    static func split(_ mib: Int) -> RamCacheBudget {
        let bytes = Int64(mib.coerceIn(0, 1000)) * 1_048_576
        return RamCacheBudget(encoded: bytes / 4, decoded: bytes / 4, prepared: bytes - bytes / 2)
    }
    /// Android's default from the app's memory class; on iOS from the device's memory:
    /// a sixty-fourth of it, 32 to 96 MiB.
    static func recommended(_ deviceRamBytes: UInt64) -> Int { Int(deviceRamBytes / 64 / 1_048_576).coerceIn(32, 96) }
    /// At most an eighth of the device's memory in all, and 1000 MiB.
    static func maximumMiB(_ deviceRamBytes: UInt64) -> Int { Int(deviceRamBytes / 8 / 1_048_576).coerceIn(32, 1000) }
}

/// One total disposable disk allowance, at most an eighth of the free space (at least
/// 4 MiB); saved regions are separate. (AutomaticCacheBudget.kt)
enum AutomaticCacheBudget {
    /// Unless changed in Map layers; never more than an eighth of the free space.
    static let DEFAULT_MIB = 300
    static func bytes(_ mib: Int, _ freeBytes: Int64) -> Int64 {
        min(Int64(mib.coerceIn(0, 1000)) * 1_048_576, max(4_194_304, max(0, freeBytes) / 8))
    }
}

/// Least-recently-used values within a byte budget (the RAM tile cache). Thread-safe.
final class ByteLRU<K: Hashable> {
    private let lock = NSLock()
    private var values: [K: Data] = [:], order: [K] = []
    private(set) var bytes = 0
    var limit: Int { didSet { lock.lock(); trim(); lock.unlock() } }
    init(limit: Int) { self.limit = limit }
    private func trim() { while bytes > limit, let k = order.first { order.removeFirst(); bytes -= values.removeValue(forKey: k)?.count ?? 0 } }
    func get(_ key: K) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let v = values[key] else { return nil }
        if let i = order.firstIndex(of: key) { order.remove(at: i) }; order.append(key)
        return v
    }
    func put(_ key: K, _ value: Data) {
        lock.lock(); defer { lock.unlock() }
        if value.count > limit { return }
        if let old = values.updateValue(value, forKey: key) { bytes -= old.count; if let i = order.firstIndex(of: key) { order.remove(at: i) } }
        order.append(key); bytes += value.count
        trim()
    }
    func removeAll(where match: (K) -> Bool) {
        lock.lock(); defer { lock.unlock() }
        for k in order where match(k) { bytes -= values.removeValue(forKey: k)?.count ?? 0 }
        order.removeAll { values[$0] == nil }
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
}

/// What the tile downloads did (HttpMetrics.kt, light): requests, failures, bytes, time.
final class HttpMetrics {
    private let lock = NSLock()
    private var requests = 0, failures = 0, cached = 0, bytes: Int64 = 0, millis: Int64 = 0
    func record(status: Int?, bytes body: Int, millis ms: Int64, fromCache: Bool) {
        lock.lock(); defer { lock.unlock() }
        requests += 1; bytes += Int64(body); millis += ms
        if fromCache { cached += 1 }
        if let s = status, (200...299).contains(s) || s == 404 {} else { failures += 1 }
    }
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        let mean = requests > 0 ? millis / Int64(requests) : 0
        return "\(requests) requests · \(cached) from cache · \(failures) failed · \(bytes / 1_048_576) MB · \(mean) ms mean"
    }
}
