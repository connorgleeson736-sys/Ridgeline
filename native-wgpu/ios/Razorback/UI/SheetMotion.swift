import UIKit

/// How every bottom bar moves (SheetMotion.kt): track, route, offline and tool bars. Where a
/// release settles, the slide to a stop, and a swipe down past the lowest stop (the tab:
/// only the grip row showing) that closes the bar.
enum SheetMotion {
    /// The slide to a stop, as the track bar always did.
    static let slideTime: TimeInterval = 0.22
    static let closeTime: TimeInterval = 0.18
    /// The grip row every bar starts with, and the lowest stop (the tab).
    static let tab: CGFloat = 28

    /// The stop a release settles at, as an index into [stops] (heights shown, lowest first),
    /// or -1 to close. [speed]: upward points a second; [moved]: how far the finger went up
    /// (negative down); [level]: the stop the drag began at. A fling is projected to where it
    /// would coast to; a hard one can skip a stop; a pull of 32 pt moves at least one stop.
    /// Below the tab, or flung down from it, the bar closes.
    static func release(_ stops: [CGFloat], shown: CGFloat, speed: CGFloat, moved: CGFloat, level: Int, closable: Bool) -> Int {
        guard !stops.isEmpty else { return -1 }
        if closable && (shown < stops[0] * 0.6 || (level == 0 && moved < -16 && shown <= stops[0] + 8) || (level == 0 && speed < -900 && moved < 0)) { return -1 }
        func nearest(_ h: CGFloat) -> Int { stops.indices.min { abs(stops[$0] - h) < abs(stops[$1] - h) }! }
        let near = nearest(shown), far = nearest(shown + speed * 0.3)
        let hard = abs(speed) > 2200
        let next: Int
        if hard && abs(far - level) >= 2 && (far > level) == (speed > 0) { next = far }
        else if moved > 32 && near <= level { next = level + 1 }
        else if moved < -32 && near >= level { next = level - 1 }
        else { next = near }
        return next.coerceIn(0, stops.count - 1)
    }

    /// Slides [view] to a vertical shift of [ty]; [follow] each frame as drawn, [end] once there.
    static func slide(_ view: UIView, to ty: CGFloat, duration: TimeInterval = slideTime, follower: SlideFollower, follow: @escaping (CGFloat) -> Void, end: (() -> Void)? = nil) {
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            view.transform = CGAffineTransform(translationX: 0, y: ty)
        }) { _ in end?() }
        follower.follow(view, for: duration, follow)
    }
}
