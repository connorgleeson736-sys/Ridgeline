import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// RouteControllerTest, RouteBlobTest, RouteProfileTest and GestureMotionTest, ported.
final class RouteControllerTests: XCTestCase {
    final class Memory: RouteStorage {
        private let lock = NSLock()
        var values: [(String, SavedRoute)] = []
        var calls = 0, fail = false
        var entered: DispatchSemaphore?, release: DispatchSemaphore?
        func summaries() throws -> [RouteSummary] { lock.lock(); defer { lock.unlock() }; return values.reversed().map { $0.1.summary } }
        func load(_ id: String) throws -> SavedRoute? { lock.lock(); defer { lock.unlock() }; return values.first { $0.0 == id }?.1 }
        func save(_ id: String?, _ name: String, _ points: [Coordinate], now: Int64, shape: [Bool]) throws -> RouteSummary {
            lock.lock(); calls += 1; let e = entered, r = release; lock.unlock()
            e?.signal(); _ = r?.wait(timeout: .now() + 3)
            lock.lock(); defer { lock.unlock() }
            if fail { fail = false; throw NSError(domain: "storage", code: 1) }
            let key = id ?? UUID().uuidString
            if !values.contains(where: { $0.0 == key }) && values.count >= 50 { throw RouteLimitError() }
            let row = RouteSummary(id: key, name: name.ktrim.ifEmpty("Untitled route"), pointCount: points.count, lengthMeters: NativeGeo.length(points), updatedMillis: now)
            let saved = SavedRoute(summary: row, points: points, shape: shape)
            if let i = values.firstIndex(where: { $0.0 == key }) { values[i].1 = saved } else { values.append((key, saved)) }
            return row
        }
        func rename(_ id: String, _ name: String, now: Int64) throws -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard let i = values.firstIndex(where: { $0.0 == id }) else { return false }
            let o = values[i].1.summary
            values[i].1 = SavedRoute(summary: RouteSummary(id: o.id, name: name, pointCount: o.pointCount, lengthMeters: o.lengthMeters, updatedMillis: now), points: values[i].1.points, shape: values[i].1.shape)
            return true
        }
        func delete(_ id: String) throws -> Bool { lock.lock(); defer { lock.unlock() }; let n = values.count; values.removeAll { $0.0 == id }; return values.count != n }
        func close() {}
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
    }
    final class Fixture {
        let storage: Memory
        private let lock = NSLock()
        private var queue: [() -> Void] = []
        var controller: RouteController!
        init(_ storage: Memory = Memory()) {
            self.storage = storage
            controller = RouteController(storage, deliver: { [unowned self] f in self.lock.lock(); self.queue.append(f); self.lock.unlock() })
            until { self.controller.state.loaded }
            controller.newRoute()
            until { self.controller.state.drawing }
        }
        func until(_ test: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let end = Date().addingTimeInterval(5)
            while !test() {
                if Date() > end { XCTFail("Timed out: \(controller.state)", file: file, line: line); return }
                lock.lock(); let next = queue.isEmpty ? nil : queue.removeFirst(); lock.unlock()
                if let f = next { f() } else { Thread.sleep(forTimeInterval: 0.01) }
            }
        }
        func saved() { until { self.controller.state.saveState == .saved } }
        func close() { storage.release?.signal(); controller.close() }
    }
    private let a = Coordinate(170.0, -43.0), b = Coordinate(170.01, -43.01)
    func testEditsDuringFirstSaveProduceOneRowWithLatestGeometry() throws {
        let f = Fixture(); defer { f.close() }
        f.storage.entered = DispatchSemaphore(value: 0); f.storage.release = DispatchSemaphore(value: 0)
        f.controller.append(a)
        XCTAssertEqual(.success, f.storage.entered!.wait(timeout: .now() + 2))
        let key = f.controller.state.id
        f.controller.append(b); f.storage.release!.signal(); f.saved()
        XCTAssertEqual(1, try f.storage.summaries().count); XCTAssertEqual(key, f.controller.state.id); XCTAssertEqual([a, b], try f.storage.load(key!)!.points)
    }
    func testFailedAutosavePreventsNavigationAndRetryPreservesEdits() throws {
        let f = Fixture(); defer { f.close() }
        f.controller.append(a); f.saved(); f.storage.fail = true; f.controller.name("Changed name"); f.controller.newRoute()
        f.until { !f.controller.state.busy && f.controller.state.saveState == .error }
        XCTAssertEqual([a], f.controller.state.points); XCTAssertEqual("Changed name", f.controller.state.name)
        f.controller.newRoute(); f.until { f.controller.state.points.isEmpty && f.controller.state.drawing }
        XCTAssertEqual(["Changed name"], try f.storage.summaries().map { $0.name })
    }
    func testDragPreviewsDoNotWriteAndOneUndoRestoresPersistedGeometry() throws {
        let f = Fixture(); defer { f.close() }
        f.controller.append(a); f.controller.append(b); f.saved()
        let before = f.storage.callCount
        XCTAssertTrue(f.controller.beginDrag(1))
        for i in 0..<20 { f.controller.previewDrag(Coordinate(170.02 + Double(i) * 0.00001, -43.02)) }
        XCTAssertEqual(before, f.storage.callCount)
        f.controller.finishDrag(); f.saved(); XCTAssertEqual(before + 1, f.storage.callCount); XCTAssertTrue(f.controller.state.canUndo)
        f.controller.undo(); f.saved(); XCTAssertEqual([a, b], try f.storage.load(f.controller.state.id!)!.points)
    }
    func testDeletingOneSavedRouteRetriesCurrentUnsavedRouteAtTheLimit() throws {
        let storage = Memory()
        for i in 0..<50 { _ = try storage.save("old-\(i)", "Old \(i)", [a, b], now: 1000, shape: []) }
        let f = Fixture(storage); defer { f.close() }
        f.controller.append(a); f.until { f.controller.state.saveState == .error }
        let key = f.controller.state.id!
        f.controller.delete("old-0"); f.saved()
        XCTAssertEqual(50, try storage.summaries().count); XCTAssertEqual([a], try storage.load(key)!.points)
    }
    func testARecordingIsSavedOnItsOwnAndReportsAFailure() throws {
        let f = Fixture(); defer { f.close() }
        f.controller.append(a); f.saved()
        let open = f.controller.state.id
        var answer: ([Coordinate]?, String?)?
        f.storage.fail = true; f.controller.importTrack("rec", "Track", [a, b]) { answer = ($0, $1) }
        f.until { answer != nil }; XCTAssertNil(answer!.0); XCTAssertNotNil(answer!.1); XCTAssertNil(try f.storage.load("rec")); XCTAssertEqual(open, f.controller.state.id)
        answer = nil; f.controller.importTrack("rec", "Track", [Coordinate(150, -30), a, b]) { answer = ($0, $1) }
        f.until { answer != nil }; XCTAssertEqual([a, b], answer!.0); XCTAssertNil(answer!.1); XCTAssertEqual([a, b], try f.storage.load("rec")!.points)
        f.until { f.controller.state.id == "rec" }; XCTAssertEqual(2, try f.storage.summaries().count)
        // Tried again under the same id: still one route.
        answer = nil; f.controller.importTrack("rec", "Track", [a, b]) { answer = ($0, $1) }; f.until { answer != nil }; XCTAssertEqual(2, try f.storage.summaries().count)
        answer = nil; f.controller.importTrack("rec2", "Track", [a]) { answer = ($0, $1) }; XCTAssertNil(answer!.0)
        f.until { !f.controller.state.busy }
    }
    func testSavedRouteStaysReadOnlyUntilEditAndAnUnmovedTapDoesNotSave() throws {
        let f = Fixture(); defer { f.close() }
        f.controller.append(a); f.controller.append(b); f.saved()
        let original = f.controller.state.points, writes = f.storage.callCount
        f.controller.drawing(false)
        XCTAssertEqual(.noChange, f.controller.append(Coordinate(170.1, -43.1)))
        XCTAssertEqual(.noChange, f.controller.insert(0, Coordinate(170.005, -43.005)))
        XCTAssertFalse(f.controller.beginDrag(0)); f.controller.deleteSelected(); XCTAssertEqual(original, f.controller.state.points)
        f.controller.drawing(true); XCTAssertTrue(f.controller.beginDrag(0)); f.controller.finishDrag()
        XCTAssertFalse(f.controller.state.dragging); XCTAssertEqual(writes, f.storage.callCount); XCTAssertEqual(original, f.controller.state.points)
        f.controller.drawing(false)
        let id = f.controller.state.id!
        f.controller.closeAll(); f.until { f.controller.state.id == nil }
        XCTAssertTrue(f.controller.state.opened.isEmpty); XCTAssertNotNil(try f.storage.load(id))
    }
}

