import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// ParentPreloadTest.kt, and the prepared cache, freshness and residency formats.
final class ParentPreloadTests: XCTestCase {
    private let pose = CameraPose(longitude: 170.14, latitude: -43.59, zoom: 14.5, bearing: 0, pitch: 0, elevation: 1000)
    private func visible(_ z: Int, _ geometry: Bool) -> [ParentPreload.Tile] {
        let n = Double(1 << z), x = Int((pose.longitude + 180) / 360 * n), y = Int(CameraMath.mercatorY(pose.latitude) * n)
        var out: [ParentPreload.Tile] = []
        for dy in -2...2 { for dx in -3...3 { out.append(ParentPreload.Tile(z: z, x: x + dx, y: y + dy, geometry: geometry)) } }
        return out
    }
    func testParentsTwoAndThreeLevelsUpAroundTheView() {
        let plan = ParentPreload.plan(visible(16, true) + visible(17, false), pose)
        let ground = plan.filter { $0.geometry }, photos = plan.filter { !$0.geometry }
        XCTAssertEqual(ground.count, 12); XCTAssertEqual(photos.count, 12)
        XCTAssertEqual(Set(ground.map { $0.z }), [14, 13]); XCTAssertEqual(Set(photos.map { $0.z }), [15, 14])
        XCTAssertEqual(ground.filter { $0.z == 14 }.count, 8); XCTAssertEqual(ground.filter { $0.z == 13 }.count, 4)
        // Every visible tile's own z-2 parent is included (no gap under the view).
        for t in visible(16, true) { XCTAssertTrue(ground.contains(ParentPreload.Tile(z: 14, x: t.x >> 2, y: t.y >> 2, geometry: true))) }
        XCTAssertEqual(plan.count, Set(plan).count)
    }
    func testNothingWithoutVisibleTiles() { XCTAssertTrue(ParentPreload.plan([], pose).isEmpty) }
    func testWrapsAcrossTheAntimeridian() {
        let edge = [ParentPreload.Tile(z: 6, x: 63, y: 40, geometry: true)]
        let plan = ParentPreload.plan(edge, CameraPose(longitude: 179.9, latitude: -40))
        XCTAssertTrue(plan.contains(ParentPreload.Tile(z: 4, x: 0, y: 10, geometry: true)))
        XCTAssertTrue(plan.allSatisfy { $0.x >= 0 && $0.x < 1 << $0.z })
    }
}

final class ResidencyTests: XCTestCase {
    func testParsesTheRenderersLayout() {
        var bytes: [UInt8] = []
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
        func id(_ t: TileId) { withUnsafeBytes(of: UInt64(t.packed).littleEndian) { bytes.append(contentsOf: $0) } }
        u32(2); u32(1)
        id(TileId(12, 4000, 2600)); id(TileId(19, 524287, 300000)); id(TileId(3, 7, 4))
        let r = Residency.parse(bytes)
        XCTAssertEqual(r?.geometry, [TileId(12, 4000, 2600), TileId(19, 524287, 300000)])
        XCTAssertEqual(r?.images, [TileId(3, 7, 4)])
        XCTAssertNil(Residency.parse(Array(bytes.prefix(20))), "counts past the end")
        XCTAssertNil(Residency.parse([1, 0]))
    }
}

