import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// LabelPlacementTest.kt: collision placement, importance first, hidden names take no space.
final class LabelPlacementTests: XCTestCase {
    private func label(_ key: String, _ priority: Double, circle: Bool = false, text: String? = nil, spacing: Float = 0) -> LabelAtlas.Row {
        var l = TopographyStyle.Label(point: VectorTile.Point(0, 0), text: circle ? "" : (text ?? key), size: 12, color: 0, priority: priority)
        l.circle = circle; l.key = key; l.spacing = spacing
        return LabelAtlas.Row(label: l, width: 80, height: 16)
    }
    private func atlas(_ rows: [LabelAtlas.Row]) -> LabelAtlas { LabelAtlas(rows, 1, 1, PixelStore(4), [0, 0, 0, 0], []) }
    private func placed(_ p: LabelPlacement, _ a: LabelAtlas, _ positions: [Float]) -> Set<String> {
        Set(LabelPlacement.decode(p.place(a, positions, 1000, 1000, 1)).map { a.labels[$0.index].label.key })
    }
    func testAHutNameBeatsARiverNameShownBeforeIt() {
        let p = LabelPlacement(), a = atlas([label("hut", 10), label("river", 65)])
        XCTAssertEqual(["river"], placed(p, a, [500, 500, 0, 505, 502, 1]))
        XCTAssertEqual(["hut"], placed(p, a, [500, 500, 1, 505, 502, 1]))
    }
    func testEquallyImportantNamesKeepTheirPlaces() {
        let p = LabelPlacement(), a = atlas([label("a", 60), label("b", 60)])
        XCTAssertEqual(["b"], placed(p, a, [500, 500, 0, 505, 502, 1]))
        XCTAssertEqual(["b"], placed(p, a, [500, 500, 1, 505, 502, 1]))
    }
    func testAPeakFromAnotherTileKeepsItsPlace() {
        func peak(_ key: String, _ text: String, _ x: Double) -> LabelAtlas.Row {
            var l = TopographyStyle.Label(point: VectorTile.Point(x, 0.6), text: text, size: 12, color: 0, priority: 60); l.key = key
            return LabelAtlas.Row(label: l, width: 80, height: 16)
        }
        let p = LabelPlacement()
        let coarse = atlas([peak("peaks:Mt Aspiring:1", "Mt Aspiring", 0.5), peak("peaks:Mt Avalanche:1", "Mt Avalanche", 0.5001)])
        XCTAssertEqual(["peaks:Mt Aspiring:1"], placed(p, coarse, [500, 500, 1, 505, 502, 0]))
        let fine = atlas([peak("peaks:Mt Avalanche:2", "Mt Avalanche", 0.5001), peak("peaks:Mt Aspiring:2", "Mt Aspiring", 0.5 + 7.5e-7)])
        XCTAssertEqual(["peaks:Mt Aspiring:2"], placed(p, fine, [505, 502, 1, 500, 500, 1]))
    }
    func testANameHiddenByTerrainTakesNoSpace() {
        let p = LabelPlacement(), a = atlas([label("peak behind ridge", 1), label("hut", 10), label("hut-dot", 100, circle: true)])
        XCTAssertEqual(["hut", "hut-dot"], placed(p, a, [500, 500, 0, 505, 502, 1, 505, 502, 1]))
        XCTAssertEqual(["peak behind ridge", "hut-dot"], placed(p, a, [500, 500, 1, 505, 502, 1, 505, 502, 1]))
    }
    func testARoadNameIsNotRepeatedCloserThanItsSpacing() {
        let p = LabelPlacement()
        let a = atlas([label("sh1", 35, text: "SH 80", spacing: 850), label("sh2", 35, text: "SH 80", spacing: 850),
                       label("sh3", 35, text: "SH 80", spacing: 850), label("river", 65, text: "Tasman River", spacing: 900)])
        XCTAssertEqual(["sh1", "sh3", "river"], placed(p, a, [100, 100, 1, 100, 400, 1, 100, 950, 1, 300, 250, 1]))
    }

