import Foundation

/// MapLibre GL JS handler_inertia.ts defaults, in logical screen pixels. (GestureMotion.kt)
final class GestureMotion {
    struct Sample { let time: Int64, x: Double, y: Double, zoom: Double, bearing: Double, pitch: Double }
    struct Coast: Equatable { let duration: Int64, x: Double, y: Double, zoom: Double, bearing: Double, pitch: Double }
    private var samples: [Sample] = []
    func clear() { samples.removeAll() }
    func record(_ sample: Sample) {
        while let f = samples.first, sample.time - f.time > 160 { samples.removeFirst() }
        if samples.last?.time == sample.time { samples.removeLast() }
        samples.append(sample)
        while samples.count > 64 { samples.removeFirst() }
    }
    private func ease(_ amount: Double, _ elapsed: Int64, _ deceleration: Double, _ maxSpeed: Double) -> (Double, Double) {
        let speed = (amount * 0.3 / (Double(max(1, elapsed)) / 1000.0)).coerceIn(-maxSpeed, maxSpeed)
        let duration = abs(speed) / (deceleration * 0.3)
        return (speed * duration / 2, duration * 1000)
    }
    func finish(_ now: Int64) -> Coast? {
        while let f = samples.first, now - f.time > 160 { samples.removeFirst() }
        if samples.count < 2 { clear(); return nil }
        let rows = samples
        var first = max(0, rows.count - 2)
        while first > 0 && rows[first - 1].time >= now - 60 { first -= 1 }
        let a = rows[first], b = rows.last!, elapsed = now - a.time
        let dx = b.x - a.x, dy = b.y - a.y, distance = hypot(dx, dy)
        let pan = ease(distance, elapsed, 2500.0, 1400.0)
        let zoom = ease(b.zoom - a.zoom, elapsed, 20.0, 1400.0)
        let bearing = ease(b.bearing - a.bearing, elapsed, 1000.0, 360.0)
        let pitch = ease(b.pitch - a.pitch, elapsed, 1000.0, 90.0)
        clear()
        let duration = jround(max(pan.1, zoom.1, bearing.1, pitch.1))
        if duration < 16 { return nil }
        return Coast(duration: duration, x: distance > 0 ? dx / distance * pan.0 : 0.0, y: distance > 0 ? dy / distance * pan.0 : 0.0, zoom: zoom.0, bearing: bearing.0.coerceIn(-179.0, 179.0), pitch: pitch.0)
    }
}

/// MapLibre's pinch/rotation activation and deliberate two-finger tilt detection.
/// Logical pixels; tilt/rotation signs match its screen axes. (GestureMotion.kt)
final class TwoFingerGesture {
    struct Delta: Equatable { let zoom: Double, bearing: Double, pitch: Double, tilting: Bool }
    private var ax = 0.0, ay = 0.0, bx = 0.0, by = 0.0
    private var startSpan = 1.0, span = 1.0, minSpan = 1.0, angle = 0.0, startAngle = 0.0
    private var zooming = false, rotating = false, tilt: Bool?, firstMove: Int64?
    func start(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        ax = x0; ay = y0; bx = x1; by = y1
        span = max(0.001, hypot(bx - ax, by - ay)); startSpan = span; minSpan = span
        angle = atan2(by - ay, bx - ax); startAngle = angle
        zooming = false; rotating = false; tilt = abs(by - ay) > abs(bx - ax) ? false : nil; firstMove = nil
    }
    func move(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ time: Int64) -> Delta {
        let dax = x0 - ax, day = y0 - ay, dbx = x1 - bx, dby = y1 - by
        if tilt == nil {
            let a = hypot(dax, day) >= 2, b = hypot(dbx, dby) >= 2
            if a && b { tilt = abs(day) > abs(dax) && abs(dby) > abs(dbx) && (day > 0) == (dby > 0) }
            else if a || b { if firstMove == nil { firstMove = time }; if time - firstMove! >= 100 { tilt = false } }
        }
        let nextSpan = max(0.001, hypot(x1 - x0, y1 - y0)), nextAngle = atan2(y1 - y0, x1 - x0)
        let rotation = atan2(sin(nextAngle - angle), cos(nextAngle - angle))
        let totalRotation = atan2(sin(nextAngle - startAngle), cos(nextAngle - startAngle))
        minSpan = min(minSpan, nextSpan)
        if abs(log2(nextSpan / startSpan)) >= 0.1 { zooming = true }
        if abs(totalRotation) >= 50 / minSpan { rotating = true }
        let result = tilt == true ? Delta(zoom: 0, bearing: 0, pitch: -(day + dby) * 0.25, tilting: true)
            : Delta(zoom: zooming ? log2(nextSpan / span) : 0.0, bearing: rotating ? -rotation.degrees : 0.0, pitch: 0, tilting: false)
        if tilt != nil { ax = x0; ay = y0; bx = x1; by = y1 }
        span = nextSpan; angle = nextAngle
        return result
    }
}