final class PreparedCacheTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("prepared-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func payload(_ seed: UInt8, _ n: Int = 64) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0) &+ seed }) }

    func testStoresAndExpires() {
        let c = PreparedCache(directory: dir, limit: 1 << 20, namespace: "terrain-v1", payloadBytes: 64)
        let id = TileId(12, 4000, 2600)
        XCTAssertNil(c.get(id, now: 0))
        c.put(id, payload(1), until: 5000, now: 1000)
        XCTAssertEqual(c.get(id, now: 4999), payload(1))
        XCTAssertNil(c.get(id, now: 5000), "expired sources are rebuilt")
        XCTAssertEqual(c.get(id, now: 9000, acceptExpired: true), payload(1), "offline: shown as stored")
        // Not stored: already stale, or of the wrong size.
        c.put(TileId(1, 0, 0), payload(2), until: 10, now: 10)
        c.put(TileId(1, 1, 0), payload(2, 63), until: 5000, now: 0)
        XCTAssertNil(c.get(TileId(1, 0, 0), now: 0, acceptExpired: true)); XCTAssertNil(c.get(TileId(1, 1, 0), now: 0))
    }
    func testVariantsAndNamespacesAreSeparate() {
        let a = PreparedCache(directory: dir, limit: 1 << 20, namespace: "compositions-v1", payloadBytes: 64)
        let id = TileId(15, 1, 2)
        a.put(id, payload(1), "natural", until: 100, now: 0)
        a.put(id, payload(2), "raw", until: 100, now: 0)
        XCTAssertEqual(a.get(id, "natural", now: 1), payload(1)); XCTAssertEqual(a.get(id, "raw", now: 1), payload(2))
        let b = PreparedCache(directory: dir, limit: 1 << 20, namespace: "compositions-v2", payloadBytes: 64)
        XCTAssertNil(b.get(id, "natural", now: 1))
    }
    func testSurvivesReopeningAndDropsDamagedFiles() throws {
        let id = TileId(10, 5, 6)
        do { let c = PreparedCache(directory: dir, limit: 1 << 20, namespace: "n", payloadBytes: 64); c.put(id, payload(3), until: 100, now: 0) }
        let c = PreparedCache(directory: dir, limit: 1 << 20, namespace: "n", payloadBytes: 64)
        XCTAssertEqual(c.get(id, now: 1), payload(3))
        let file = try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasSuffix(".prep") }!
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent(file))
        XCTAssertNil(c.get(id, now: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path))
        XCTAssertEqual(c.bytes, 0)
    }
    func testLeastRecentlyUsedGoFirst() {
        // Room for two 80-byte files.
        let c = PreparedCache(directory: dir, limit: 170, namespace: "n", payloadBytes: 64)
        let a = TileId(1, 0, 0), b = TileId(1, 1, 0), d = TileId(1, 0, 1)
        c.put(a, payload(1), until: 100, now: 0); c.put(b, payload(2), until: 100, now: 0)
        XCTAssertNotNil(c.get(a, now: 1)) // a is now the most recent
        c.put(d, payload(3), until: 100, now: 0)
        XCTAssertNotNil(c.get(a, now: 1)); XCTAssertNil(c.get(b, now: 1)); XCTAssertNotNil(c.get(d, now: 1))
        XCTAssertEqual(c.bytes, 160)
        c.put(d, payload(4), until: 100, now: 0) // a replacement keeps the size right
        XCTAssertEqual(c.bytes, 160); XCTAssertEqual(c.get(d, now: 1), payload(4))
        c.clear(); XCTAssertEqual(c.bytes, 0); XCTAssertNil(c.get(a, now: 1))
    }
    func testFileFormat() {
        let data = PreparedCache.encode(payload(9, 4), until: 0x0102_0304_0506_0708)
        XCTAssertEqual([UInt8](data.prefix(16)), [0x31, 0x54, 0x47, 0x52, 8, 7, 6, 5, 4, 3, 2, 1, 4, 0, 0, 0])
        XCTAssertEqual(PreparedCache.decode(data, payloadBytes: 4)?.until, 0x0102_0304_0506_0708)
        XCTAssertNil(PreparedCache.decode(data, payloadBytes: 5))
    }
}

final class HttpFreshnessTests: XCTestCase {
    private let date = "Wed, 25 Nov 2026 00:00:00 GMT"
    private var dateMillis: Int64 { HttpFreshness.date(date)! }
    func testMaxAgeLessTheResponsesAge() {
        let t = dateMillis
        XCTAssertEqual(HttpFreshness.deadline(["Cache-Control": "public, max-age=3600", "Date": date], received: t, now: t), t + 3_600_000)
        // Received 10 s after the server's date, read a minute later, 100 s old at a proxy.
        XCTAssertEqual(HttpFreshness.deadline(["cache-control": "max-age=3600", "date": date, "Age": "100"], received: t + 10_000, now: t + 70_000), t + 70_000 + 3_600_000 - 100_000 - 60_000)
        XCTAssertEqual(HttpFreshness.deadline(["Cache-Control": "max-age=10", "Date": date], received: t, now: t + 60_000), t + 60_000, "stale: now")
    }
    func testExpiresAndRevalidation() {
        let t = dateMillis
        XCTAssertEqual(HttpFreshness.deadline(["Expires": "Wed, 25 Nov 2026 01:00:00 GMT", "Date": date], received: t, now: t), t + 3_600_000)
        XCTAssertEqual(HttpFreshness.deadline(["Cache-Control": "no-cache, max-age=3600", "Date": date], received: t, now: t), 0)
        XCTAssertEqual(HttpFreshness.deadline(["Cache-Control": "no-store"], received: t, now: t), 0)
        XCTAssertEqual(HttpFreshness.deadline(["Date": date], received: t, now: t), 0, "no lifetime given")
    }
}
