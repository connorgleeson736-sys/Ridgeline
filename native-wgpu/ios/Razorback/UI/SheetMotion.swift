import UIKit

/// How every bottom bar moves (SheetMotion.kt): track, route, offline and tool bars. Where a
/// release settles, the slide to a stop, and a firm swipe down from the lowest stop that
/// closes the bar.
enum SheetMotion {
    /// The slide to a stop, as the track bar always did.
    static let slideTime: TimeInterval = 0.22
    static let closeTime: TimeInterval = 0.18
    /// The grip row every bar starts with.
    static let grip: CGFloat = 28
    /// The lowest stop of every bar: a strip with the grab handle only (dragged or tapped up again).
    static let strip: CGFloat = 22
    /// At the lowest stop a bar's header (name, ×, back, tabs) fades away, leaving the handle; back up, it returns.
    static func stripHeader(_ views: [UIView], hidden: Bool) {
        for v in views {
            if hidden {
                if !v.isHidden && v.alpha > 0 { UIView.animate(withDuration: 0.14, animations: { v.alpha = 0 }) { _ in if v.alpha == 0 { v.isUserInteractionEnabled = false } } }
            } else if v.alpha < 1 {
                v.isUserInteractionEnabled = true
                UIView.animate(withDuration: 0.14) { v.alpha = 1 }
            }
        }
    }

    /// The stop a release settles at, as an index into [stops] (heights shown, lowest first),
    /// or -1 to close. [speed]: upward points a second; [moved]: how far the finger went up
    /// (negative down); [level]: the stop the drag began at. A fling is projected to where it
    /// would coast to; a hard one can skip a stop; a pull of 32 pt moves at least one stop.
    /// From the lowest stop, pulled down 48 pt (or flung down, or let go below 60% of it) the
    /// bar closes.
    static func release(_ stops: [CGFloat], shown: CGFloat, speed: CGFloat, moved: CGFloat, level: Int, closable: Bool) -> Int {
        guard !stops.isEmpty else { return -1 }
        if closable && (shown < stops[0] * 0.6 || (level == 0 && moved < -48) || (level == 0 && speed < -900 && moved < -16)) { return -1 }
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

    /// Every bar's slide: Android's DecelerateInterpolator(1.6), fast at once and easing
    /// into the stop (UIKit's ease-out starts too gently, so a bar seemed to lag the finger).
    /// Property animations are additive: a slide that interrupts another carries its speed on.
    static func animate(_ duration: TimeInterval, _ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        let a = UIViewPropertyAnimator(duration: duration, controlPoint1: CGPoint(x: 0.33, y: 1), controlPoint2: CGPoint(x: 0.68, y: 1), animations: animations)
        a.isUserInteractionEnabled = true
        a.addCompletion { position in completion?(position == .end) }
        a.startAnimation()
    }
    /// Slides [view] to a vertical shift of [ty]; [follow] each frame as drawn, [end] once there.
    static func slide(_ view: UIView, to ty: CGFloat, duration: TimeInterval = slideTime, follower: SlideFollower, follow: @escaping (CGFloat) -> Void, end: (() -> Void)? = nil) {
        animate(duration, { view.transform = CGAffineTransform(translationX: 0, y: ty) }) { _ in end?() }
        follower.follow(view, for: duration, follow)
    }
}
