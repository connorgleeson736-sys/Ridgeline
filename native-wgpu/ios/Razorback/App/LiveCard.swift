import ActivityKit
import UIKit

/// Keeps the recording's Live Activity (RazorbackCard) up to date: the walk on the Lock
/// Screen and in the Dynamic Island, as Android's notification (RecordingNotice.kt).
@available(iOS 16.2, *)
@MainActor
final class LiveCard {
    static let shared = LiveCard()
    private var activity: Activity<RecordingActivity>?
    /// The recording ([Recorder.started]) the card is for, and when the card was put up.
    private var of: Int64 = 0, since = Date.distantPast
    private var shown: RecordingActivity.ContentState?, shownAt = Date.distantPast
    private var late: DispatchWorkItem?
    private var recorder: Recorder { Recorder.shared }
    /// Notes for the UI tests' card.log.
    private func note(_ words: String) {
        #if DEBUG
        NSLog("Razorback card: %@", words)
        #endif
    }
    /// The least time between two updates (pausing and stopping show at once).
    private static let every = 5.0
    /// iOS takes a card away after eight hours: opened after this long, the app puts up a new one.
    private static let renew = 6.0 * 3600

    /// At launch.
    func begin() {
        recorder.restore() // any recording the app was closed in
        let old = Activity<RecordingActivity>.activities
        if recorder.state != .IDLE, let a = old.first(where: { $0.activityState == .active }) {
            activity = a; of = recorder.started; shown = a.content.state
            // How long it has been up is not known: as long as the recording, at most.
            since = Date(timeIntervalSince1970: Double(recorder.started) / 1000)
        }
        for a in old where a.id != activity?.id { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        recorder.listen { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.opened() }
        }
        changed()
    }
    /// The app is in front (the only time iOS lets a card be put up).
    private func opened() {
        guard recorder.state != .IDLE else { return }
        if let a = activity, of == recorder.started, Date().timeIntervalSince(since) > LiveCard.renew {
            activity = nil; of = 0
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        changed()
    }
    private func changed() {
        if recorder.state == .IDLE {
            late?.cancel(); late = nil; shown = nil; of = 0; CardMapImage.shared.clear()
            if let a = activity { activity = nil; Task { await a.end(nil, dismissalPolicy: .immediate) } }
            return
        }
        if of != recorder.started { put(); map(); return }
        // Swiped away by its owner, it stays away for this recording.
        guard let a = activity, a.activityState == .active else { return }
        let paused = recorder.state == .PAUSED, wait = LiveCard.every - Date().timeIntervalSince(shownAt)
        if shown?.paused == paused && wait > 0 {
            if late == nil {
                let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.late = nil; self?.changed() } }
                late = w; DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
            }
            return
        }
        map()
        let next = state()
        shownAt = Date()
        if next == shown { return }
        shown = next; note("update: \(next.distance) paused \(next.paused) \(next.map ?? "")")
        Task { await a.update(ActivityContent(state: next, staleDate: nil)) }
    }
    /// The card's map asked for, where it is to show; a new one shows at once.
    private func map() {
        guard recorder.showsPosition, recorder.showsMap else { return }
        CardMapImage.shared.ask(recorder.mapStep) { [weak self] new in if new, let s = self, s.recorder.state != .IDLE { s.shownAt = .distantPast; s.changed() } }
    }
    private func put() {
        guard UIApplication.shared.applicationState != .background, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let a = activity { activity = nil; Task { await a.end(nil, dismissalPolicy: .immediate) } }
        let first = state()
        do {
            activity = try Activity.request(attributes: RecordingActivity(), content: ActivityContent(state: first, staleDate: nil))
            of = recorder.started; since = Date(); shown = first; shownAt = Date()
        } catch { NSLog("Razorback: no Lock Screen card: %@", "\(error)") }
    }
    private func state() -> RecordingActivity.ContentState {
        let r = recorder, paused = r.state == .PAUSED, elapsed = r.elapsed()
        let card = RecordingCard.of(paused, r.fixes, r.guide, r.showsPosition)
        // To the second, so that the clock's start does not make every state a new one.
        let started = (Double(Recorder.now() - elapsed) / 1000).rounded()
        return RecordingActivity.ContentState(
            title: card.title, note: card.note, graph: card.graph, done: (card.done * 200).rounded() / 200, paused: paused,
            started: Date(timeIntervalSince1970: started), elapsed: paused ? FieldGeo.duration(elapsed) : "",
            distance: FieldGeo.distance(r.distance), climbed: FieldGeo.height(r.ascent), height: r.altitude.map { FieldGeo.height($0) } ?? "—",
            following: r.guide != nil, showsMap: r.showsPosition && CardFiles.folder != nil ? r.showsMap : nil,
            map: r.showsPosition && r.showsMap ? CardMapImage.shared.file : nil, span: CardMap.label(r.mapStep, r.guide != nil),
            missing: r.showsPosition && r.showsMap && CardMapImage.shared.missing, zoomRight: CardMapImage.shared.buttonRight)
    }
    /// The card's Pause: done, and shown, before iOS may put the app back to sleep.
    func pauseFromCard() async {
        note("pause"); recorder.restore(); recorder.pause()
        if recorder.state == .PAUSED { await show() }
    }
    func swapFromCard() async { note("swap"); recorder.restore(); recorder.showsMap.toggle(); await redraw() }
    func zoomFromCard() async { note("zoom"); recorder.restore(); recorder.mapStep += 1; await redraw() }
    /// The map as now chosen, drawn before the card changes.
    private func redraw() async {
        if recorder.showsPosition && recorder.showsMap {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in CardMapImage.shared.ask(recorder.mapStep, quick: true) { _ in c.resume() } }
        }
        note("drawn \(CardMapImage.shared.file ?? "none")")
        // Then, with what was missing fetched, again.
        if recorder.state != .IDLE { await show(); map() }
    }
    private func show() async {
        guard let a = activity ?? Activity<RecordingActivity>.activities.first else { return }
        let next = state()
        shown = next; shownAt = Date()
        note("tap shown: \(next.span ?? "") paused \(next.paused) \(next.map ?? "") \(a.activityState)")
        await a.update(ActivityContent(state: next, staleDate: nil))
        note("tap done: \(a.content.state.span ?? "") paused \(a.content.state.paused)")
    }
    /// A link from the card.
    static func opened(_ url: URL) -> Bool {
        guard url.scheme == RecordingActivity.open.scheme else { return false }
        Recorder.shared.restore()
        if url == RecordingActivity.pause { Recorder.shared.pause() }
        if url == RecordingActivity.resume { Recorder.shared.resume() }
        if url == RecordingActivity.swap { Task { await shared.swapFromCard() } }
        if url == RecordingActivity.zoom { Task { await shared.zoomFromCard() } }
        return true
    }
}
