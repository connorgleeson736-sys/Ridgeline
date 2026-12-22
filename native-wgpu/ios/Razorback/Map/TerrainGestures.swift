import UIKit

/// The map's touch handling (TerrainView.kt's mapTouch): one finger pans with the
/// ground under it; two fingers pinch, rotate, or (both moving the same way up or
/// down) tilt about the map centre; release coasts as MapLibre's inertia; a double
/// tap zooms in. The camera is anchored to the ground point touched (picked from
/// the drawn terrain), in pixels as on Android.
final class TerrainGestures {
    unowned let view: TerrainView
    private let motion = GestureMotion()
    private let twoFingers = TwoFingerGesture()
    private var touches: [UITouch] = []
    private var anchor: CameraMath.Anchor?
    private var touchX = 0.0, touchY = 0.0, touchZoom = 0.0
    private var touchBearing: Float = 0, touchPitch: Float = 0
    private var tilting = false
    private var coast: (start: CFTimeInterval, coast: GestureMotion.Coast, x: Double, y: Double, zoom: Double, bearing: Float, pitch: Float, curve: (Double, Double, Double, Double))?
    private var lastTap: (time: CFTimeInterval, x: Double, y: Double)?
    /// Two fingers lifting one after the other (Android's MultiRelease): the pinch's own
    /// coast, kept for the last finger if it lifts within 60 ms.
    private var multiRelease: (time: CFTimeInterval, coast: GestureMotion.Coast, anchor: CameraMath.Anchor, x: Double, y: Double, zoom: Double, bearing: Float, pitch: Float)?
    private var downAt: (time: CFTimeInterval, x: Double, y: Double)?
    var maxZoom = 19.0
    /// A single tap, once no second tap followed (pixels; Android's onSingleTapConfirmed).
    var onTap: (Double, Double) -> Void = { _, _ in }
    private var pendingTap: DispatchWorkItem?
    /// A waypoint being dragged (route editing): the finger moves it, not the map.
    private var dragging = false, dragMoved = false, dragStart = (0.0, 0.0)
    private(set) var active = false
    /// Painting (the offline painter): a press held still for HOLD_TO_PAINT starts a stroke.
    private var painting = false, hold: DispatchWorkItem?, holdStart = (0.0, 0.0), holdLast = (0.0, 0.0)
    /// Press and hold (the point card): a still finger for LONG_PRESS seconds, longer than the
    /// system's long press so a slow tap or a pause before panning does not open it.
    private var press: DispatchWorkItem?, pressStart = (0.0, 0.0)
    static let LONG_PRESS = 0.8
    private func disarmPress() { press?.cancel(); press = nil }
    private func armPress(_ x: Double, _ y: Double) {
        disarmPress(); pressStart = (x, y)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.press != nil, self.touches.count == 1, let handler = self.view.onLongPress else { return }
            self.press = nil
            self.pendingTap?.cancel(); self.pendingTap = nil; self.downAt = nil; self.lastTap = nil
            self.motion.clear(); self.coast = nil
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            handler(self.pressStart.0, self.pressStart.1)
        }
        press = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TerrainGestures.LONG_PRESS, execute: work)
    }
    init(_ view: TerrainView) { self.view = view }
    private func disarmHold() { hold?.cancel(); hold = nil }
    private func armHold(_ x: Double, _ y: Double) {
        disarmHold(); holdStart = (x, y); holdLast = (x, y)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.hold != nil, let paint = self.view.paintTouch, self.touches.count == 1 else { return }
            self.hold = nil; self.painting = true
            // End the map gesture the hold began, then paint from here.
            self.pendingTap?.cancel(); self.pendingTap = nil; self.downAt = nil
            self.motion.clear(); self.coast = nil; self.end()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            paint(TerrainView.PAINT_START, self.holdLast.0, self.holdLast.1)
        }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TerrainView.HOLD_TO_PAINT, execute: work)
    }

    private var scale: Double { view.pixelScaleValue }
    private func pixels(_ t: UITouch) -> (Double, Double) { let p = t.location(in: view); return (Double(p.x) * scale, Double(p.y) * scale) }
    /// The time of the touches being handled (UITouch.timestamp, the same clock as
    /// CACurrentMediaTime), as Android's event times: speeds from when the finger moved.
    private var eventTime: TimeInterval?
    private func now() -> Int64 { Int64((eventTime ?? CACurrentMediaTime()) * 1000) }
    private func stamp(_ touches: Set<UITouch>) { eventTime = touches.map { $0.timestamp }.max() }
    private func record() { motion.record(.init(time: now(), x: touchX / scale, y: touchY / scale, zoom: touchZoom, bearing: Double(touchBearing), pitch: Double(touchPitch))) }

    /// A new gesture from the fingers now down. The motion samples start again, as on
    /// Android: samples from before a finger went down or lifted would read the jump
    /// from the old focus to the new one as a fling.
    private func begin(_ x: Double, _ y: Double) {
        coast = nil; multiRelease = nil
        motion.clear()
        active = true
        let pose = view.pose
        touchX = x; touchY = y; touchZoom = pose.zoom; touchBearing = pose.bearing; touchPitch = pose.pitch
        let (w, h) = view.pixelDimensions
        anchor = CameraMath.anchor(pose, w, h, scale, x, y)
        // The ground actually drawn under the finger (terrain height), as Android's pickSnapshot.
        if let height = view.pickHeight(x, y), let real = CameraMath.anchor(pose, w, h, scale, x, y, height) { anchor = real }
        record()
    }
    private func apply() {
        guard let a = anchor else { return }
        let (w, h) = view.pixelDimensions
        let pose = view.pose.copy(zoom: touchZoom, bearing: touchBearing, pitch: touchPitch)
        if let next = CameraMath.anchored(pose, a, w, h, scale, touchX, touchY), next != view.pose { view.pose = next }
    }
    private func focus(excluding skip: UITouch? = nil) -> (Double, Double) {
        var x = 0.0, y = 0.0, n = 0.0
        for t in touches where t !== skip { let p = pixels(t); x += p.0; y += p.1; n += 1 }
        return n > 0 ? (x / n, y / n) : (touchX, touchY)
    }

    func began(_ new: Set<UITouch>) {
        stamp(new); defer { eventTime = nil }
        for t in new where !touches.contains(where: { $0 === t }) { touches.append(t) }
        if touches.count == 1 && view.paintTouch != nil { let (x, y) = pixels(touches[0]); armHold(x, y) }
        else { disarmHold() }
        if touches.count == 1 && view.paintTouch == nil && !view.routeEditing && view.onLongPress != nil { let (x, y) = pixels(touches[0]); armPress(x, y) }
        else { disarmPress() }
        if painting && touches.count >= 2 {
            // A second finger: keep the stroke, then move the map from both fingers.
            painting = false
            let (x, y) = pixels(touches[0]); view.paintTouch?(TerrainView.PAINT_END, x, y)
        }
        if touches.count == 1 && view.routeEditing {
            let (x, y) = pixels(touches[0])
            let index = view.nearestWaypoint(x, y)
            if index >= 0 && view.onWaypointDragStart?(index) == true {
                coast = nil; dragging = true; dragMoved = false; dragStart = (x, y); downAt = (CACurrentMediaTime(), x, y); return
            }
        }
        if dragging && touches.count > 1 { dragging = false; view.onWaypointDragEnd?(false) }
        if touches.count == 1 {
            let (x, y) = pixels(touches[0])
            tilting = false
            if let last = lastTap, hypot(x - last.x, y - last.y) >= 40 * scale { pendingTap?.cancel(); pendingTap = nil }
            downAt = (CACurrentMediaTime(), x, y)
            begin(x, y)
        } else if touches.count >= 2 {
            tilting = false; downAt = nil; pendingTap?.cancel(); pendingTap = nil
            let f = focus(); begin(f.0, f.1)
            let a = pixels(touches[0]), b = pixels(touches[1])
            twoFingers.start(a.0 / scale, a.1 / scale, b.0 / scale, b.1 / scale)
        }
    }
    func moved(_ changed: Set<UITouch>) {
        stamp(changed); defer { eventTime = nil }
        if painting, let t = touches.first {
            let (x, y) = pixels(t); view.paintTouch?(TerrainView.PAINT_MOVE, x, y); return
        }
        if press != nil, let t = touches.first {
            let (x, y) = pixels(t)
            if hypot(x - pressStart.0, y - pressStart.1) > 10 * scale { disarmPress() }
        }
        if hold != nil, let t = touches.first {
            let (x, y) = pixels(t); holdLast = (x, y)
            if hypot(x - holdStart.0, y - holdStart.1) > 8 * scale { disarmHold() }
        }
        if dragging, let t = touches.first {
            let (x, y) = pixels(t)
            dragMoved = dragMoved || hypot(x - dragStart.0, y - dragStart.1) >= 3 * scale
            if dragMoved, let hit = view.pick(x, y) { view.onWaypointDrag?(Coordinate(hit.0, hit.1)) }
            return
        }
        if touches.count == 1 {
            let (x, y) = pixels(touches[0])
            if let d = downAt, hypot(x - d.x, y - d.y) > 10 * scale { downAt = nil }
            touchX = x; touchY = y; apply(); record()
        } else if touches.count >= 2 {
            let a = pixels(touches[0]), b = pixels(touches[1])
            let delta = twoFingers.move(a.0 / scale, a.1 / scale, b.0 / scale, b.1 / scale, now())
            if delta.tilting && !tilting {
                // Tilt pivots about the map centre, not the finger centroid (MapLibre's touchPitch).
                tilting = true; motion.clear()
                let (w, h) = view.pixelDimensions
                touchX = Double(w) * 0.5; touchY = Double(h) * 0.5 * (1 - CameraMath.shift)
                let pose = view.pose
                anchor = CameraMath.Anchor(mx: (pose.longitude + 180) / 360, my: CameraMath.mercatorY(pose.latitude), elevation: Double(pose.elevation))
                record()
            }
            touchZoom = (touchZoom + delta.zoom).coerceIn(4.0, maxZoom)
            touchBearing += Float(delta.bearing); touchPitch = (touchPitch + Float(delta.pitch)).coerceIn(0, 85)
            if !delta.tilting { let f = focus(); touchX = f.0; touchY = f.1 }
            apply(); record()
        }
    }
    func ended(_ gone: Set<UITouch>, cancelled: Bool) {
        stamp(gone); defer { eventTime = nil }
        let remaining = touches.filter { t in !gone.contains(where: { $0 === t }) }
        disarmHold(); disarmPress()
        if painting {
            touches = remaining
            if remaining.isEmpty {
                painting = false
                let (x, y) = gone.first.map { pixels($0) } ?? holdLast
                view.paintTouch?(cancelled ? TerrainView.PAINT_CANCEL : TerrainView.PAINT_END, x, y)
            }
            return
        }
        if dragging {
            if remaining.isEmpty || cancelled {
                touches = remaining; dragging = false
                if cancelled { view.onWaypointDragEnd?(false); return }
                if dragMoved, let t = gone.first, let hit = view.pick(pixels(t).0, pixels(t).1) { view.onWaypointDrag?(Coordinate(hit.0, hit.1)) }
                view.onWaypointDragEnd?(true)
                if !dragMoved { view.onMapTap?(dragStart.0, dragStart.1, view.nearestWaypoint(dragStart.0, dragStart.1)) }
                return
            }
            touches = remaining; return
        }
        if remaining.isEmpty {
            touches = []
            if cancelled { motion.clear(); end(); return }
            // Drawing a route: every tap adds or selects at once (no double-tap zoom).
            if view.routeEditing, let d = downAt, CACurrentMediaTime() - d.time < 0.5 {
                motion.clear(); end(); view.onMapTap?(d.x, d.y, view.nearestWaypoint(d.x, d.y)); return
            }
            // A tap: a double tap zooms in about the tapped point.
            if let d = downAt, CACurrentMediaTime() - d.time < 0.3 {
                if let last = lastTap, d.time - last.time < 0.3, hypot(d.x - last.x, d.y - last.y) < 40 * scale {
                    lastTap = nil; motion.clear(); pendingTap?.cancel(); pendingTap = nil
                    ease(zoom: (view.pose.zoom + 1).coerceIn(4.0, maxZoom), d.x, d.y); return
                }
                lastTap = (d.time, d.x, d.y)
                let tap = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.pendingTap = nil
                    if let handler = self.view.onMapTap { handler(d.x, d.y, self.view.nearestWaypoint(d.x, d.y)) } else { self.onTap(d.x, d.y) }
                }
                pendingTap?.cancel(); pendingTap = tap
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: tap)
            }
            if let m = multiRelease, CACurrentMediaTime() - m.time <= 0.06 {
                // The second finger of a pinch, just after the first: the pinch's coast.
                multiRelease = nil; anchor = m.anchor
                touchX = m.x; touchY = m.y; touchZoom = m.zoom; touchBearing = m.bearing; touchPitch = m.pitch
                startCoast(m.coast, inertia: true); return
            }
            multiRelease = nil
            if let c = motion.finish(now()) { startCoast(c, inertia: true) } else { end() }
            return
        }
        let release: (time: CFTimeInterval, coast: GestureMotion.Coast, anchor: CameraMath.Anchor, x: Double, y: Double, zoom: Double, bearing: Float, pitch: Float)?
        if touches.count == 2, !cancelled, let c = motion.finish(now()), let a = anchor {
            release = (CACurrentMediaTime(), c, a, touchX, touchY, touchZoom, touchBearing, touchPitch)
        } else { release = nil }
        touches = remaining
        // A finger lifted: carry on from the others as if they had just gone down.
        let f = focus(); begin(f.0, f.1)
        multiRelease = release
        if touches.count >= 2 { let a = pixels(touches[0]), b = pixels(touches[1]); twoFingers.start(a.0 / scale, a.1 / scale, b.0 / scale, b.1 / scale) }
    }
    private func end() { active = false; anchor = nil; view.gestureEnded() }

    // ---- Animation (coast, eased zoom) ----
    private func startCoast(_ c: GestureMotion.Coast, inertia: Bool) {
        coast = (CACurrentMediaTime(), c, touchX, touchY, touchZoom, touchBearing, touchPitch, inertia ? (0, 0, 0.3, 1) : (0.25, 0.1, 0.25, 1))
    }
    /// Zoom (and turn and tilt) to [zoom] about a point, over 300 ms (Android's easeControls).
    func ease(zoom: Double, bearing: Float? = nil, pitch: Float? = nil, _ x: Double, _ y: Double) {
        let pose = view.pose
        if zoom == pose.zoom && (bearing ?? pose.bearing) == pose.bearing && (pitch ?? pose.pitch) == pose.pitch { return }
        begin(x, y)
        startCoast(GestureMotion.Coast(duration: 300, x: 0, y: 0, zoom: zoom - pose.zoom, bearing: Double((bearing ?? pose.bearing) - pose.bearing), pitch: Double((pitch ?? pose.pitch) - pose.pitch)), inertia: false)
    }
    /// The tilt set from outside (flat or tilted) while a coast or ease runs keeps: the coast held
    /// the tilt it started with, so going 2D just as the map turned north (the Region tab,
    /// a page's download frame) was undone and the map stayed tilted.
    func tiltChanged(_ pitch: Float) {
        touchPitch = pitch
        if let c = coast {
            coast!.pitch = pitch
            coast!.coast = GestureMotion.Coast(duration: c.coast.duration, x: c.coast.x, y: c.coast.y, zoom: c.coast.zoom, bearing: c.coast.bearing, pitch: 0)
        }
    }
    /// Advances a coast; called every frame. True while animating.
    @discardableResult func step() -> Bool {
        guard let c = coast else { return false }
        let elapsed = (CACurrentMediaTime() - c.start) * 1000
        let f = min(1, elapsed / Double(c.coast.duration)), t = TerrainGestures.bezier(c.curve, f)
        touchX = c.x + c.coast.x * scale * t; touchY = c.y + c.coast.y * scale * t
        touchZoom = (c.zoom + c.coast.zoom * t).coerceIn(4.0, maxZoom)
        touchBearing = c.bearing + Float(c.coast.bearing * t); touchPitch = (c.pitch + Float(c.coast.pitch * t)).coerceIn(0, 85)
        apply()
        if f >= 1 { coast = nil; end() }
        return true
    }
    /// A CSS cubic-bezier easing (Android's PathInterpolator) at time [x].
    static func bezier(_ c: (Double, Double, Double, Double), _ x: Double) -> Double {
        func at(_ a: Double, _ b: Double, _ t: Double) -> Double { let u = 1 - t; return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<40 { t = (lo + hi) / 2; if at(c.0, c.2, t) < x { lo = t } else { hi = t } }
        return at(c.1, c.3, t)
    }
}
