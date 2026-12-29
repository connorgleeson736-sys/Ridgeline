import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// Offline downloads: painted areas, stored detail, Te Araroa corridors and page frames
/// (PaintedAreaTest, CacheCoverageTest, TeAraroaOfflineTest and RegionFrameTest).
final class OfflineTests: XCTestCase {
    private let cell = 1.0 / Double(PaintedArea.GRID)
    // Mount Cook village area, in Mercator.
    private let mx = (170.1 + 180) / 360, my = CameraMath.mercatorY(-43.73)

    func testStrokesPaintOverwriteEraseAndUndo() {
        let a = PaintedArea()
        a.begin(); a.dab(mx, my, cell * 3, 0); a.end()
        let painted = a.size; XCTAssertTrue((20...40).contains(painted), "\(painted)")
        a.begin(); a.dab(mx, my, cell * 1.2, 3); a.end()
        XCTAssertEqual(painted, a.size); XCTAssertTrue((3...9).contains(a.snapshot().values.filter { $0 == 3 }.count))
        a.begin(); a.dab(mx, my, cell * 1.2, -1); a.end()
        XCTAssertTrue(a.size < painted)
        XCTAssertTrue(a.undo()); XCTAssertEqual(painted, a.size)
        XCTAssertTrue(a.undo()); XCTAssertTrue(a.snapshot().values.allSatisfy { $0 == 0 })
        XCTAssertTrue(a.undo()); XCTAssertTrue(a.isEmpty()); XCTAssertFalse(a.undo())
    }
    func testACancelledStrokeLeavesNoTraceAndATinyBrushStillPaints() {
        let a = PaintedArea()
        a.begin(); a.dab(mx, my, cell * 5, 2); a.cancel()
        XCTAssertTrue(a.isEmpty()); XCTAssertFalse(a.canUndo())
        a.begin(); a.dab(mx, my, cell * 0.01, 2); a.end(); XCTAssertEqual(1, a.size)
    }
    func testTilesCoverEveryPaintedCellDownToItsDetail() {
        let a = PaintedArea(); a.begin(); a.dab(mx, my, cell * 0.01, 5); a.end()
        let tiles = a.tiles()
        XCTAssertEqual(17 + 4 + 16, tiles.count)
        var zooms: [Int] = []; for t in tiles where !zooms.contains(t.z) { zooms.append(t.z) }
        XCTAssertEqual(Array(0...18), zooms)
        let c = tiles.first { $0.z == 16 }!
        XCTAssertEqual(Set([[c.x * 2, c.y * 2], [c.x * 2 + 1, c.y * 2], [c.x * 2, c.y * 2 + 1], [c.x * 2 + 1, c.y * 2 + 1]]), Set(tiles.filter { $0.z == 17 }.map { [$0.x, $0.y] }))
        let b = PaintedArea(); b.begin(); b.dab(mx, my, cell * 3, 0); b.end()
        XCTAssertTrue(b.tiles().allSatisfy { $0.z <= 13 }); XCTAssertTrue(b.tiles().filter { $0.z == 13 }.count <= 4)
    }
    func testEncodeRoundTripsAndRejectsGarbage() {
        let a = PaintedArea(); a.begin(); a.dab(mx, my, cell * 6, 1); a.dab(mx + cell * 20, my, cell * 2, 3); a.end()
        let text = a.encode()
        XCTAssertEqual(a.snapshot(), PaintedArea.decode(text))
        // Keys above 2^31 (y ≥ 32,768: all of New Zealand) survive the round trip.
        XCTAssertTrue(a.snapshot().keys.allSatisfy { $0 > Int(Int32.max) })
        XCTAssertNil(PaintedArea.decode("not base64 gzip"))
        #if canImport(Compression)
        XCTAssertTrue(text.count < a.size * 3)
        #endif
    }
    func testGzipReadsEveryBlockTypeAndChecksItsSums() {
        let raw = [UInt8]((0..<256).map { UInt8($0) }) + [UInt8](repeating: 9, count: 3000) + Array("hello hello hello hello".utf8)
        // Stored blocks (this deflater off Apple platforms) and fixed/dynamic Huffman
        // blocks (zlib's output: gzip -9 of the same bytes, as java.util.zip writes).
        XCTAssertEqual(raw, Gzip.decompress(Gzip.compress(raw)))
        XCTAssertEqual(Data(raw), Inflate.raw(Gzip.stored(raw)))
        XCTAssertEqual(Array("hello hello hello".utf8), Gzip.decompress([UInt8](Data(base64Encoded: "H4sIAAAAAAAC/8tIzcnJV8hAkACAiPnlEQAAAA==")!)))
        let dynamic = Data(base64Encoded: OfflineTests.zlibSample)!
        let out = Gzip.decompress([UInt8](dynamic))
        XCTAssertEqual(out.map { $0.count }, OfflineTests.zlibSampleSize)
        XCTAssertEqual(out.map { Gzip.crc32($0) }, OfflineTests.zlibSampleCrc)
        var bad = [UInt8](dynamic); bad[bad.count - 6] ^= 1
        XCTAssertNil(Gzip.decompress(bad))
    }
    func testCorridorFollowsARouteAsOneUndoableStroke() {
        let a = PaintedArea()
        a.corridor([Coordinate(170.10, -43.73), Coordinate(170.14, -43.70), Coordinate(170.18, -43.69)], 500.0, 2)
        XCTAssertTrue((30...120).contains(a.size), "\(a.size) cells"); XCTAssertTrue(a.snapshot().values.allSatisfy { $0 == 2 })
        let b = a.bounds()!; XCTAssertTrue(b.west < 170.10 && b.east > 170.18 && b.south < -43.73 && b.north > -43.69)
        XCTAssertTrue(a.undo()); XCTAssertTrue(a.isEmpty())
    }
    func testARoutePaintedAgainTakesTheNewColour() {
        let line = [Coordinate(170.10, -43.73), Coordinate(170.13, -43.71)]
        let keys = PaintedArea.corridorKeys(line, 1000.0)
        let a = PaintedArea(); a.corridor(line, 1000.0, 1)
        XCTAssertEqual(keys, Set(a.snapshot().keys))
        a.begin(); a.dab(mx, my, cell * 1.2, 3); let brushed = a.openKeys(); a.end()
        XCTAssertFalse(brushed.isEmpty)
        a.corridor(line, 1000.0, 0)
        let cells = a.snapshot()
        XCTAssertTrue(keys.allSatisfy { cells[$0] == 0 })
        XCTAssertTrue(a.undo()); XCTAssertTrue(brushed.allSatisfy { a.detailAt($0) == 3 }); XCTAssertTrue(keys.subtracting(brushed).allSatisfy { a.detailAt($0) == 1 })
    }
    func testStoredZoomsMapToTheSamePaintColours() {
        XCTAssertEqual(-1, PaintedArea.detailForZoom(12)); XCTAssertEqual(0, PaintedArea.detailForZoom(13))
        for z in 13...18 { XCTAssertEqual(z, PaintedArea.DETAILS[PaintedArea.detailForZoom(z)]) }
        XCTAssertEqual(5, PaintedArea.detailForZoom(19))
    }
    func testFourDetailsAreOfferedAndOlderOnesTakeTheirNames() {
        XCTAssertEqual(["Overview", "Standard", "Detailed", "Maximum"], PaintedArea.CHOICES.map { PaintedArea.NAMES[$0] })
        XCTAssertEqual([14, 16, 17, 18], PaintedArea.CHOICES.map { PaintedArea.DETAILS[$0] })
        XCTAssertEqual([1, 1, 3, 3, 4, 5], PaintedArea.DETAILS.indices.map { PaintedArea.choice($0) })
    }
    /// Areas saved by 1.0.4 and earlier (version 1: zooms 13, 14, 15, 17) keep exactly the zooms they were saved at.
    func testAnAreaSavedBeforeKeepsItsZooms() {
        let old = PaintedArea.decode("H4sIAAAAAAAC/2Nk5GJcw8T4YRELEysjAObPCzsNAAAA")
        XCTAssertEqual([10: 13, 300: 14, 70000: 15, 5: 17, 6: 17], old?.mapValues { PaintedArea.DETAILS[$0] })
        XCTAssertEqual(old, old.flatMap { PaintedArea.decode(PaintedArea.encode($0)) })
    }

