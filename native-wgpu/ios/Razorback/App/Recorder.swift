import CoreLocation
import UIKit

/// GPS track recording (Recorder.kt): the fixes, time, distance, ascent and speed. Kept on
/// disk as it goes (a fix a line), so a recording survives the app being closed. One at a
/// time. Location keeps coming with the screen locked (the "location" background mode;
/// iOS shows the blue location indicator while it records).
final class Recorder: NSObject, CLLocationManagerDelegate {
    static let shared = Recorder()
    enum State: String { case IDLE, RECORDING, PAUSED }
    private(set) var state = State.IDLE
    private(set) var fixes: [TrackFix] = []
    /// When recording started, and time spent while paused (for the elapsed time).
    private(set) var started: Int64 = 0
    private var pausedAt: Int64 = 0, pausedTotal: Int64 = 0
    private(set) var distance = 0.0
    private var climb = Climb()
    var ascent: Double { climb.up }
    var descent: Double { climb.down }
    /// Speed now (m/s): GPS's own where it gives one, else over the last fixes.
    private(set) var speed = 0.0
    private(set) var accuracy: Double?
    private(set) var altitude: Double?
    /// The route being followed: the one open when Record was pressed, if any.
    private(set) var guide: RouteGuide?
    /// The next fix is the first after a pause.
    private var gap = false
    private var lastFixAt = 0.0
    private var listeners: [(Int, () -> Void)] = []
    private var nextListener = 0
    private let manager = CLLocationManager()
    /// Waiting for permission to start.
    private var startPending = false
    var onPermission: (Bool) -> Void = { _ in }
    private let prefs = UserDefaults(suiteName: "recording") ?? .standard
    private var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("recording.csv")
    }
    private var guideFile: URL { file.deletingLastPathComponent().appendingPathComponent("recording-route.txt") }
    /// Follows [next] (its heights and huts may come after the start: then again, from the first fix).
    func follow(_ next: RouteGuide) {
        if state == .IDLE { return }
        for f in fixes { next.move(f.point) }
        guide = next; try? Data(next.encode().utf8).write(to: guideFile, options: .atomic); changed()
    }
    /// The recording goes on, along no route.
    func unfollow() { guide = nil; try? FileManager.default.removeItem(at: guideFile); changed() }
    /// Whether the Lock Screen may show the grid reference (Map layers > Advanced).
    var showsPosition: Bool {
        get { prefs.object(forKey: "position") as? Bool ?? true }
        set { prefs.set(newValue, forKey: "position"); changed() }
    }
    /// The card's map rather than its elevation, and how far the map shows (CardMap.label): its buttons.
    var showsMap: Bool { get { prefs.object(forKey: "cardMap") as? Bool ?? true } set { prefs.set(newValue, forKey: "cardMap") } }
    var mapStep: Int { get { min(max(prefs.integer(forKey: "cardStep"), 0), CardMap.STEPS - 1) } set { prefs.set(newValue % CardMap.STEPS, forKey: "cardStep") } }
    static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }
    @discardableResult func listen(_ l: @escaping () -> Void) -> Int { nextListener += 1; listeners.append((nextListener, l)); return nextListener }
    func unlisten(_ id: Int) { listeners.removeAll { $0.0 == id } }
    private func changed() { let ls = listeners.map { $0.1 }; DispatchQueue.main.async { for l in ls { l() } } }
    /// Nothing from the GPS for a while (it only reports movement): standing still, not still
    /// going at the last speed.
    func settle() { if speed > 0 && ProcessInfo.processInfo.systemUptime - lastFixAt > 8 { speed = 0 } }
    func elapsed(_ now: Int64 = Recorder.now()) -> Int64 { state == .IDLE ? 0 : (state == .PAUSED ? pausedAt : now) - started - pausedTotal }

    /// A recording the app was closed in the middle of: read back (still paused or recording).
    func restore() {
        if state != .IDLE { return }
        guard let s = State(rawValue: prefs.string(forKey: "state") ?? "IDLE"), s != .IDLE else { return }
        started = (prefs.object(forKey: "started") as? NSNumber)?.int64Value ?? 0
        pausedTotal = (prefs.object(forKey: "pausedTotal") as? NSNumber)?.int64Value ?? 0
        pausedAt = (prefs.object(forKey: "pausedAt") as? NSNumber)?.int64Value ?? 0
        fixes = []; distance = 0; climb = Climb()
        guide = (try? String(contentsOf: guideFile, encoding: .utf8)).flatMap(RouteGuide.decode)
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            for line in text.split(separator: "\n") { if let f = TrackFix.parse(String(line)) { add(f, live: false) } }
        }
        state = s
        if s == .RECORDING { startUpdates() }
        changed()
    }
    private func save() {
        prefs.set(state.rawValue, forKey: "state"); prefs.set(NSNumber(value: started), forKey: "started")
        prefs.set(NSNumber(value: pausedTotal), forKey: "pausedTotal"); prefs.set(NSNumber(value: pausedAt), forKey: "pausedAt")
    }
    /// Whether location may be used (asking first when not yet decided: [onPermission] answers).
    func authorised() -> Bool? {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        case .notDetermined: return nil
        default: return false
        }
    }
    func requestPermission() { startPending = true; manager.requestWhenInUseAuthorization() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard startPending, let ok = authorised() else { return }
        startPending = false; onPermission(ok)
    }
    var reducedAccuracy: Bool { manager.accuracyAuthorization == .reducedAccuracy }
    func start(_ route: RouteGuide? = nil) {
        if state != .IDLE { return }
        guide = nil; try? FileManager.default.removeItem(at: guideFile)
        fixes = []; distance = 0; climb = Climb(); speed = 0; accuracy = nil; altitude = nil
        started = Recorder.now(); pausedTotal = 0; pausedAt = 0; gap = false; state = .RECORDING
        try? Data().write(to: file); save(); startUpdates(); changed()
        if let r = route { follow(r) }
    }
    func pause() { if state != .RECORDING { return }; state = .PAUSED; pausedAt = Recorder.now(); speed = 0; save(); stopUpdates(); changed() }
    func resume() { if state != .PAUSED { return }; pausedTotal += Recorder.now() - pausedAt; state = .RECORDING; climb.rest(); gap = true; save(); startUpdates(); changed() }
    /// The id its route is saved under: the same each time saving is tried, so a second try
    /// never makes a second route.
    func routeId() -> String { "recording-\(started)" }
    /// Its route ([points]) is safely stored: the fixes, with their times and heights, are kept
    /// beside it, and the recording ends.
    func saved(_ points: [Coordinate]) {
        TrackLog(started: started, elapsed: elapsed(), fixes: fixes, mark: TrackLog.markOf(points)).write(routeId())
        discard()
    }
    /// Ends the recording and clears its file.
    func discard() {
        state = .IDLE; fixes = []; distance = 0; climb = Climb(); speed = 0; guide = nil
        try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: guideFile); save(); stopUpdates(); changed()
    }
    private func startUpdates() {
        guard authorised() == true else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }
    private func stopUpdates() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { for l in locations { location(l) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    /// A fix; poor ones (over 50 m) and jitter under the accuracy are left out.
    private func location(_ l: CLLocation) {
        if state != .RECORDING { return }
        lastFixAt = ProcessInfo.processInfo.systemUptime
        let acc = l.horizontalAccuracy >= 0 ? l.horizontalAccuracy : nil
        accuracy = acc
        let alt: Double? = l.verticalAccuracy >= 0 ? l.altitude : nil
        altitude = alt
        if let a = acc, a > 50 { changed(); return }
        // A cached fix from before the recording (where the phone last was): not part of it.
        if Int64(l.timestamp.timeIntervalSince1970 * 1000) < started - 60_000 { changed(); return }
        guard let p = Coordinate.valid(l.coordinate.longitude, l.coordinate.latitude) else { return }
        let fix = TrackFix(point: p, altitude: alt, time: Int64(l.timestamp.timeIntervalSince1970 * 1000), accuracy: acc ?? 0, gap: gap && !fixes.isEmpty)
        let last = fixes.last
        if let last = last, !fix.gap, FieldGeo.meters(last.point, fix.point) < max(3, fix.accuracy * 0.5) { speed = max(0, l.speed); changed(); return }
        gap = false; add(fix, live: true)
        if l.speed >= 0 { speed = l.speed }
        else if let last = last, !fix.gap, fix.time > last.time { speed = FieldGeo.meters(last.point, fix.point) / (Double(fix.time - last.time) / 1000) }
        else { speed = 0 }
        let line = fix.line + "\n"
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
        else { try? Data(line.utf8).write(to: file) }
        changed()
    }
    private func add(_ fix: TrackFix, live: Bool) {
        if let last = fixes.last, TrackLog.jump(last, fix) {
            // An impossible move (a bad first fix, or the GPS finding itself again): not walked.
            // At the start, the fixes before it were the wrong place; later, a gap in the track.
            if fixes.count <= 2 { fixes = []; distance = 0; climb = Climb() }
            climb.rest()
        } else if fix.gap { climb.rest() }
        else if let last = fixes.last { distance += FieldGeo.meters(last.point, fix.point) }
        fixes.append(fix); guide?.move(fix.point)
        if let h = fix.altitude { climb.add(h) }
        if !live { altitude = fix.altitude }
    }
    /// "Track 7 Dec 14:05".
    func defaultName(_ millis: Int64? = nil) -> String {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        return "Track " + f.string(from: Date(timeIntervalSince1970: Double(millis ?? started) / 1000))
    }
}