    // ---- Names along curves (the Te Araroa name) ----
    private func curve(_ text: String, _ vertices: Int, size: Float = 16, glyphWidth: Float = 20) -> [LabelAtlas.Row] {
        var out: [LabelAtlas.Row] = []
        for i in 0..<vertices {
            var l = TopographyStyle.Label(point: VectorTile.Point(0.5 + Double(i) * 1e-3, 0.5), text: "", size: 1, color: 0, priority: 2)
            l.key = "name:v\(i)"; l.path = "name"; l.vertex = i
            out.append(LabelAtlas.Row(label: l, width: 9, height: 9))
        }
        for (k, ch) in text.enumerated() {
            var l = TopographyStyle.Label(point: VectorTile.Point(0.5, 0.5), text: String(ch), size: size, color: 0, priority: 2)
            l.key = "name:g\(k)"; l.path = "name"; l.glyph = k
            out.append(LabelAtlas.Row(label: l, width: glyphWidth + 8, height: size * 1.6))
        }
        return out
    }
    private func entries(_ p: LabelPlacement, _ a: LabelAtlas, _ positions: [Float], _ w: Int = 1000, _ h: Int = 1000) -> [LabelPlacement.Placed] {
        LabelPlacement.decode(p.place(a, positions, w, h, 1))
    }
    /// Vertex positions (x, y, visible) then the letters' shared anchor at (500, 500).
    private func positions(_ points: [(Float, Float)], _ letters: Int) -> [Float] {
        var out: [Float] = []
        for p in points { out += [p.0, p.1, 1] }
        for _ in 0..<letters { out += [500, 500, 1] }
        return out
    }
    func testLettersFollowAStraightLineInReadingOrderAboveIt() {
        let a = atlas(curve("Te Araroa", 5))
        let e = entries(LabelPlacement(), a, positions((0...4).map { (100 + Float($0) * 200, 600) }, 9))
        XCTAssertEqual(9, e.count)
        let centres = e.map { (500 + $0.x + a.labels[$0.index].width / 2, 500 + $0.y + a.labels[$0.index].height / 2) }
        for k in 1..<centres.count { XCTAssertGreaterThan(centres[k].0, centres[k - 1].0) }
        XCTAssertTrue(e.allSatisfy { abs($0.angle) < 1e-3 })
        XCTAssertEqual(500, (centres.first!.0 + centres.last!.0) / 2, accuracy: 2)
        XCTAssertTrue(centres.allSatisfy { $0.1 < 600 })
    }
    func testACurveDrawnLeftwardsIsReadFromItsOtherEnd() {
        let a = atlas(curve("Te Araroa", 5))
        let e = entries(LabelPlacement(), a, positions((0...4).map { (900 - Float($0) * 200, 600) }, 9))
        let xs = e.map { 500 + $0.x + a.labels[$0.index].width / 2 }
        for k in 1..<xs.count { XCTAssertGreaterThan(xs[k], xs[k - 1]) }
        XCTAssertTrue(e.allSatisfy { abs($0.angle) < 1e-3 })
    }
    func testLettersTurnWithTheCurve() {
        let pts: [(Float, Float)] = (0...20).map { let t = Float($0) / 20; return (100 + 800 * t, 600 - 200 * sin(t * Float.pi)) }
        let a = atlas(curve("Te Araroa", 21))
        let e = entries(LabelPlacement(), a, positions(pts, 9))
        XCTAssertEqual(9, e.count)
        XCTAssertLessThan(e.first!.angle, -0.05); XCTAssertGreaterThan(e.last!.angle, 0.05)
    }
    func testANameIsLeftOutWhereItDoesNotFitButStaysPaintedOnABend() {
        let a = atlas(curve("Te Araroa", 3))
        XCTAssertTrue(entries(LabelPlacement(), a, positions([(450, 600), (500, 600), (550, 600)], 9)).isEmpty)
        let b = atlas(curve("Te Araroa", 3))
        XCTAssertEqual(9, entries(LabelPlacement(), b, positions([(300, 600), (500, 600), (500, 400)], 9)).count)
    }
    func testACurvedNameIsLaidOutAgainFromItsWholeCurveKeepingOtherNames() {
        let rows = curve("Te Araroa", 5) + [label("town", 10)]
        let a = atlas(rows)
        let set = LabelPlacement.curves(a)!
        XCTAssertEqual(1, set.curves.count); XCTAssertEqual(5, set.curves[0].0.count); XCTAssertEqual(9, set.curves[0].1.count)
        let town = rows.count - 1
        var base = [LabelPlacement.Placed(index: town, x: -40, y: -8)]
        for k in 0..<9 { base.append(LabelPlacement.Placed(index: 5 + k, x: 999, y: 999)) }
        let out = LabelPlacement().withCurves(a, set, LabelPlacement.encode(base), { _, o in
            var w = ByteWriter(); for k in 0...4 { w.float(100 + Float(k) * 200); w.float(600); w.float(1) }; o = w.bytes; return 5
        }, 1000, 1000, 1)
        let e = LabelPlacement.decode(out)
        XCTAssertEqual(10, e.count); XCTAssertEqual(1, e.filter { $0.index == town }.count)
        let letters = e.filter { $0.index != town }
        XCTAssertEqual(9, letters.count); XCTAssertTrue(letters.allSatisfy { $0.x != 999 })
        let centres = letters.map { $0.x + a.labels[$0.index].width / 2 }
        XCTAssertEqual(0, (centres.first! + centres.last!) / 2, accuracy: 2)
    }
    func testACurvedNameStaysAtItsCurvesMiddleOnTheGroundWhateverIsOnScreen() {
        let a = atlas(curve("Te Araroa", 9))
        func middle(_ e: [LabelPlacement.Placed]) -> Float { let m = e.first { a.labels[$0.index].label.glyph == 4 }!; return 500 + m.x + a.labels[m.index].width / 2 }
        func centre(_ points: [(Float, Float)]) -> Float { let e = entries(LabelPlacement(), a, positions(points, 9), 2000, 1000); XCTAssertEqual(9, e.count); return middle(e) }
        XCTAssertEqual(900, centre((0...8).map { (100 + Float($0) * 200, 600) }), accuracy: 2)
        let xs: [Float] = [100, 400, 700, 1000, 1300, 1450, 1600, 1750, 1900]
        XCTAssertEqual(1300, centre(xs.map { ($0, 600) }), accuracy: 2)
        var p = positions(xs.map { ($0, 600) }, 9)
        for k in 0...1 { p[k * 3 + 2] = 0 }
        XCTAssertEqual(1300, middle(entries(LabelPlacement(), a, p, 2000, 1000)), accuracy: 2)
    }
    func testOtherNamesGiveWayToACurvedName() {
        let rows = curve("Te Araroa", 5) + [label("town", 10)]
        let a = atlas(rows)
        let pos = positions((0...4).map { (100 + Float($0) * 200, 600) }, 9) + [500, 585, 1]
        let keys = entries(LabelPlacement(), a, pos).map { a.labels[$0.index].label.key }
        XCTAssertFalse(keys.contains("town")); XCTAssertEqual(9, keys.count)
    }
}