    func testParsesCachedImageryUrls() {
        XCTAssertTrue(CacheCoverage.parse("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/15/32315/20825.webp?api=k")! == (15, 32315, 20825))
        XCTAssertTrue(CacheCoverage.parse("https://basemaps.linz.govt.nz/v1/tiles/topo-raster/WebMercatorQuad/14/1/2.webp?api=k")! == (14, 1, 2))
        XCTAssertTrue(CacheCoverage.parse("https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/16/300/700")! == (16, 700, 300))
        XCTAssertNil(CacheCoverage.parse("https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/12/1/2.png?api=k"))
    }
    func testFinestStoredZoomWinsAndRegionsCount() {
        let c = CacheCoverage(); let mx = 0.97, my = 0.63
        XCTAssertEqual(-1, c.level(mx, my))
        c.addTile(12, Int(mx * 4096), Int(my * 4096)); XCTAssertEqual(12, c.level(mx, my))
        c.addTile(16, Int(mx * 65536), Int(my * 65536)); XCTAssertEqual(16, c.level(mx, my))
        let lon = mx * 360 - 180, lat = CameraMath.latitude(my)
        c.addRegion(GeoBounds(lon - 0.01, lat - 0.01, lon + 0.01, lat + 0.01), 17); XCTAssertEqual(17, c.level(mx, my))
        XCTAssertEqual(-1, c.level(mx + 0.01, my))
    }
    func testColoursRunFromRedToGreen() {
        func rgb(_ z: Int) -> (Int, Int, Int) { let c = CacheCoverage.color(z); return (Int(c >> 16 & 255), Int(c >> 8 & 255), Int(c & 255)) }
        let red = rgb(-1), mid = rgb(13), green = rgb(17)
        XCTAssertTrue(red.0 > 200 && red.1 < 60)
        XCTAssertTrue(green.1 > 200 && green.0 < 60)
        XCTAssertTrue(mid.0 > 150 && mid.1 > 100)
        let greens = (10...17).map { rgb($0).1 }
        XCTAssertTrue(zip(greens, greens.dropFirst()).allSatisfy { $0.1 >= $0.0 })
        XCTAssertEqual(CacheCoverage.SIZE * CacheCoverage.SIZE * 4, CacheCoverage().grid(0.97, 0.63, 0.001).count)
    }

