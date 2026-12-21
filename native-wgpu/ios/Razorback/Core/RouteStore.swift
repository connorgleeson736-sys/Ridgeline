import Foundation

/// Exact Float64 coordinates for saved routes (RouteBlob, RGR1/RGR2). (RouteDatabase.kt)
enum RouteBlob {
    private static let MAGIC: UInt32 = 0x31524752, MAGIC2: UInt32 = 0x32524752
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func encode(_ points: [Coordinate], _ shape: [Bool] = []) throws -> Data {
        guard points.count <= 2000, points.allSatisfy({ $0.inNewZealand() }), shape.isEmpty || shape.count == points.count else { throw Failure(description: "Invalid route") }
        let flags = shape.contains(true)
        var out = Data(capacity: 8 + points.count * (flags ? 17 : 16))
        func put32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        func put64(_ v: Double) { var x = v.bitPattern.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        put32(flags ? MAGIC2 : MAGIC); put32(UInt32(points.count))
        for p in points { put64(p.longitude); put64(p.latitude) }
        if flags { for f in shape { out.append(f ? 1 : 0) } }
        return out
    }
    static func decode(_ bytes: Data) throws -> [Coordinate] { try decodeAll(bytes).0 }
    /// Points and their followed-track flags (empty when the route has none).
    static func decodeAll(_ data: Data) throws -> ([Coordinate], [Bool]) {
        let b = [UInt8](data)
        guard b.count >= 8 else { throw Failure(description: "Saved route is incomplete") }
        func u32(_ at: Int) -> UInt32 { UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24 }
        func f64(_ at: Int) -> Double { var v: UInt64 = 0; for i in 0..<8 { v |= UInt64(b[at + i]) << (8 * UInt64(i)) }; return Double(bitPattern: v) }
        let magic = u32(0)
        guard magic == MAGIC || magic == MAGIC2 else { throw Failure(description: "Unknown saved route format") }
        let count = Int(Int32(bitPattern: u32(4))), flags = magic == MAGIC2
        guard (0...2000).contains(count), b.count == 8 + count * (flags ? 17 : 16) else { throw Failure(description: "Invalid saved route length") }
        var points: [Coordinate] = []
        for i in 0..<count {
            guard let c = Coordinate.valid(f64(8 + i * 16), f64(16 + i * 16)), c.inNewZealand() else { throw Failure(description: "Invalid saved route point") }
            points.append(c)
        }
        var shape: [Bool] = []
        if flags {
            for i in 0..<count {
                let v = b[8 + count * 16 + i]
                guard v == 0 || v == 1 else { throw Failure(description: "Invalid saved route flag") }
                shape.append(v == 1)
            }
        }
        return (points, shape)
    }
}
struct RouteSummary: Equatable { let id: String, name: String, pointCount: Int, lengthMeters: Double, updatedMillis: Int64 }
/// [shape]: per point, true for a point along a followed track (no waypoint dot); empty for none.
struct SavedRoute: Equatable { let summary: RouteSummary; let points: [Coordinate]; var shape: [Bool] = [] }
/// Saved routes at most (each is up to 2,000 points, about 30 kB).
let ROUTE_LIMIT = 500
struct RouteLimitError: Error, LocalizedError, CustomStringConvertible {
    var description: String { "You have \(ROUTE_LIMIT) saved routes, the most the app keeps. Delete one to save another." }
    var errorDescription: String? { description }
}
/// Saved routes (RouteDatabase on Android: SQLite; on iOS the app's RouteDatabase).
protocol RouteStorage: AnyObject {
    func summaries() throws -> [RouteSummary]
    func load(_ id: String) throws -> SavedRoute?
    /// [shape]: per point, true along a followed track; empty for none.
    func save(_ id: String?, _ name: String, _ points: [Coordinate], now: Int64, shape: [Bool]) throws -> RouteSummary
    func rename(_ id: String, _ name: String, now: Int64) throws -> Bool
    func delete(_ id: String) throws -> Bool
    func touch(_ id: String, now: Int64) throws -> Bool
    func close()
}
extension RouteStorage {
    /// Marks a route as just opened: the list is newest first by this time ("opened 5 min ago").
    func touch(_ id: String, now: Int64) throws -> Bool { false }
}
extension RouteStorage {
    static var nowMillis: Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
}
func currentMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }

/// UI-owner session; all storage work is serialized off the UI thread. Stable
/// preallocated IDs prevent duplicate new rows when edits overtake a save. (RouteController.kt)
final class RouteController {
    enum SaveState { case idle, saving, saved, error }
    enum Change { case view, geometry, preview, selection, save, opened, list }
    struct State {
        let loaded: Bool, busy: Bool, name: String, id: String?, points: [Coordinate], selected: Int
        let drawing: Bool, canUndo: Bool, dragging: Bool, saveState: SaveState, error: String?
        let records: [RouteSummary], opened: [String], revision: Int64
        /// Per point: true along a followed track (no waypoint dot).
        let shape: [Bool]
    }
    private let storage: RouteStorage
    private let deliver: (@escaping () -> Void) -> Void
    private let io: DispatchQueue
    private let editor = RouteEditor()
    private var loaded = false, busy = false, name = "Untitled route", id: String?
    private var drawing = false, status = SaveState.idle, error: String?
    private var records: [RouteSummary] = [], opened: [String] = []
    private var dirty = false, revision: Int64 = 0, saveRevision: Int64 = 0, epoch: Int64 = 0
    private var timer: DispatchWorkItem?
    private var closed = false
    private var listeners: [(Int, (State, Change) -> Void)] = []
    private var nextListener = 0
    /// [deliver]: how results reach the UI (the main queue in the app).
    init(_ storage: RouteStorage, deliver: @escaping (@escaping () -> Void) -> Void = { f in DispatchQueue.main.async(execute: f) }, io: DispatchQueue = DispatchQueue(label: "ridgeline-routes")) {
        self.storage = storage; self.deliver = deliver; self.io = io
        reload()
    }
    var state: State {
        State(loaded: loaded, busy: busy, name: name, id: id, points: editor.points, selected: editor.selected, drawing: drawing, canUndo: editor.canUndo, dragging: editor.isDragging,
              saveState: status, error: error, records: records, opened: opened, revision: revision, shape: editor.shape)
    }
    @discardableResult func observe(_ listener: @escaping (State, Change) -> Void) -> () -> Void {
        let key = nextListener; nextListener += 1
        listeners.append((key, listener)); listener(state, .view)
        return { [weak self] in self?.listeners.removeAll { $0.0 == key } }
    }
    private func emit(_ change: Change) { let snapshot = state; for (_, l) in listeners { l(snapshot, change) } }
    private func post(_ action: @escaping () -> Void) { deliver { [weak self] in if let s = self, !s.closed { action() } } }
    func reload() {
        if closed { return }
        io.async { [storage] in
            do { let rows = try storage.summaries(); self.post { self.records = rows; self.loaded = true; self.error = nil; self.emit(.list) } }
            catch { self.post { self.error = "Saved routes could not be read."; self.emit(.view) } }
        }
    }
    private var editable: Bool { loaded && !busy && !closed }
    private func edited() { revision += 1; saveRevision += 1; dirty = true; error = nil; emit(.geometry); save(0) }
    @discardableResult func append(_ point: Coordinate) -> RouteEditor.Result {
        if !editable || !drawing || editor.isDragging { return .noChange }
        let r = editor.append(point); if r == .changed { edited() }; return r
    }
    /// A followed track's points to [path]'s last point, as one step (one undo).
    @discardableResult func appendPath(_ path: [Coordinate]) -> RouteEditor.Result {
        if !editable || !drawing || editor.isDragging { return .noChange }
        let r = editor.appendPath(path); if r == .changed { edited() }; return r
    }
    @discardableResult func insert(_ index: Int, _ point: Coordinate) -> RouteEditor.Result {
        if !editable || !drawing { return .noChange }
        let r = editor.insertAfter(index, point); if r == .changed { drawing = true; edited() }; return r
    }
    func select(_ index: Int) { if editable && drawing && editor.select(index) { emit(.selection) } }
    func deleteSelected() { if editable && drawing && editor.deleteSelected() { edited() } }
    func undo() { if editable && editor.undo() { edited() } }
    @discardableResult func beginDrag(_ index: Int) -> Bool { if !editable || !drawing { return false }; let s = editor.beginDrag(index); if s { emit(.selection) }; return s }
    func previewDrag(_ point: Coordinate) { if editable && editor.previewDrag(point) { emit(.preview) } }
    func previewReroute(_ before: [Coordinate], _ after: [Coordinate]) { if editable && editor.previewReroute(before, after) { emit(.preview) } }
    func dragNeighbours() -> (Coordinate?, Coordinate?)? { editor.dragNeighbours() }
    func finishDrag() { if !editable { return }; let was = editor.isDragging; if editor.commitDrag() { edited() } else if was { emit(.view) } }
    func cancelDrag() { let was = editor.isDragging; if editor.cancelDrag() { emit(.preview) } else if was { emit(.view) } }
    func drawing(_ value: Bool) { if !editable { return }; finishDrag(); drawing = value; if !value { editor.clearSelection() }; emit(.view) }
    func name(_ value: String) {
        let v = value.take(80)
        if !editable || name == v { return }
        name = v; saveRevision += 1; dirty = true; error = nil; emit(.view); save(400)
    }
    private func save(_ delayMs: Int, _ after: (() -> Void)? = nil) {
        timer?.cancel()
        if editor.points.isEmpty && id == nil { dirty = false; status = .idle; busy = false; after?(); return }
        if !dirty { busy = false; after?(); return }
        if id == nil { id = UUID().uuidString.lowercased() }
        let key = id!, points = editor.points, shape = editor.shape, title = name, version = saveRevision, generation = epoch
        status = .saving; error = nil; emit(.save)
        let work = DispatchWorkItem { [storage] in
            do {
                _ = try storage.save(key, title, points, now: currentMillis(), shape: shape)
                let rows = try storage.summaries()
                self.post {
                    if generation != self.epoch { return }
                    self.records = rows; if !self.opened.contains(key) { self.opened.append(key) }
                    if version == self.saveRevision { self.dirty = false; self.status = .saved }
                    if let a = after { self.busy = false; if version == self.saveRevision { a() } }
                    self.emit(.save)
                }
            } catch let e {
                self.post {
                    if generation != self.epoch { return }
                    if version == self.saveRevision { self.status = .error; self.error = e is RouteLimitError ? "\(e)" : "Not saved. The phone's storage may be full." }
                    if after != nil { self.busy = false }
                    self.emit(.save)
                }
            }
        }
        timer = work
        io.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
    }
    func retrySave() { if editable { save(0) } }
    private func navigate(_ action: @escaping () -> Void) { if !editable { return }; finishDrag(); busy = true; emit(.view); save(0, action) }
    private func reset(_ points: [Coordinate], _ title: String, _ key: String?, _ draw: Bool, _ shape: [Bool] = []) {
        epoch += 1; saveRevision += 1; revision += 1; editor.reset(points, shape: shape); name = title; id = key; drawing = draw; dirty = false
        status = key == nil ? .idle : .saved; busy = false; error = nil
    }
    func newRoute() { navigate { self.reset([], "Untitled route", nil, true); self.emit(.opened) } }
    func unload() { navigate { let previous = self.id; self.reset([], self.name, nil, false); if let p = previous { self.opened.removeAll { $0 == p } }; self.emit(.geometry) } }
    func open(_ key: String) {
        navigate {
            self.busy = true; self.emit(.view)
            self.io.async { [storage = self.storage] in
                do {
                    guard let route = try storage.load(key) else { throw RouteBlob.Failure(description: "Missing route") }
                    let rows: [RouteSummary]? = (try? storage.touch(key, now: currentMillis())).flatMap { _ in try? storage.summaries() }
                    self.post {
                        self.reset(route.points, route.summary.name, key, false, route.shape); if !self.opened.contains(key) { self.opened.append(key) }
                        if let rows = rows { self.records = rows }
                        self.emit(.opened); if rows != nil { self.emit(.list) }
                    }
                } catch { self.post { self.busy = false; self.error = "This saved route could not be opened."; self.emit(.view) } }
            }
        }
    }
    func showOther(_ key: String) { if editable { if !opened.contains(key) { opened.append(key) }; emit(.list) } }
    func closeOther(_ key: String) { if key == id { unload() } else if editable { opened.removeAll { $0 == key }; emit(.list) } }
    func closeAll() { navigate { self.reset([], self.name, nil, false); self.opened.removeAll(); self.emit(.geometry) } }
    /// Load passive routes only when requested.
    func loadOther(_ key: String, _ callback: @escaping (SavedRoute?) -> Void) {
        if closed { return }
        io.async { [storage] in let route = (try? storage.load(key)) ?? nil; self.post { callback(route) } }
    }
    private static let LINE_POINTS = 60
    /// Points along a line, with waypoints at its ends only.
    private static func lineShape(_ n: Int) -> [Bool] { (0..<n).map { $0 != 0 && $0 != n - 1 } }
    /// A long file or track is a line with its ends as waypoints; a short one keeps every point.
    func importRoute(_ route: GpxCodec.Imported) {
        let shape = route.points.count > RouteController.LINE_POINTS ? RouteController.lineShape(route.points.count) : []
        navigate { self.reset(route.points, route.name, nil, false, shape); self.dirty = true; self.emit(.opened); self.save(0) }
    }
    /// A recorded track as a saved route: drawn as a line (no dot at every fix), its ends as
    /// waypoints. Fixes outside New Zealand (a phone's first stale fix, say) are left out.
    /// Stored in its own row ([key]), whatever is open or being saved; [done] hears once it is in
    /// the database (its line, nil) or could not be put there (nil, why), and only then may the
    /// recording be let go.
    func importTrack(_ key: String, _ title: String, _ track: [Coordinate], _ done: @escaping ([Coordinate]?, String?) -> Void) {
        if closed { return }
        let points = DocTracks.simplify(track.filter { $0.inNewZealand() })
        if points.count < 2 { done(nil, track.count < 2 ? "Too short to save: no distance recorded yet." : "The recording has no points in New Zealand."); return }
        io.async { [storage] in
            do {
                _ = try storage.save(key, title, points, now: currentMillis(), shape: RouteController.lineShape(points.count))
                let rows = try storage.summaries()
                self.post { self.records = rows; self.loaded = true; done(points, nil); self.emit(.list); self.open(key) }
            } catch { self.post { done(nil, error is RouteLimitError ? "\(error)" : "The phone could not store it. Its storage may be full.") } }
        }
    }
    func rename(_ key: String, _ value: String) throws {
        let title = value.ktrim
        guard !title.isEmpty && title.utf16.count <= 80 else { throw RouteBlob.Failure(description: "Use a route name of 1–80 characters.") }
        if !editable { return }
        if key == id { name = title; saveRevision += 1; dirty = true; emit(.view); save(0); return }
        io.async { [storage] in
            do {
                guard try storage.rename(key, title, now: currentMillis()) else { throw RouteBlob.Failure(description: "not renamed") }
                let rows = try storage.summaries()
                self.post { self.records = rows; self.emit(.list) }
            } catch { self.post { self.error = "Route name was not saved."; self.emit(.view) } }
        }
    }
    func delete(_ key: String) {
        if !editable { return }
        let action = {
            self.busy = true; self.emit(.view)
            self.io.async { [storage = self.storage] in
                do {
                    guard try storage.delete(key) else { throw RouteBlob.Failure(description: "not deleted") }
                    let rows = try storage.summaries()
                    self.post {
                        if key == self.id { self.reset([], self.name, nil, false) }
                        self.records = rows; self.opened.removeAll { $0 == key }; self.busy = false; self.emit(.geometry)
                        if self.dirty { self.save(0) }
                    }
                } catch { self.post { self.busy = false; self.error = "Route was not deleted."; self.emit(.view) } }
            }
        }
        if key == id { navigate(action) } else { action() }
    }
    func combine(_ selection: [(String, Bool)]) {
        navigate {
            if self.records.count >= ROUTE_LIMIT { self.error = RouteLimitError().description; self.emit(.view); return }
            self.busy = true; self.emit(.view)
            self.io.async { [storage = self.storage] in
                do {
                    let routes = try selection.map { (key, reverse) -> ([Coordinate], Bool) in
                        guard let r = try storage.load(key) else { throw RouteBlob.Failure(description: "Missing route") }
                        return (r.points, reverse)
                    }
                    let points = try NativeGeo.combine(routes)
                    self.post { self.reset(points, "Combined route", nil, false); self.opened.removeAll(); self.dirty = true; self.emit(.opened); self.save(0) }
                } catch let e { self.post { self.busy = false; self.error = (e as? NativeGeo.CombineError)?.message ?? (e as? RouteBlob.Failure)?.description ?? "Routes could not be combined."; self.emit(.view) } }
            }
        }
    }
    func flush() { if !closed { save(0) } }
    func close() {
        if closed { return }
        closed = true; listeners.removeAll(); timer?.cancel()
        let points = editor.points, shape = editor.shape, title = name, key = id
        let pending = dirty && (!points.isEmpty || key != nil)
        io.async { [storage] in
            if pending { _ = try? storage.save(key, title, points, now: currentMillis(), shape: shape) }
            storage.close()
        }
    }
}