/// PaintedNameTest.kt.
final class PaintedNameTests: XCTestCase {
    private func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, clockwise: Bool = true) -> [[Double]] {
        clockwise ? [[x0, y0], [x1, y0], [x1, y1], [x0, y1]] : [[x0, y0], [x0, y1], [x1, y1], [x1, y0]]
    }
    private func same(_ a: [(Double, Double)], _ b: [(Double, Double)]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 } }
    func testALettersRowsFillItsInsideAndLeaveItsHoles() {
        let o = [square(0, 0, 10, 10), square(3, 3, 7, 7, clockwise: false)]
        XCTAssertTrue(same([(0, 10)], PaintedName.spans(o, 1)))
        XCTAssertTrue(same([(0, 3), (7, 10)], PaintedName.spans(o, 5)))
        XCTAssertTrue(PaintedName.spans(o, 11).isEmpty)
        let x = [square(0, 0, 6, 10), square(4, 0, 10, 10)]
        XCTAssertTrue(same([(0, 10)], PaintedName.spans(x, 5)))
    }
    func testANameTurnsOnlyOnceClearlyUpsideDown() {
        let east = (1.0, 0.0)
        XCTAssertFalse(PaintedName.reversed(east, 0, nil))
        XCTAssertTrue(PaintedName.reversed(east, 180, nil))
        let south = (0.0, 1.0)
        XCTAssertFalse(PaintedName.reversed(south, 0, false))
        XCTAssertTrue(PaintedName.reversed(south, 0, true))
        XCTAssertFalse(PaintedName.reversed(south, 90, true))
        XCTAssertFalse(PaintedName.reversed(south, -5, false))
        XCTAssertTrue(PaintedName.reversed(south, -20, false))
    }
    func testLettersArePaintedAsHalosThenFillsAlongTheCurve() {
        // One square "letter" 70 units tall: its outline twice (halo, edge) and fill rows.
        let font = PaintedName.Font(glyphs: [PaintedName.Glyph(contours: [square(0, -70, 50, 0)], advance: 60)], top: -70, bottom: 0)
        let curve = [VectorTile.Point(0.4, 0.5), VectorTile.Point(0.6, 0.5)]
        let lines = PaintedName.lines(font, curve, 0.01, false, 0, 1, 2, 7)
        XCTAssertEqual(lines.first!.color, 2); XCTAssertEqual(lines.first!.order, 7)
        XCTAssertEqual(lines.filter { $0.color == 1 }.count, 1 + 28)
        // Centred on the curve's middle, the ink 0.01 tall.
        let ys = lines.flatMap { $0.points.map { $0.y } }, xs = lines.flatMap { $0.points.map { $0.x } }
        XCTAssertEqual(ys.max()! - ys.min()!, 0.01, accuracy: 1e-9)
        XCTAssertEqual((xs.max()! + xs.min()!) / 2, 0.5, accuracy: 1e-3)
    }
}

