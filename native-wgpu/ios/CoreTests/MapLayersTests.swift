import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// MapLayers end to end on real LINZ topographic tiles (Roys Peak Track, nine zoom-14
/// tiles in the fixtures): selection, downloads, styling, packing, labels, taps.
final class MapLayersTests: XCTestCase {
    private var tiles: [String: Data] = [:]
    private var requested: [String] = []
    private let lock = NSLock()
    override func setUpWithError() throws {
        for f in try FileManager.default.contentsOfDirectory(at: Fixtures.fixtures.appendingPathComponent("tracks"), includingPropertiesForKeys: nil) {
            let p = f.deletingPathExtension().lastPathComponent.ksplit("-")
            tiles["vector://\(p[0])/\(p[1])/\(p[2])"] = try Data(contentsOf: f)
        }
    }
    private func layers(_ settings: MapSettings.State, _ batches: @escaping (MapLayers.Batch) -> Void) throws -> MapLayers {
        let deps = MapLayers.Dependencies(
            fetch: { [self] url, _, done in
                lock.lock(); requested.append(url); let body = tiles[url]; lock.unlock()
                DispatchQueue.global().async { done(body) }
                return {}
            },
            vectorUrl: { "vector://\($0)/\($1)/\($2)" },
            settings: { settings },
            plan: { _, _, _, _ in [] },
            atlas: { labels in LabelAtlas(labels.map { LabelAtlas.Row(label: $0, width: Float($0.text.count) * 7 + 8, height: 20) }, 2048, 256, PixelStore(4), [], []) },
            nameFont: { nil },
            assets: Fixtures.assets,
            post: { DispatchQueue.global().async(execute: $0) })
        let m = try MapLayers(deps, memoryGB: 8)
        m.onBatch = batches
        return m
    }
    /// A flat view over Roys Peak (zoom 14.4, 400×800 points at 2 px per point).
    private func view(_ zoom: Double = 14.4) -> MapLayers.ViewState {
        MapLayers.ViewState(pose: CameraPose(longitude: 169.0597, latitude: -44.6825, zoom: zoom, bearing: 0, pitch: 0, elevation: 0), width: 800, height: 1600, scale: 2)
    }
    private func flat() -> MapSettings.State { var s = MapSettings.State(); s.threeD = false; s.teAraroa = false; return s }

