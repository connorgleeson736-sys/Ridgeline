import Foundation

/// A point on the map (RouteDomain.kt's Coordinate): degrees, WGS84.
struct Coordinate: Hashable {
    let longitude: Double
    let latitude: Double
    init(_ longitude: Double, _ latitude: Double) {
        precondition(longitude.isFinite && latitude.isFinite && (-180.0...180.0).contains(longitude) && (-90.0...90.0).contains(latitude))
        self.longitude = longitude
        self.latitude = latitude
    }
    /// A coordinate, or nil where Kotlin's constructor would throw.
    static func valid(_ longitude: Double, _ latitude: Double) -> Coordinate? {
        longitude.isFinite && latitude.isFinite && (-180.0...180.0).contains(longitude) && (-90.0...90.0).contains(latitude) ? Coordinate(longitude, latitude) : nil
    }
    func inNewZealand() -> Bool { (165.0...180.0).contains(longitude) && (-49.0...(-33.0)).contains(latitude) }
    /// Matches Number(value.toFixed(6)) (BigDecimal HALF_UP on the exact binary value).
    func rounded() -> Coordinate { Coordinate(Coordinate.halfUp6(longitude), Coordinate.halfUp6(latitude)) }
    /// [x] rounded to 6 decimals, ties away from zero, on its exact binary expansion.
    static func halfUp6(_ x: Double) -> Double {
        // A double's exact decimal expansion below 180 needs at most ~60 places; %.70f prints it exactly.
        let digits = String(format: "%.70f", abs(x))
        guard let dot = digits.firstIndex(of: ".") else { return x }
        let whole = digits[..<dot]
        let frac = Array(digits[digits.index(after: dot)...])
        var kept = String(frac.prefix(6))
        var number = Decimal(string: "\(whole).\(kept)") ?? 0
        if frac.count > 6, let next = frac[6].wholeNumberValue, next >= 5 {
            number += Decimal(sign: .plus, exponent: -6, significand: 1)
        }
        kept = "\(number)"
        let value = Double(kept) ?? x
        return x < 0 ? -value : value
    }
}

/// Route geometry and profiles (RouteDomain.kt's NativeGeo).
enum NativeGeo {
    /// [time]: when a recording was there (epoch ms), for a recorded line's profile.
    /// [speed]: how fast it was going there, metres a second.
    struct ProfilePoint: Equatable { let point: Coordinate; let distance: Double; var height: Double? = nil; var time: Int64? = nil; var speed: Double? = nil }
    struct Totals: Equatable { let ascent: Double; let descent: Double; let high: Double?; let complete: Bool }
    struct Section: Equatable { let start: Double; let end: Double; let distance: Double; let ascent: Double; let descent: Double; let complete: Bool }

