import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// ShadeCorrectionTest, SurveyMasksTest, SourceGeometryTest and OverviewStream checks, ported.
final class ImagerySourcesTests: XCTestCase {
    private func argb(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> UInt32 { 0xff000000 | r << 16 | g << 8 | b }
    struct Http: Error { let code: Int }
    func testShadeDividesByKeepAtTheTilesPlaceInTheBlock() {
        var values = [UInt8](repeating: 255, count: SHADE_BLOCK * SHADE_BLOCK)
        values[512 * SHADE_BLOCK + 256] = 191; values[512 * SHADE_BLOCK + 257] = 128
        var px = [UInt32](repeating: argb(90, 120, 150), count: 65536); px[1] = argb(200, 100, 0)
        XCTAssertTrue(ShadeCorrection.apply(&px, values, 256, 512))
        XCTAssertEqual(argb(120, 160, 200), px[0]); XCTAssertEqual(argb(255, 199, 0), px[1]); XCTAssertEqual(argb(90, 120, 150), px[2])
        var plain = [UInt32](repeating: argb(1, 2, 3), count: 65536)
        XCTAssertFalse(ShadeCorrection.apply(&plain, [UInt8](repeating: 255, count: SHADE_BLOCK * SHADE_BLOCK), 768, 768))
        var alpha = [UInt32](repeating: 0x80 << 24 | 10 << 16, count: 65536)
        ShadeCorrection.apply(&alpha, [UInt8](repeating: 128, count: SHADE_BLOCK * SHADE_BLOCK), 0, 0)
        XCTAssertEqual(0x80, alpha[0] >> 24)
    }
    func testAnUnavailableCorrectionLeavesThePhotoButCancellationIsNeverTheFallback() throws {
        XCTAssertNil(try ShadeCorrection.orNone({ () -> Data? in throw Http(code: 404) }))
        XCTAssertThrowsError(try ShadeCorrection.orNone({ () -> Data? in throw Cancelled() })) { XCTAssertTrue($0 is Cancelled) }
    }
    private let aerial = "https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/17/127471/83202.webp?api=k"
    private let webp = "https://basemaps.linz.govt.nz/v1/tiles/canterbury-2015-2016-0.3m/WebMercatorQuad/17/127471/83202.webp?api=k"
    private let png = "https://basemaps.linz.govt.nz/v1/tiles/canterbury-2015-2016-0.3m/WebMercatorQuad/17/127471/83202.png?api=k"
    func testSurveyMasksWebpThenPng() throws {
        XCTAssertEqual(webp, SurveyMasks.url(aerial, "canterbury-2015-2016-0.3m")); XCTAssertEqual(png, SurveyMasks.url(aerial, "canterbury-2015-2016-0.3m", png: true))
        var calls: [String] = []
        XCTAssertEqual(Data([7]), try SurveyMasks.fetch(aerial, "canterbury-2015-2016-0.3m") { calls.append($0); return Data([7]) }); XCTAssertEqual([webp], calls)
        calls = []
        XCTAssertEqual(Data([5]), try SurveyMasks.fetch(aerial, "canterbury-2015-2016-0.3m") { calls.append($0); if $0 == self.webp { throw Http(code: 503) }; return Data([5]) })
        XCTAssertEqual([webp, png], calls)
        calls = []
        XCTAssertThrowsError(try SurveyMasks.fetch(aerial, "canterbury-2015-2016-0.3m") { calls.append($0); throw Cancelled() }); XCTAssertEqual([webp], calls)
    }
    private func rings(_ rows: JSONArray?) -> [[SourceGeometry.Point]] {
        guard let rows = rows else { return [] }
        return (0..<rows.length()).map { i in let r = try! rows.getJSONArray(i); return (0..<r.length()).map { j in let p = try! r.getJSONArray(j); return SourceGeometry.Point(try! p.getDouble(0), try! p.getDouble(1)) } }
    }
    private func digest(_ mask: [Bool]) -> String { SHA256.hex(mask.map { $0 ? 255 : 0 }) }
    func testSourceGeometryMatchesTheWebsite() throws {
        guard let text = Fixtures.assets.text("gap-atlas.json") else { throw XCTSkip("gap-atlas.json is packaged by tools/package-assets.mjs") }
        let atlas = try JSONObject(text).getJSONObject("entries")
        let m = try atlas.getJSONObject("7966/5200")
        let outer = rings(m.optJSONArray("outer")), seams = rings(m.optJSONArray("seamRings"))
        XCTAssertEqual("boundary", SourceGeometry.mode(17, 127471, 83202, 13, 7966, 5200, 256, 256, outer, [], seams, true))
        XCTAssertEqual("16e4cefa03b41adbd63969b2629f15b705b9c7e7fff91d0ab86ae7c34744a965", digest(SourceGeometry.mask(outer, 17, 127471, 83202, 13, 7966, 5200)))
        let cases = try JSONObject(try Fixtures.fixture("source-goldens.json")).getJSONArray("cases")
        for i in 0..<cases.length() {
            let row = try cases.getJSONObject(i), meta = try atlas.getJSONObject(try row.getString("key"))
            let z = try row.getInt("z"), x = try row.getInt("x"), y = try row.getInt("y"), key = "\(z)/\(x)/\(y)"
            let outer = rings(meta.optJSONArray("outer"))
            XCTAssertEqual(try row.getString("mode"), SourceGeometry.mode(z, x, y, try meta.getInt("z"), try meta.getInt("x"), try meta.getInt("y"), try meta.getInt("width"), try meta.getInt("height"), outer, rings(meta.optJSONArray("inner")), rings(meta.optJSONArray("seamRings")), meta.optBoolean("vector")), key)
            if row.has("mask") { XCTAssertEqual(try row.getString("mask"), digest(SourceGeometry.mask(outer, z, x, y, try meta.getInt("z"), try meta.getInt("x"), try meta.getInt("y"))), key) }
        }
    }
    func testHolesKeepOriginalImageryAndOverviewAddresses() {
        func box(_ a: Double, _ b: Double) -> [SourceGeometry.Point] { [.init(a, a), .init(b, a), .init(b, b), .init(a, b), .init(a, a)] }
        let mask = SourceGeometry.mask([box(0, 256), box(64, 192)], 0, 0, 0, 0, 0, 0)
        XCTAssertTrue(mask[10 * 256 + 10]); XCTAssertFalse(mask[128 * 256 + 128])
        let f = String(repeating: "ab", count: 32)
        XCTAssertEqual("https://h/tiles/\(f)/12.webp", OverviewStream.tileUrl("https://h/", f, 12))
        XCTAssertEqual("https://h/ctiles-q95/\(f)/12.webp", OverviewStream.correctedUrl("https://h", f, 12))
        XCTAssertNil(OverviewStream.tileUrl("", f, 1)); XCTAssertNil(OverviewStream.tileUrl("https://h", "x", 1))
        var riff = Data("RIFF".utf8); riff += Data([12, 0, 0, 0]); riff += Data("WEBPVP8 ".utf8); riff += Data(count: 4)
        XCTAssertTrue(OverviewStream.completeWebp(riff)); XCTAssertFalse(OverviewStream.completeWebp(riff.dropLast()))
    }
}

/// SHA-256 (FIPS 180-4), for the mask digests the Kotlin tests compare (no CryptoKit on Linux).
enum SHA256 {
    private static let k: [UInt32] = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
    static func hex(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var data = message; data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        let bits = UInt64(message.count) * 8
        for i in (0..<8).reversed() { data.append(UInt8((bits >> (UInt64(i) * 8)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 { w[i] = UInt32(data[chunk + i * 4]) << 24 | UInt32(data[chunk + i * 4 + 1]) << 16 | UInt32(data[chunk + i * 4 + 2]) << 8 | UInt32(data[chunk + i * 4 + 3]) }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3), s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25), ch = (e & f) ^ (~e & g), t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22), maj = (a & b) ^ (a & c) ^ (b & c), t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}