    private static let d = try! TeAraroa.parse(String(decoding: try! Fixtures.asset("te-araroa/te-araroa.json"), as: UTF8.self))
    func testASectionsCorridorIsDetailedNearTheTrailAndOverviewAroundIt() {
        let d = OfflineTests.d, s = d.bySlug["cape-reinga-to-ahipara"]!
        let cells = TeAraroaOffline.cells(d, [s], 2)
        XCTAssertTrue(cells.values.contains(2)); XCTAssertTrue(cells.values.contains(0))
        for (i, p) in d.line(s).enumerated() where i % 20 == 0 {
            let x = Int(floor((p.longitude + 180) / 360 * Double(PaintedArea.GRID))), y = Int(floor(CameraMath.mercatorY(p.latitude) * Double(PaintedArea.GRID)))
            XCTAssertEqual(2, cells[PaintedArea.key(x, y)])
        }
        XCTAssertTrue(cells.values.filter { $0 == 0 }.count > cells.values.filter { $0 == 2 }.count)
    }
    func testBypassesBesideTheChosenSectionsComeToo() {
        let d = OfflineTests.d, opt = d.options.first!
        let main = d.mains.first { s in min(opt.to, s.to) - max(opt.from, s.from) > 0.3 }!
        XCTAssertTrue(TeAraroaOffline.withBypasses(d, [main]).contains { $0.slug == opt.slug })
        let second = d.mains.sortedBy { $0.from }[1]
        XCTAssertEqual(5, TeAraroaOffline.following(d, second, 5, false).count)
        XCTAssertEqual(second.slug, TeAraroaOffline.following(d, second, 5, true).first?.slug)
        XCTAssertTrue(TeAraroaOffline.following(d, second, 5, true).count <= 2)
    }
    func testAnIslandFitsOneDownloadAtDetailedMapDetail() {
        let d = OfflineTests.d
        for island in ["NI", "SI"] {
            let sections = TeAraroaOffline.withBypasses(d, TeAraroaOffline.island(d, island))
            let tiles = PaintedArea.tilesOf(TeAraroaOffline.cells(d, sections, 1)).count
            XCTAssertTrue(tiles <= 60_000, "\(island): \(tiles) tiles")
        }
    }
    /// TeAraroaOfflineTest.theTrailAsLegsBetweenFoodStops, ported.
    func testTheTrailAsLegsBetweenFoodStops() {
        let d = OfflineTests.d
        let legs = TeAraroaOffline.legs(d)
        XCTAssertEqual(0.0, legs.first!.start, accuracy: 0.001); XCTAssertEqual(d.total, legs.last!.end, accuracy: 0.001)
        for i in 1..<legs.count where legs[i].island == legs[i - 1].island { XCTAssertEqual(legs[i - 1].end, legs[i].start, accuracy: 0.001) }
        XCTAssertEqual("Wellington", legs.last { $0.island == "NI" }?.to); XCTAssertEqual("Ship Cove", legs.first { $0.island == "SI" }?.from)
        XCTAssertEqual(legs.map { $0.island }, legs.map { $0.island }.sorted())
        let short = legs.filter { $0.days.1 <= TeAraroaOffline.SHORT_LEG_DAYS }
        XCTAssertTrue(short.count <= 2, "short legs: \(short.map { $0.from + " → " + $0.to })")
        for l in legs {
            XCTAssertTrue(TeAraroaOffline.legTiles(d, [l], TeAraroaOffline.CHOICES.last!) <= 60_000)
            XCTAssertTrue(TeAraroaOffline.legLine(d, l).count >= 2)
        }
        let si = legs.filter { $0.island == "SI" }
        let parts = TeAraroaOffline.legParts(d, si, 4, 60_000)
        XCTAssertEqual(si.map { $0.key }, parts.flatMap { $0 }.map { $0.key })
        for part in parts { XCTAssertTrue(TeAraroaOffline.legTiles(d, part, 4) <= 60_000) }
    }
    func testA4PortraitAndLandscapeHaveThePaperShape() {
        let ratio = 210.0 / 297.0
        let f = PageFrame.pageFrame("A4", false, 400, 800)
        let frameW = min(400 * 0.84, 800 * 0.84 * ratio)
        XCTAssertEqual(0.5 - frameW / 400 / 2, f[0], accuracy: 1e-9); XCTAssertEqual(0.5 + frameW / 400 / 2, f[2], accuracy: 1e-9)
        XCTAssertEqual((f[2] - f[0]) * 400 / ((f[3] - f[1]) * 800), ratio, accuracy: 1e-9)
        let l = PageFrame.pageFrame("A4", true, 400, 800)
        XCTAssertEqual(1 / ratio, (l[2] - l[0]) * 400 / ((l[3] - l[1]) * 800), accuracy: 1e-9)
        XCTAssertEqual(5, PageFrame.PAPER.count)
    }
    /// Python's gzip -9 (zlib, as java.util.zip) of 3,000 random walking words: dynamic Huffman blocks.
    static let zlibSample = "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"
    static let zlibSampleSize: Int? = 18271
    static let zlibSampleCrc: UInt32? = 1134254141
}