    static func profileAt(_ samples: [ProfilePoint], _ distance: Double) -> ProfilePoint? {
        if samples.isEmpty || !distance.isFinite { return nil }
        let d = distance.coerceIn(samples.first!.distance, samples.last!.distance)
        var lo = 0, hi = samples.lastIndex
        while lo < hi { let mid = (lo + hi) >> 1; if samples[mid].distance < d { lo = mid + 1 } else { hi = mid } }
        let b = samples[lo]
        if lo == 0 || b.distance == d { return b }
        let a = samples[lo - 1]
        let t = (d - a.distance) / (b.distance - a.distance)
        let height: Double? = (a.height != nil && b.height != nil) ? a.height! + (b.height! - a.height!) * t : nil
        var time: Int64?
        if let from = a.time, let to = b.time { time = from + Int64(Double(to - from) * t) }
        var speed: Double?
        if let from = a.speed, let to = b.speed { speed = from + (to - from) * t }
        return ProfilePoint(point: Coordinate(a.point.longitude + (b.point.longitude - a.point.longitude) * t, a.point.latitude + (b.point.latitude - a.point.latitude) * t), distance: d, height: height, time: time, speed: speed)
    }
    static func grade(_ samples: [ProfilePoint], _ distance: Double) -> Double? {
        if samples.count < 2 || !distance.isFinite { return nil }
        let lo = max(samples.first!.distance, distance - 10), hi = min(samples.last!.distance, distance + 10)
        if hi <= lo { return nil }
        if samples.contains(where: { $0.distance > lo && $0.distance < hi && $0.height == nil }) { return nil }
        guard let a = profileAt(samples, lo)?.height, let b = profileAt(samples, hi)?.height else { return nil }
        return (b - a) / (hi - lo) * 100
    }
    /// Same endpoint interpolation and missing-gap accounting as the Capacitor chart.
    static func section(_ samples: [ProfilePoint], _ a: Double, _ b: Double) -> Section? {
        if samples.isEmpty || !a.isFinite || !b.isFinite { return nil }
        let start = max(samples.first!.distance, min(a, b)), end = min(samples.last!.distance, max(a, b))
        if end <= start { return nil }
        let values = [profileAt(samples, start)!] + samples.filter { $0.distance > start && $0.distance < end } + [profileAt(samples, end)!]
        var ascent = 0.0, descent = 0.0, complete = true
        for i in 1..<values.count {
            guard let l = values[i - 1].height, let r = values[i].height else { complete = false; continue }
            let delta = r - l
            if delta > 0 { ascent += delta } else { descent -= delta }
        }
        return Section(start: start, end: end, distance: end - start, ascent: ascent, descent: descent, complete: complete)
    }
    static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p = (b.latitude - a.latitude).radians, q = (b.longitude - a.longitude).radians
        let h = pow(sin(p / 2), 2) + cos(a.latitude.radians) * cos(b.latitude.radians) * pow(sin(q / 2), 2)
        return 6371008.8 * 2 * atan2(sqrt(h), sqrt(max(0.0, 1 - h)))
    }
    static func length(_ points: [Coordinate]) -> Double {
        var sum = 0.0
        if points.count > 1 { for i in 1..<points.count { sum += distance(points[i - 1], points[i]) } }
        return sum
    }
    final class Locator {
        private let route: [Coordinate]
        private let distances: [Double]
        init(_ points: [Coordinate]) {
            route = points
            var d = [Double](repeating: 0, count: points.count)
            if points.count > 1 { for i in 1..<points.count { d[i] = d[i - 1] + NativeGeo.distance(points[i - 1], points[i]) } }
            distances = d
        }
        func at(_ distance: Double) -> Coordinate? {
            if route.isEmpty || !distance.isFinite { return nil }
            if route.count == 1 { return route[0] }
            let d = distance.coerceIn(0.0, distances.last!)
            var lo = 1, hi = route.lastIndex
            while lo < hi { let mid = (lo + hi) >> 1; if distances[mid] < d { lo = mid + 1 } else { hi = mid } }
            let span = distances[lo] - distances[lo - 1]
            let t = (d - distances[lo - 1]) / (span == 0.0 ? 1.0 : span)
            let a = route[lo - 1], b = route[lo]
            return Coordinate(a.longitude + t * (b.longitude - a.longitude), a.latitude + t * (b.latitude - a.latitude))
        }
    }
    static func samples(_ points: [Coordinate], limit: Int = 240, spacing: Double = 100.0) -> [ProfilePoint] {
        precondition(limit >= 2 && spacing > 0)
        if points.count < 2 { return points.map { ProfilePoint(point: $0, distance: 0.0) } }
        var ds = [Double](repeating: 0, count: points.count)
        for i in 1..<points.count { ds[i] = ds[i - 1] + distance(points[i - 1], points[i]) }
        let total = ds.last!
        if total == 0.0 { return [ProfilePoint(point: points[0], distance: 0.0)] }
        let count = max(2, min(limit, Int(ceil(total / spacing)) + 1))
        var result: [ProfilePoint] = []
        result.reserveCapacity(count + points.count)
        var segment = 1
        for i in 0..<count {
            let d = Double(i) * total / Double(count - 1)
            while segment < points.lastIndex && ds[segment] < d { segment += 1 }
            let span = ds[segment] - ds[segment - 1]
            let t = (d - ds[segment - 1]) / (span == 0.0 ? 1.0 : span)
            let a = points[segment - 1], b = points[segment]
            result.append(ProfilePoint(point: Coordinate(a.longitude + t * (b.longitude - a.longitude), a.latitude + t * (b.latitude - a.latitude)), distance: d))
        }
        for (i, p) in points.enumerated() { result.append(ProfilePoint(point: p, distance: ds[i])) }
        result.sortBy { $0.distance }
        let sorted = result
        return sorted.enumerated().filter { $0.offset == 0 || $0.element.distance - sorted[$0.offset - 1].distance > 0.01 }.map { $0.element }
    }
    static func totals(_ values: [Double?]) -> Totals {
        precondition(values.allSatisfy { $0 == nil || $0!.isFinite })
        let smooth: [Double?] = values.enumerated().map { i, h in
            if h == nil { return nil }
            return values[max(0, i - 1)..<min(values.count, i + 2)].compactMap { $0 }.average()
        }
        var anchor: Double? = smooth.first ?? nil
        var gain = 0.0, loss = 0.0
        for h in smooth.dropFirst() {
            guard let h else { anchor = nil; continue }
            guard let previous = anchor else { anchor = h; continue }
            let delta = h - previous
            if abs(delta) >= 5 { if delta > 0 { gain += delta } else { loss -= delta }; anchor = h }
        }
        return Totals(ascent: gain, descent: loss, high: values.compactMap { $0 }.max(), complete: values.allSatisfy { $0 != nil })
    }
    enum CombineError: Error, Equatable { case tooFew, tooMany
        var message: String { self == .tooFew ? "Select at least two routes to combine." : "Combined routes exceed 2,000 points. Choose fewer routes." }
    }
    static func combine(_ routes: [([Coordinate], Bool)]) throws -> [Coordinate] {
        guard routes.count >= 2 else { throw CombineError.tooFew }
        var result: [Coordinate] = []
        for (points, reverse) in routes {
            for p in (reverse ? Array(points.reversed()) : points) {
                if result.last != p { result.append(p) }
                if result.count > 2000 { throw CombineError.tooMany }
            }
        }
        return result
    }
}