    func testTracksInViewAreDrawnAndNamed() throws {
        let done = expectation(description: "a batch with the track's name")
        var named: MapLayers.Batch?
        let m = try layers(flat()) { batch in
            if named == nil && batch.atlas.labels.contains(where: { $0.label.text == "Roys Peak Track" }) { named = batch; done.fulfill() }
        }
        m.update(view()); m.refresh()
        wait(for: [done], timeout: 20)
        let batch = try XCTUnwrap(named)
        XCTAssertGreaterThan(batch.lines.count, 0)
        XCTAssertGreaterThan(batch.lines.reduce(0) { $0 + $1.lines }, 10)
        // Track names are keyed as track labels (taps open them).
        XCTAssertTrue(batch.atlas.labels.contains { $0.label.key.hasPrefix(TopographyStyle.TRACK_LABELS + ":Roys Peak Track") })
        // Only zoom-14 vector tiles were read (the source's max zoom), no more than in view.
        lock.lock(); let vectors = requested.filter { $0.hasPrefix("vector://") }; lock.unlock()
        XCTAssertTrue(vectors.allSatisfy { $0.hasPrefix("vector://14/") })
        XCTAssertLessThanOrEqual(Set(vectors).count, 24)
        // Line groups are packed per tile: the same objects again when nothing changed.
        let again = expectation(description: "republished")
        var second: MapLayers.Batch?
        m.onBatch = { b in if second == nil { second = b; again.fulfill() } }
        m.publishNow()
        wait(for: [again], timeout: 10)
        XCTAssertTrue(zip(batch.lines, second!.lines).allSatisfy { $0 === $1 })
        m.close()
    }
    func testATapOnTheTrackFindsItAndFollowsItAcrossTiles() throws {
        let loaded = expectation(description: "tiles in")
        var once = false
        let m = try layers(flat()) { batch in if !once && batch.atlas.labels.contains(where: { $0.label.text == "Roys Peak Track" }) { once = true; loaded.fulfill() } }
        m.update(view()); m.refresh()
        wait(for: [loaded], timeout: 20)
        // A point on the track near the summit (as the Kotlin TrackFollowTest).
        let hit = expectation(description: "track hit")
        var found: MapLayers.TrackHit?
        m.trackAt(169.0597, -44.6825, 14.4) { found = $0; hit.fulfill() }
        wait(for: [hit], timeout: 10)
        let line = expectation(description: "line")
        var pieces: [[Coordinate]] = []
        m.trackLine("Roys Peak Track", Coordinate(169.0597, -44.6825)) { pieces = $0; line.fulfill() }
        wait(for: [line], timeout: 20)
        let chained = DocTracks.chain(pieces, Coordinate(169.0597, -44.6825), 25.0)
        XCTAssertTrue((6500.0...9000.0).contains(DocTracks.length(chained)), "\(DocTracks.length(chained)) m")
        if let f = found { XCTAssertEqual("Roys Peak Track", f.name) }
        m.close()
    }
    func testNoOverlaysMeansNoDownloads() throws {
        var s = flat(); s.names = false; s.peaks = false; s.roads = false; s.tracks = false; s.huts = false; s.contours = false; s.borders = false
        // As on Android: nothing is selected, fetched or published.
        var batches = 0
        let m = try layers(s) { _ in batches += 1 }
        m.update(view()); m.refresh()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(0, batches)
        lock.lock(); XCTAssertTrue(requested.isEmpty, "\(requested)"); lock.unlock()
        m.close()
    }
    func testTeAraroaIsDrawnWithItsStopsAndPaintedName() throws {
        var s = flat(); s.teAraroa = true; s.names = false; s.peaks = false; s.roads = false; s.tracks = false; s.huts = false; s.borders = false
        let trail = try TeAraroa.parse(String(decoding: try Fixtures.asset("te-araroa/te-araroa.json"), as: UTF8.self))
        // A square letter for the name (the app's comes from IM FELL English SC).
        let square: [[Double]] = [[0, -70], [50, -70], [50, 0], [0, 0]]
        let font = PaintedName.Font(glyphs: Array(repeating: PaintedName.Glyph(contours: [square], advance: 60), count: 9), top: -70, bottom: 0)
        let done = expectation(description: "trail drawn")
        done.assertForOverFulfill = false
        var batch: MapLayers.Batch?
        let deps = MapLayers.Dependencies(fetch: { _, _, d in DispatchQueue.global().async { d(nil) }; return {} }, vectorUrl: { "vector://\($0)/\($1)/\($2)" },
                                          settings: { s }, plan: { _, _, _, _ in [] }, atlas: { l in LabelAtlas(l.map { LabelAtlas.Row(label: $0, width: 20, height: 20) }, 2048, 256, PixelStore(4), [], []) },
                                          nameFont: { font }, assets: Fixtures.assets, post: { DispatchQueue.global().async(execute: $0) })
        let m = try MapLayers(deps, memoryGB: 8)
        m.onBatch = { b in if b.lines.contains(where: { $0.lines > 0 }) && b.atlas.labels.contains(where: { $0.label.key.hasPrefix(MapLayerRules.TA_STOP) }) { batch = b; done.fulfill() } }
        m.teAraroa = trail
        // Wanaka at zoom 9.5: the trail, its food stops, and the painted name's band.
        m.update(MapLayers.ViewState(pose: CameraPose(longitude: 169.13, latitude: -44.70, zoom: 9.5, bearing: 0, pitch: 0, elevation: 0), width: 800, height: 1600, scale: 2))
        m.refresh()
        wait(for: [done], timeout: 20)
        let b = try XCTUnwrap(batch)
        // The trail's groups (z + 256) and the painted name's (z 400).
        let headers = b.lines.map { ByteReader($0.bytes).int(at: 0) }
        XCTAssertTrue(headers.contains { $0 >= 256 && $0 < 400 })
        XCTAssertTrue(headers.contains(400))
        m.close()
    }
}