/// Printing: print plans and pages (PrintMapTest, PdfLayoutTest).
final class PrintPlanningTests: XCTestCase {
    private let area = GeoBounds(170.05, -43.70, 170.20, -43.56)
    func testA4MapReachesPrintResolutionWithinTheTileBudget() throws {
        let mapWidthPt = 595.0 - 60
        let plan = try PrintPlan.plan(area, mapWidthPt, TOPO_MAX_ZOOM)
        XCTAssertTrue(Double(plan.width) / (mapWidthPt / 72) >= 150)
        XCTAssertTrue(plan.tiles.count <= 480); XCTAssertTrue(plan.zoom <= TOPO_MAX_ZOOM)
        XCTAssertTrue(Double(plan.width) <= (plan.x1 - plan.x0) * 256 * Double(1 << plan.zoom) + 1)
        XCTAssertEqual((plan.y1 - plan.y0) / (plan.x1 - plan.x0), Double(plan.height) / Double(plan.width), accuracy: 0.01)
        let n = Double(1 << plan.zoom)
        XCTAssertTrue(plan.tiles.allSatisfy { Double($0.x + 1) / n > plan.x0 && Double($0.x) / n < plan.x1 && Double($0.y + 1) / n > plan.y0 && Double($0.y) / n < plan.y1 })
    }
    func testHugeAreasDropZoomToStayWithinBudget() throws {
        let plan = try PrintPlan.plan(GeoBounds(168.0, -46.0, 172.0, -42.0), 535.0, 19)
        XCTAssertTrue(plan.tiles.count <= 480); XCTAssertTrue(plan.width * plan.height <= 12_000_000)
    }
    func testTheFrameHasTheShapeOfTheWholePage() {
        for (paper, _) in PageFrame.PAPER { for landscape in [false, true] {
            let (w, h) = PrintPlan.pageSize(paper, landscape), f = PageFrame.pageFrame(paper, landscape, 1000, 1000)
            XCTAssertEqual(Double(w) / Double(h), (f[2] - f[0]) / (f[3] - f[1]), accuracy: 0.01)
        } }
        XCTAssertTrue(PrintPlan.pageSize("A4", false) == (595, 842)); XCTAssertTrue(PrintPlan.pageSize("A4", true) == (842, 595))
    }
    func testPdfMapsAre400DpiInPiecesThatCoverEveryPixelAndTile() throws {
        let mapWidthPt = 595.0
        let plan = try PrintPlan.plan(area, mapWidthPt, 19, dpi: PrintPlan.PDF_DPI, maxTiles: 1600, maxPixels: 64_000_000)
        XCTAssertGreaterThanOrEqual(Double(plan.width) / (mapWidthPt / 72), 399)
        let chunks = PrintPlan.chunks(plan)
        XCTAssertGreaterThan(chunks.count, 1)
        var covered = [Bool](repeating: false, count: plan.width * plan.height)
        let n = Double(1 << plan.zoom)
        for c in chunks {
            XCTAssertLessThanOrEqual(c.width, PrintPlan.CHUNK_TILES * 256 + PrintPlan.OVERLAP + 1)
            for y in c.top..<c.bottom { for x in c.left..<c.right { covered[y * plan.width + x] = true } }
            func mx(_ p: Int) -> Double { plan.x0 + Double(p) / Double(plan.width) * (plan.x1 - plan.x0) }
            func my(_ p: Int) -> Double { plan.y0 + Double(p) / Double(plan.height) * (plan.y1 - plan.y0) }
            for (x, y) in [(c.left, c.top), (c.right - 1, c.bottom - 1)] {
                XCTAssertTrue(c.tiles.contains { Int(floor(mx(x) * n)) == $0.x && Int(floor(my(y) * n)) == $0.y })
            }
        }
        XCTAssertFalse(covered.contains(false))
        XCTAssertEqual(Set(plan.tiles), Set(chunks.flatMap { $0.tiles }))
    }
    func testScaleBarUsesRoundDistances() {
        XCTAssertEqual(2.0, PrintPlan.scaleKm(3.4), accuracy: 1e-9); XCTAssertEqual(5.0, PrintPlan.scaleKm(7.0), accuracy: 1e-9)
        XCTAssertEqual(0.5, PrintPlan.scaleKm(0.6), accuracy: 1e-9); XCTAssertEqual(10.0, PrintPlan.scaleKm(12.0), accuracy: 1e-9)
        XCTAssertEqual(0.0, PrintPlan.scaleKm(0.0))
    }
}