final class RouteBlobTests: XCTestCase {
    func testExactCoordinatesAndFullLimitRoundTrip() throws {
        let points = (0..<2000).map { Coordinate(170.14219572 + Double($0) * 1e-9, -43.5955671 - Double($0) * 1e-9) }
        let bytes = try RouteBlob.encode(points)
        XCTAssertEqual(32008, bytes.count); XCTAssertEqual(points, try RouteBlob.decode(bytes)); XCTAssertEqual([], try RouteBlob.decode(try RouteBlob.encode([])))
        let shaped = try RouteBlob.decodeAll(try RouteBlob.encode(Array(points.prefix(3)), [false, true, false]))
        XCTAssertEqual([false, true, false], shaped.1)
    }
    func testRejectsCorruptionAndNeverProducesInventedPoints() throws {
        var data = try RouteBlob.encode([Coordinate(170.1, -43.1)])
        XCTAssertThrowsError(try RouteBlob.decode(data.dropLast()))
        data[0] = 0; XCTAssertThrowsError(try RouteBlob.decode(data))
        XCTAssertThrowsError(try RouteBlob.encode([Coordinate(1.0, 2.0)]))
    }
}

final class RouteProfileTests: XCTestCase {
    private let start = Coordinate(170.1400, -43.5900)
    private func east(_ m: Double) -> Coordinate { Coordinate(start.longitude + m / (111_320 * cos(start.latitude.radians)), start.latitude) }
    private func mercator(_ p: Coordinate) -> (Double, Double) { ((p.longitude + 180) / 360, (1 - asinh(tan(p.latitude.radians)) / .pi) / 2) }
    private func plane(_ z: Int, _ gx: Double, _ gy: Double) -> Double {
        let (mx, my) = mercator(start), size = Double(1 << z) * 256.0
        return 1000.0 + (gx - (mx * size).rounded(.down)) * 0.05 - (gy - (my * size).rounded(.down)) * 0.03
    }
    private func raster(_ id: TileId) -> DemSampling.Raster {
        var samples = [Float](repeating: 0, count: 256 * 256)
        for i in 0..<(256 * 256) {
            let gx = Double(id.x * 256 + i % 256), gy = Double(id.y * 256 + i / 256)
            samples[i] = Float(plane(id.z, gx, gy))
        }
        return DemSampling.Raster(id, samples)
    }
    private func exact(_ p: Coordinate, _ z: Int) -> Double { let (mx, my) = mercator(p), size = Double(1 << z) * 256.0; return plane(z, mx * size - 0.5, my * size - 0.5) }
    func testAShortRouteIsSampledEveryFiveMetresFromZ17() {
        let route = [start, east(2000)]
        let plan = RouteProfile.plan(route, true, nil)
        XCTAssertEqual(17, plan.zoom); XCTAssertTrue(plan.zooms.allSatisfy { $0 == 17 }); XCTAssertEqual(401, plan.samples.count)
        let preview = RouteProfile.plan(route, false, nil)
        XCTAssertEqual(13, preview.zoom); XCTAssertEqual(51, preview.samples.count)
    }
    func testALongRouteLowersZoomToStayWithinTheTileBudget() {
        let route = [start, east(60_000), Coordinate(east(60_000).longitude, start.latitude + 0.3)]
        let plan = RouteProfile.plan(route, true, nil)
        XCTAssertTrue((11...16).contains(plan.zoom))
        XCTAssertLessThanOrEqual(plan.samples.count, RouteProfile.DETAIL_LIMIT + route.count)
        XCTAssertLessThanOrEqual(Set(plan.samples.map { RouteProfile.tile($0.point, plan.zoom) }).count, RouteProfile.DETAIL_BUDGET)
    }
    func testInViewSamplesUseTwoMetreSpacingAtZ17() {
        let route = [start, east(60_000)]
        let view = RouteProfile.Bounds(west: east(20_000).longitude, south: start.latitude - 0.01, east: east(20_400).longitude, north: start.latitude + 0.01)
        let plan = RouteProfile.plan(route, true, view)
        XCTAssertLessThan(plan.zoom, 17); XCTAssertEqual(17, plan.focusZoom)
        let inside = plan.samples.indices.filter { view.contains(plan.samples[$0].point) }
        XCTAssertGreaterThanOrEqual(inside.count, 150); XCTAssertTrue(inside.allSatisfy { plan.zooms[$0] == 17 })
        let gaps = zip(inside, inside.dropFirst()).map { plan.samples[$1].distance - plan.samples[$0].distance }
        XCTAssertLessThanOrEqual(gaps.max()!, 5.0 + 1e-6)
    }
    func testHeightsArePixelCentreBilinearFromTheFetchedTiles() {
        let plan = RouteProfile.plan([start, east(1500)], true, nil)
        var fetched: [TileId: DemSampling.Raster?] = [:]
        for t in plan.tiles { fetched[t] = .some(raster(t)) }
        let result = RouteProfile.sample(plan, fetched, { _ in XCTFail("no extra fetch"); return nil })
        for v in result.values { XCTAssertEqual(exact(v.point, 17), v.height!, accuracy: 1e-2) }
        XCTAssertTrue(result.zooms.allSatisfy { $0 == 17 })
    }
    func testASampleOnATileEdgeReadsTheNeighbouringTile() {
        let (mx, _) = mercator(start), n = Double(1 << 17)
        let edge = Coordinate(((mx * n).rounded(.down) / n + 0.25 / 256 / n) * 360 - 180, start.latitude)
        let plan = RouteProfile.plan([edge, east(10)], true, nil)
        let t = RouteProfile.tile(edge, 17), west = TileId(17, t.x - 1, t.y)
        XCTAssertTrue(plan.tiles.contains(west))
        var fetched: [TileId: DemSampling.Raster?] = [:]
        for t in plan.tiles { fetched[t] = .some(raster(t)) }
        XCTAssertEqual(exact(edge, 17), RouteProfile.sample(plan, fetched, { _ in nil }).values.first!.height!, accuracy: 1e-2)
    }
    func testAnUnavailableTileFallsBackToACoarserAncestor() {
        let plan = RouteProfile.plan([start, east(300)], true, nil)
        var fetched: [TileId: DemSampling.Raster?] = [:]
        for t in plan.tiles { fetched[t] = .some(nil) }
        var requested: [TileId] = []
        let result = RouteProfile.sample(plan, fetched, { id in requested.append(id); return id.z == 16 ? self.raster(id) : nil })
        XCTAssertTrue(result.values.allSatisfy { $0.height != nil }); XCTAssertTrue(result.zooms.allSatisfy { $0 == 16 }); XCTAssertTrue(requested.allSatisfy { $0.z == 16 })
        for v in result.values { XCTAssertEqual(exact(v.point, 16), v.height!, accuracy: 1e-2) }
    }
    func testFocusSamplesMatchCapacitorClipping() {
        let route = [start, east(1000)]
        let samples = RouteProfile.focusSamples(route, RouteProfile.Bounds(west: east(250).longitude, south: start.latitude - 1, east: east(750).longitude, north: start.latitude + 1))
        XCTAssertEqual(250.0, samples.first!.distance, accuracy: 2.0); XCTAssertEqual(750.0, samples.last!.distance, accuracy: 2.0)
        XCTAssertTrue((249...252).contains(samples.count))
        XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { (1.9...2.1).contains($1.distance - $0.distance) })
        XCTAssertTrue(RouteProfile.focusSamples(route, RouteProfile.Bounds(west: 171.0, south: -43.0, east: 171.1, north: -42.9)).isEmpty)
    }
    func testFocusBoundsNeedZoom15() {
        let pose = CameraPose(longitude: 170.14, latitude: -43.59, zoom: 14.9, bearing: 0, pitch: 0, elevation: 1000)
        XCTAssertNil(RouteProfile.focusBounds(pose, 400, 800))
        let b = RouteProfile.focusBounds(pose.copy(zoom: 15.5, pitch: 60), 400, 800)!
        XCTAssertTrue(b.west < 170.14 && b.east > 170.14 && b.south < -43.59 && b.north > -43.59)
    }
    func testChartKeepsExtremesAndGapsWhenDecimating() {
        var values: [NativeGeo.ProfilePoint] = []
        for i in 0..<5000 {
            let h: Double? = i == 2500 ? nil : (i == 1234 ? 9000.0 : 100.0 + Double(i % 7))
            values.append(NativeGeo.ProfilePoint(point: start, distance: Double(i), height: h))
        }
        let chart = RouteProfile.chartSamples(values)
        XCTAssertLessThanOrEqual(chart.count, 650 * 4 + 2)
        XCTAssertTrue(chart.contains { $0.height == 9000.0 }); XCTAssertTrue(chart.contains { $0.height == nil })
        XCTAssertEqual(values.first, chart.first); XCTAssertEqual(values.last, chart.last)
        XCTAssertEqual(Array(values.prefix(1300)), RouteProfile.chartSamples(Array(values.prefix(1300))))
    }
}