/// LinePacketTest.kt: empty tiles are empty bodies, held tiles references.
final class LinePacketTests: XCTestCase {
    private let clip = [0.1, 0.1, 0.2, 0.2]
    private func lengths(_ groups: [LineGroup], _ held: Set<Int64>) -> [Int32] {
        let p = LineGroup.packet(groups, held), r = ByteReader(p)
        let n = Int(r.int(at: 0)); var at = 4; var out: [Int32] = []
        for _ in 0..<n { let len = r.int(at: at + 56); out.append(len); at += 60 + (len == LineGroup.REFERENCE ? 0 : Int(len)) }
        XCTAssertEqual(p.count, at)
        return out
    }
    func testEmptyTilesAreEmptyBodiesAndHeldTilesAreReferences() throws {
        let empty = try LineGroup.pack(14, 1, 2, clip, [])
        let line = try LineGroup.pack(14, 1, 3, clip, [TopographyStyle.Line(points: [VectorTile.Point(0.12, 0.12), VectorTile.Point(0.18, 0.18)], color: Int32(bitPattern: 0xff00ff00), width: 2, dash: 0, gap: 0, order: 0)])
        XCTAssertEqual([0, Int32(line.bytes.count - 48)], lengths([empty, line], []))
        XCTAssertEqual([LineGroup.REFERENCE, LineGroup.REFERENCE], lengths([empty, line], [empty.id, line.id]))
    }
}