/// Rendering-independent route mutations. Preview never creates history or saves;
/// one completed drag creates one undo snapshot, cancellation restores the point.
final class RouteEditor {
    struct Snapshot: Equatable { let points: [Coordinate]; let selected: Int; var shape: [Bool] = [] }
    enum Result { case changed, tooClose, outsideNz, limit, noChange }
    private(set) var points: [Coordinate] = []
    /// Per point: true for a point along a followed track (drawn as line, no
    /// waypoint dot); empty while the route has none.
    private(set) var shape: [Bool] = []
    private(set) var selected = -1
    private var history: [Snapshot] = []
    private var drag: Snapshot?
    var canUndo: Bool { !history.isEmpty }
    var isDragging: Bool { drag != nil }
    private func snapshot() -> Snapshot { Snapshot(points: points, selected: selected, shape: shape) }
    private func remember(_ value: Snapshot? = nil) { history.append(value ?? snapshot()); while history.count > 50 { history.removeFirst() } }
    private func flags() -> [Bool] { shape.isEmpty ? [Bool](repeating: false, count: points.count) : shape }
    private func setFlags(_ value: [Bool]) { shape = value.contains(true) ? value : [] }
    func reset(_ value: [Coordinate], selection: Int = -1, shape: [Bool] = []) {
        precondition(value.count <= 2000 && value.allSatisfy { $0.inNewZealand() } && (shape.isEmpty || shape.count == value.count))
        points = value; setFlags(shape)
        selected = value.indices.contains(selection) ? selection : -1
        history.removeAll(); drag = nil
    }
    func clearSelection() { if drag == nil { selected = -1 } }
    @discardableResult func select(_ index: Int) -> Bool {
        if drag != nil || !points.indices.contains(index) || (shape.getOrNull(index) ?? false) { return false }
        selected = index; return true
    }
    func append(_ value: Coordinate) -> Result {
        cancelDrag()
        let p = value.rounded()
        if !p.inNewZealand() { return .outsideNz }
        if points.count >= 2000 { return .limit }
        if let last = points.last, NativeGeo.distance(last, p) < 5 { return .tooClose }
        remember()
        var f = flags(); points.append(p); f.append(false); setFlags(f); selected = points.lastIndex
        return .changed
    }
    /// A followed track from the last point: [path]'s points (along the track)
    /// then its last (a waypoint), as one undo step.
    func appendPath(_ path: [Coordinate]) -> Result {
        cancelDrag()
        let rounded = path.map { $0.rounded() }
        if rounded.isEmpty { return .noChange }
        if !rounded.allSatisfy({ $0.inNewZealand() }) { return .outsideNz }
        var added: [Coordinate] = []
        var last = points.last
        for (i, p) in rounded.enumerated() {
            let end = i == rounded.lastIndex
            if let l = last, NativeGeo.distance(l, p) < (end ? 5.0 : 1.0) {
                if end && !added.isEmpty { added[added.lastIndex] = p }
                continue
            }
            added.append(p); last = p
        }
        if added.isEmpty { return .tooClose }
        if points.count + added.count > 2000 { return .limit }
        remember()
        var f = flags(); points += added
        for i in added.indices { f.append(i < added.lastIndex) }
        setFlags(f); selected = points.lastIndex
        return .changed
    }
    func insertAfter(_ index: Int, _ p: Coordinate) -> Result {
        cancelDrag()
        if !(0..<points.lastIndex).contains(index) { return .noChange }
        if !p.inNewZealand() { return .outsideNz }
        if points.count >= 2000 { return .limit }
        remember()
        var f = flags(); points.insert(p, at: index + 1); f.insert(false, at: index + 1); setFlags(f); selected = index + 1
        return .changed
    }
    @discardableResult func deleteSelected() -> Bool {
        cancelDrag()
        if !points.indices.contains(selected) { return false }
        remember()
        var f = flags(); points.remove(at: selected); f.remove(at: selected); setFlags(f); selected = -1
        return true
    }
    @discardableResult func beginDrag(_ index: Int) -> Bool { cancelDrag(); if !select(index) { return false }; drag = snapshot(); return true }
    @discardableResult func previewDrag(_ value: Coordinate) -> Bool {
        if drag == nil { return false }
        let p = value.rounded()
        if !p.inNewZealand() || points[selected] == p { return false }
        points[selected] = p
        return true
    }
    /// While dragging: the route from the previous waypoint to the next (from the
    /// drag's start) replaced by [before] (ending at the dragged point) and [after]
    /// (up to the next waypoint): the pieces beside a point dragged along a track,
    /// or straight ([before] the point alone, [after] empty) when it leaves it.
    @discardableResult func previewReroute(_ before: [Coordinate], _ after: [Coordinate]) -> Bool {
        guard let old = drag else { return false }
        let b = before.map { $0.rounded() }, a = after.map { $0.rounded() }
        if b.isEmpty || !(b + a).allSatisfy({ $0.inNewZealand() }) { return false }
        let flags = old.shape.isEmpty ? [Bool](repeating: false, count: old.points.count) : old.shape
        let prevA = stride(from: old.selected - 1, through: 0, by: -1).first { !flags[$0] } ?? -1
        let nextA = (old.selected + 1 < old.points.count ? Array(old.selected + 1..<old.points.count) : []).first { !flags[$0] } ?? -1
        let head = prevA >= 0 ? Array(old.points[0...prevA]) : []
        let tail = nextA >= 0 ? Array(old.points[nextA...]) : []
        let next = head + b + a + tail
        if next.count > 2000 { return false }
        let f = (prevA >= 0 ? Array(flags[0...prevA]) : []) + (0..<b.count).map { $0 < b.count - 1 } + [Bool](repeating: true, count: a.count) + (nextA >= 0 ? Array(flags[nextA...]) : [])
        if next == points && f == (shape.isEmpty ? [Bool](repeating: false, count: points.count) : shape) { return false }
        points = next; setFlags(f); selected = head.count + b.count - 1
        return true
    }
    /// The waypoints either side of the one being dragged (from the drag's start), or nil at an end.
    func dragNeighbours() -> (Coordinate?, Coordinate?)? {
        guard let old = drag else { return nil }
        let flags = old.shape.isEmpty ? [Bool](repeating: false, count: old.points.count) : old.shape
        let prevA = stride(from: old.selected - 1, through: 0, by: -1).first { !flags[$0] }
        let nextA = (old.selected + 1 < old.points.count ? Array(old.selected + 1..<old.points.count) : []).first { !flags[$0] }
        return (prevA.map { old.points[$0] }, nextA.map { old.points[$0] })
    }
    @discardableResult func commitDrag() -> Bool {
        guard let old = drag else { return false }
        drag = nil
        if old.points == points { return false }
        remember(old); return true
    }
    @discardableResult func cancelDrag() -> Bool {
        guard let old = drag else { return false }
        drag = nil
        let changed = points != old.points
        points = old.points; selected = old.selected; shape = old.shape
        return changed
    }
    @discardableResult func undo() -> Bool {
        cancelDrag()
        guard let old = history.popLast() else { return false }
        points = old.points; selected = old.selected; shape = old.shape
        return true
    }
}
