import BackgroundTasks
import UIKit

/// Keeps an offline download going with the phone locked or another app in front
/// (DownloadKeeper.kt). iOS 26 on: a continued processing task, which iOS shows with its
/// progress on the Lock Screen and in the Dynamic Island. Before: about half a minute more in
/// the background, then the download waits and carries on when the app is opened again (the
/// screen is kept awake while it runs). The work itself stays in TileLoader. Main thread only.
enum DownloadKeeper {
    private static var identifier: String { (Bundle.main.bundleIdentifier ?? "nz.razorbackmaps.app") + ".download" }
    private static var running = false, title = "", note = "", fraction = 0.0
    private static var grace = UIBackgroundTaskIdentifier.invalid
    private static var registered = false, asked = false
    private static var observers: [NSObjectProtocol] = []
    /// The iOS 26 task while iOS runs one (BGContinuedProcessingTask).
    private static var task: BGTask?

    /// At launch (iOS takes registrations only then).
    static func register() {
        guard #available(iOS 26.0, *) else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { t in
            guard running, let t = t as? BGContinuedProcessingTask else { t.setTaskCompleted(success: true); return }
            task = t
            t.progress.totalUnitCount = 1000
            // iOS needs the time, or it was dismissed there: the download waits until the app is open.
            t.expirationHandler = { DispatchQueue.main.async { if task === t { task = nil }; t.setTaskCompleted(success: false); awake() } }
            show(); awake()
        }
    }
    static func begin(_ name: String) {
        running = true; title = name; note = "Starting…"; fraction = 0
        if observers.isEmpty {
            let c = NotificationCenter.default
            observers = [c.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in hold() },
                         c.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in letGo() }]
        }
        if #available(iOS 26.0, *), registered, task == nil, !asked {
            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Downloading \(name)", subtitle: note)
            do { try BGTaskScheduler.shared.submit(request); asked = true } catch { NSLog("Razorback: no background download: %@", "\(error)") }
        }
        show(); awake()
    }
    /// [fraction]: of the map, or nil while the smaller parts come first.
    static func progress(_ text: String, _ fraction: Double?) {
        if !running { return }
        note = text; if let f = fraction { self.fraction = f }
        show()
    }
    static func end(_ success: Bool) {
        running = false; asked = false
        if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask {
            if success { t.progress.completedUnitCount = t.progress.totalUnitCount; t.updateTitle(title, subtitle: "Saved for offline use") }
            t.setTaskCompleted(success: success)
        }
        if #available(iOS 26.0, *), registered, task == nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        task = nil; letGo(); awake()
    }
    private static func show() {
        guard #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask else { return }
        t.progress.completedUnitCount = Int64(fraction * 1000); t.updateTitle("Downloading \(title)", subtitle: note)
    }
    private static func awake() { UIApplication.shared.isIdleTimerDisabled = running && task == nil }
    private static func hold() {
        guard running, task == nil, grace == .invalid else { return }
        grace = UIApplication.shared.beginBackgroundTask(withName: "Offline download") { letGo() }
    }
    private static func letGo() { if grace != .invalid { UIApplication.shared.endBackgroundTask(grace); grace = .invalid } }
}