final class GestureMotionTests: XCTestCase {
    func testMomentumMatchesMapLibreDefaultsAndStopsAfterHolding() {
        let motion = GestureMotion()
        motion.record(.init(time: 0, x: 0, y: 0, zoom: 12, bearing: 0, pitch: 45))
        motion.record(.init(time: 50, x: 50, y: 0, zoom: 12, bearing: 0, pitch: 45))
        let coast = motion.finish(50)!
        XCTAssertEqual(400, coast.duration); XCTAssertEqual(60.0, coast.x, accuracy: 1e-10); XCTAssertEqual(0.0, coast.y)
        motion.record(.init(time: 100, x: 0, y: 0, zoom: 12, bearing: 0, pitch: 45))
        motion.record(.init(time: 150, x: 50, y: 0, zoom: 12, bearing: 0, pitch: 45))
        XCTAssertNil(motion.finish(400))
    }
    func testParallelUpwardFingersTiltUpWithoutZoomingOrRotating() {
        let touch = TwoFingerGesture(); touch.start(100, 100, 200, 100)
        let d = touch.move(100, 90, 200, 90, 10)
        XCTAssertTrue(d.tilting); XCTAssertEqual(5.0, d.pitch); XCTAssertEqual(0.0, d.zoom); XCTAssertEqual(0.0, d.bearing)
    }
    func testPinchAndClockwiseRotationUseMapLibreSigns() {
        let touch = TwoFingerGesture(); touch.start(100, 100, 100, 200)
        XCTAssertEqual(0.0, touch.move(100, 100, 100, 201, 10).zoom)
        let pinch = touch.move(100, 80, 100, 220, 20)
        XCTAssertGreaterThan(pinch.zoom, 0); XCTAssertEqual(0.0, pinch.pitch)
        XCTAssertLessThan(touch.move(130, 100, 70, 200, 30).bearing, 0)
    }
}