/// StaleLeaseTest, TopoZoomTest, RouteAlongTracksTest.longLegsReadCoarserTiles,
/// DocPhotosTest.trackFoundUnderDocsName and TrackLabelsTest.TrackFollowTest.
final class MapLayerRulesTests: XCTestCase {
    func testOnlyDownloadsOutstandingTwentySecondsAreReleased() {
        let a = TileId(14, 1, 1), b = TileId(14, 1, 2)
        let started: [TileId: Int64] = [a: 1_000, b: 15_000]
        XCTAssertEqual([a], MapLayerRules.staleLeases(started, 21_000))
        XCTAssertEqual([], MapLayerRules.staleLeases(started, 20_999))
        XCTAssertEqual([a, b], MapLayerRules.staleLeases(started, 35_000))
    }
    func testClosestTopoZoomUsesZ17TilesNotZ18() {
        let pose = CameraPose(longitude: 170.1415, latitude: -43.5950, zoom: 16, bearing: 0, pitch: 0, elevation: 0)
        let tiles = FlatSelection.plan(400, 800, pose, 128, 128, TOPO_MAX_ZOOM, roundZoom: true)!
        XCTAssertFalse(tiles.isEmpty); XCTAssertTrue(tiles.allSatisfy { $0.z == 17 })
        let uncapped = FlatSelection.plan(400, 800, pose, 128, 512, 18, roundZoom: true)!
        XCTAssertTrue(uncapped.allSatisfy { $0.z == 18 })
        XCTAssertLessThan(tiles.count * 2, uncapped.count)
    }
    func testTopoSwitchesToFinerTilesOneZoomLaterAndStillReachesZ17() {
        func zoomAt(_ camera: Double) -> Int {
            FlatSelection.plan(400, 800, CameraPose(longitude: 170.1415, latitude: -43.5950, zoom: camera, bearing: 0, pitch: 0, elevation: 0), TOPO_TARGET_PX, 512, TOPO_MAX_ZOOM, roundZoom: true)!.map { $0.z }.max()!
        }
        XCTAssertEqual(13, zoomAt(12)); XCTAssertEqual(13, zoomAt(12.4)); XCTAssertEqual(14, zoomAt(12.6))
        XCTAssertEqual(17, zoomAt(16))
    }
    func testLongLegsReadCoarserTiles() {
        let a = Coordinate(169.0, -44.5)
        func b(_ km: Double) -> Coordinate { Coordinate(169.0 + km * 1000 / (111_320.0 * cos(-44.5 * 0.017453292519943295)), -44.5 + km * 1000 / 111_320.0) }
        XCTAssertEqual(14, MapLayerRules.areaZoom([a, b(3)], 1000, MapLayerRules.FOLLOW_ZOOMS))
        XCTAssertEqual(13, MapLayerRules.areaZoom([a, b(25)], 3000, MapLayerRules.FOLLOW_ZOOMS))
        XCTAssertEqual(12, MapLayerRules.areaZoom([a, b(50)], 3000, MapLayerRules.FOLLOW_ZOOMS))
        XCTAssertNil(MapLayerRules.areaZoom([a, b(300)], 3000, MapLayerRules.FOLLOW_ZOOMS))
    }
    func testTrackFoundUnderDocsName() {
        let id = TileId(14, 16081, 11753), b = id.bounds
        let path = [VectorTile.Point(b[0] + (b[2] - b[0]) * 0.2, b[1] + (b[3] - b[1]) * 0.5), VectorTile.Point(b[0] + (b[2] - b[0]) * 0.6, b[1] + (b[3] - b[1]) * 0.5)]
        let f = VectorTile.Feature(layer: "streets", id: 1, type: 2, properties: ["kind": "track", "name": "Mt Iron Track"], paths: [path])
        XCTAssertEqual(1, MapLayerRules.trackPieces(id, [f], "Mount Iron Track").0.count)
        XCTAssertEqual(0, MapLayerRules.trackPieces(id, [f], "Mount Iron Summit Track").0.count)
    }
    private func follow(_ name: String, _ at: Coordinate) throws -> [Coordinate] {
        var tiles: [TileId: [VectorTile.Feature]] = [:]
        for f in try FileManager.default.contentsOfDirectory(at: Fixtures.fixtures.appendingPathComponent("tracks"), includingPropertiesForKeys: nil) {
            let p = f.deletingPathExtension().lastPathComponent.ksplit("-").map { Int($0)! }
            tiles[TileId(p[0], p[1], p[2])] = try VectorTile.decode([UInt8](Data(contentsOf: f)), p[0], p[1], p[2], ["streets"])
        }
        let n = Double(1 << 14)
        let start = TileId(14, Int(floor((at.longitude + 180) / 360 * n)), Int(floor(CameraMath.mercatorY(at.latitude) * n)))
        var queued: Set<TileId> = [start], pending = [start], pieces: [[VectorTile.Point]] = []
        while !pending.isEmpty {
            let id = pending.removeFirst()
            guard let features = tiles[id] else { continue }
            let (parts, next) = MapLayerRules.trackPieces(id, features, name)
            pieces += parts
            for t in next where queued.insert(t).inserted { pending.append(t) }
        }
        return DocTracks.chain(pieces.map { $0.map(MapLayerRules.lonLat) }, at, 25.0)
    }
    func testFollowsTheTrackAcrossTilesIntoOneLine() throws {
        let line = try follow("Roys Peak Track", Coordinate(169.0597, -44.6825))
        let length = DocTracks.length(line)
        XCTAssertTrue((6500.0...9000.0).contains(length), "one continuous line of \(length) m")
        for k in 1..<line.count { XCTAssertLessThan(DocTracks.meters(line[k - 1], line[k]), 200) }
    }
    func testOtherNamesAreNotFollowed() throws {
        XCTAssertTrue(try follow("No Such Track", Coordinate(169.0597, -44.6825)).isEmpty)
    }
    func testLayerCoverBridgesZoomChanges() {
        let parent = TileId(13, 10, 20), child = TileId(14, 20, 40), other = TileId(14, 21, 41)
        // A wanted tile not loaded: its loaded parent stands in, clipped to the wanted tile.
        XCTAssertEqual([LayerCover.Patch(parent, child)], LayerCover.display([child], [parent]))
        // A wanted parent not loaded: its loaded children, styled at the parent's zoom.
        XCTAssertEqual([LayerCover.Patch(child, child, 13), LayerCover.Patch(other, other, 13)], LayerCover.display([parent], [child, other]))
    }
    func testSimplifyKeepsEndsAndCorners() {
        let pts = [VectorTile.Point(0, 0), VectorTile.Point(1, 0.001), VectorTile.Point(2, 0), VectorTile.Point(2, 2)]
        XCTAssertEqual([VectorTile.Point(0, 0), VectorTile.Point(2, 0), VectorTile.Point(2, 2)], MapLayerRules.simplify(pts, 0.01))
    }
}
