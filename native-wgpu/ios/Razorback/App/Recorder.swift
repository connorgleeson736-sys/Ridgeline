import CoreLocation
import UIKit

/// GPS track recording (Recorder.kt): the fixes, time, distance, ascent and speed. Kept on
/// disk as it goes (a fix a line), so a recording survives the app being closed. One at a
/// time. Location keeps coming with the screen locked (the "location" background mode;
/// iOS shows the blue location indicator while it records).
final class Recorder: NSObject, CLLocationManagerDelegate {
    static let shared = Recorder()
    struct Fix { let point: Coordinate; let altitude: Double?; let time: Int64; let accuracy: Double }
    enum State: String { case IDLE, RECORDING, PAUSED }
    private(set) var state = State.IDLE
    private(set) var fixes: [Fix] = []
    /// When recording started, and time spent while paused (for the elapsed time).
    private(set) var started: Int64 = 0
    private var pausedAt: Int64 = 0, pausedTotal: Int64 = 0
    private(set) var distance = 0.0, ascent = 0.0, descent = 0.0
    /// Speed now (m/s): GPS's own where it gives one, else over the last fixes.
    private(set) var speed = 0.0
    private(set) var accuracy: Double?
    private(set) var altitude: Double?
    /// Ascent counts a climb only once it passes this (GPS heights wander by metres).
    private static let CLIMB_STEP = 4.0
    private var climbBase: Double?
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
    func elapsed(_ now: Int64 = Recorder.now()) -> Int64 { state == .IDLE ? 0 : (state == .PAUSED ? pausedAt : now) - started - pausedTotal }

    /// A recording the app was closed in the middle of: read back (still paused or recording).
    func restore() {
        if state != .IDLE { return }
        guard let s = State(rawValue: prefs.string(forKey: "state") ?? "IDLE"), s != .IDLE else { return }
        started = (prefs.object(forKey: "started") as? NSNumber)?.int64Value ?? 0
        pausedTotal = (prefs.object(forKey: "pausedTotal") as? NSNumber)?.int64Value ?? 0
        pausedAt = (prefs.object(forKey: "pausedAt") as? NSNumber)?.int64Value ?? 0
        fixes = []; distance = 0; ascent = 0; descent = 0; climbBase = nil
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let v = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                guard v.count >= 5, let lon = Double(v[0]), let lat = Double(v[1]), let p = Coordinate.valid(lon, lat), let t = Int64(v[3]) else { continue }
                add(Fix(point: p, altitude: Double(v[2]), time: t, accuracy: Double(v[4]) ?? 0), live: false)
            }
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
    func start() {
        if state != .IDLE { return }
        fixes = []; distance = 0; ascent = 0; descent = 0; speed = 0; climbBase = nil; accuracy = nil; altitude = nil
        started = Recorder.now(); pausedTotal = 0; pausedAt = 0; state = .RECORDING
        try? Data().write(to: file); save(); startUpdates(); changed()
    }
    func pause() { if state != .RECORDING { return }; state = .PAUSED; pausedAt = Recorder.now(); speed = 0; save(); stopUpdates(); changed() }
    func resume() { if state != .PAUSED { return }; pausedTotal += Recorder.now() - pausedAt; state = .RECORDING; climbBase = nil; save(); startUpdates(); changed() }
    /// Ends the recording: its points (or none), and the file is cleared.
    func stop() -> [Fix] {
        let out = fixes
        state = .IDLE; fixes = []; distance = 0; ascent = 0; descent = 0; speed = 0
        try? FileManager.default.removeItem(at: file); save(); stopUpdates(); changed()
        return out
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
    /// Over a kilometre at more than 250 km/h: no one walked it.
    static func jump(_ a: Fix, _ b: Fix) -> Bool {
        let m = FieldGeo.meters(a.point, b.point); if m < 1000 { return false }
        let s = Double(b.time - a.time) / 1000
        return s <= 0 || m / s > 70
    }
    private func location(_ l: CLLocation) {
        if state != .RECORDING { return }
        let acc = l.horizontalAccuracy >= 0 ? l.horizontalAccuracy : nil
        accuracy = acc
        let alt: Double? = l.verticalAccuracy >= 0 ? l.altitude : nil
        altitude = alt
        if let a = acc, a > 50 { changed(); return }
        // A cached fix from before the recording (where the phone last was): not part of it.
        if Int64(l.timestamp.timeIntervalSince1970 * 1000) < started - 60_000 { changed(); return }
        guard let p = Coordinate.valid(l.coordinate.longitude, l.coordinate.latitude) else { return }
        let fix = Fix(point: p, altitude: alt, time: Int64(l.timestamp.timeIntervalSince1970 * 1000), accuracy: acc ?? 0)
        let last = fixes.last
        if let last = last, FieldGeo.meters(last.point, fix.point) < max(3, fix.accuracy * 0.5) { speed = max(0, l.speed); changed(); return }
        add(fix, live: true)
        if l.speed >= 0 { speed = l.speed }
        else if let last = last, fix.time > last.time { speed = FieldGeo.meters(last.point, fix.point) / (Double(fix.time - last.time) / 1000) }
        else { speed = 0 }
        let line = "\(p.longitude),\(p.latitude),\(alt.map { String($0) } ?? ""),\(fix.time),\(fix.accuracy)\n"
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
        else { try? Data(line.utf8).write(to: file) }
        changed()
    }
    private func add(_ fix: Fix, live: Bool) {
        if let last = fixes.last, Recorder.jump(last, fix) {
            // An impossible move (a bad first fix, or the GPS finding itself again): not walked.
            // At the start, the fixes before it were the wrong place; later, a gap in the track.
            if fixes.count <= 2 { fixes = []; distance = 0; ascent = 0; descent = 0 }
            climbBase = nil
        } else if let last = fixes.last { distance += FieldGeo.meters(last.point, fix.point) }
        fixes.append(fix)
        if let h = fix.altitude {
            if let base = climbBase {
                if h - base >= Recorder.CLIMB_STEP { ascent += h - base; climbBase = h }
                else if base - h >= Recorder.CLIMB_STEP { descent += base - h; climbBase = h }
            } else { climbBase = h }
        }
        if !live { altitude = fix.altitude }
    }
    /// "Track 7 Dec 14:05".
    func defaultName(_ millis: Int64? = nil) -> String {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        return "Track " + f.string(from: Date(timeIntervalSince1970: Double(millis ?? started) / 1000))
    }
}
