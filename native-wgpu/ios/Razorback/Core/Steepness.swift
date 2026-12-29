import Foundation

/// How steep a line is along its way (Steepness.kt, the website's steepness.js): one colour
/// that runs from green (flat) through yellow and orange to red (steep), up or down alike.
/// The grade over WINDOW metres about each sample, then evened over SMOOTH, so a height that
/// is a little off (a track drawn a few metres from where it runs on a steep hillside) is not a pinch.
enum Steepness {
    /// Green at 0%, yellow at 10%, orange at 20%, red from 30%.
    static let STOPS: [(Double, [Double])] = [(0, [64, 214, 84]), (10, [255, 220, 50]), (20, [255, 138, 20]), (30, [220, 30, 30])]
    static let FULL = 30.0
    /// Colours the map draws between the two ends: too close together to tell apart.
    static let LEVELS = 48
    private static let WINDOW = 200.0, SMOOTH = 100.0
    /// What a dimmed part of the line is mixed half with.
    private static let DIM = [0x6f, 0x67, 0x5c]
    struct At { let d: Double; let g: Double }
    struct Run { let from: Double; var to: Double; let level: Int }
    /// A line to draw: [colors] (ARGB) is of the way from each point to the next. Alpha 0:
    /// nothing there; 0x80: a dimmed part (the renderer draws it solid, without its edge).
    struct Painted: Equatable { let points: [Coordinate]; let colors: [UInt32] }

    private static func mix(_ grade: Double) -> [Int] {
        let g = min(FULL, abs(grade)), i = max(1, STOPS.firstIndex { $0.0 >= g }!), (a, from) = STOPS[i - 1], (b, to) = STOPS[i]
        return (0..<3).map { Int((from[$0] + (to[$0] - from[$0]) * (g - a) / (b - a)).rounded()) }
    }
    private static func argb(_ alpha: UInt32, _ c: [Int]) -> UInt32 { alpha << 24 | UInt32(c[0]) << 16 | UInt32(c[1]) << 8 | UInt32(c[2]) }
    static func colour(_ grade: Double) -> UInt32 { argb(255, mix(grade)) }
    static func levelColour(_ level: Int, _ dim: Bool = false) -> UInt32 {
        let c = mix((Double(level) + 0.5) / Double(LEVELS) * FULL)
        return dim ? argb(0x80, (0..<3).map { (c[$0] + DIM[$0]) / 2 }) : argb(255, c)
    }

    /// The samples in stretches without a missing height, each with its grade in per cent (up +, down -).
    static func grades(_ samples: [NativeGeo.ProfilePoint]) -> [[At]] {
        var out: [[At]] = [], d: [Double] = [], h: [Double] = []
        func end() { if d.count > 1 { out.append(stretch(d, h)) }; d = []; h = [] }
        for s in samples { if let height = s.height { d.append(s.distance); h.append(height) } else { end() } }
        end()
        return out
    }
    private static func stretch(_ d: [Double], _ h: [Double]) -> [At] {
        let first = d.first!, last = d.last!
        /// The height at [m] between the points about it; asked for ever larger m.
        func at(_ m: Double, _ i: inout Int) -> Double {
            while i < d.count - 1 && d[i] < m { i += 1 }
            let t = ((m - d[i - 1]) / max(1e-9, d[i] - d[i - 1])).coerceIn(0.0, 1.0)
            return h[i - 1] + (h[i] - h[i - 1]) * t
        }
        var behind = 1, ahead = 1
        let raw: [Double] = d.map { m in
            let lo = max(first, m - WINDOW / 2), hi = min(last, m + WINDOW / 2)
            return (at(hi, &ahead) - at(lo, &behind)) / max(1e-9, hi - lo) * 100
        }
        var a = 0, b = 0, sum = 0.0
        return d.map { m in
            while b < d.count && d[b] <= m + SMOOTH / 2 { sum += raw[b]; b += 1 }
            while d[a] < m - SMOOTH / 2 { sum -= raw[a]; a += 1 }
            return At(d: m, g: sum / Double(b - a))
        }
    }

    /// Metres along the line and the colour there: cut where the colour changes, also between samples.
    static func runs(_ list: [[At]]) -> [Run] {
        var out: [Run] = []
        let step = FULL / Double(LEVELS)
        func add(_ from: Double, _ to: Double, _ g: Double) {
            if to <= from { return }
            let level = min(LEVELS - 1, Int(floor(abs(g) / FULL * Double(LEVELS))))
            if let p = out.last, p.level == level, p.to == from { out[out.count - 1].to = to } else { out.append(Run(from: from, to: to, level: level)) }
        }
        for s in list { for i in 1..<s.count {
            let a = s[i - 1], b = s[i]
            var cuts = [0.0, 1.0]
            if a.g != b.g {
                let lo = max(-FULL, min(a.g, b.g)), hi = min(FULL, max(a.g, b.g))
                var n = ceil(lo / step)
                while n * step <= hi { let t = (n * step - a.g) / (b.g - a.g); if t > 0 && t < 1 { cuts.append(t) }; n += 1 }
                cuts.sort()
            }
            func d(_ t: Double) -> Double { t == 1 ? b.d : a.d + (b.d - a.d) * t }
            for c in 1..<cuts.count { add(d(cuts[c - 1]), d(cuts[c]), a.g + (b.g - a.g) * (cuts[c - 1] + cuts[c]) / 2) }
        } }
        return out
    }

    /// [line] in the colours of its [samples] (heights along it), cut where they change;
    /// [spans]: the parts brought out, the rest dimmed (none: all of it). Nil without heights.
    static func paint(_ line: [Coordinate], _ samples: [NativeGeo.ProfilePoint], _ spans: [(Double, Double)] = []) -> Painted? {
        let runs = self.runs(grades(samples))
        if runs.isEmpty || line.count < 2 { return nil }
        // The bends to draw, each at its metres along the whole line.
        let bends = DocTracks.simplify(line)
        var along: [Double] = [], total = 0.0
        for i in line.indices {
            if i > 0 { total += NativeGeo.distance(line[i - 1], line[i]) }
            if along.count < bends.count && line[i] == bends[along.count] { along.append(total) }
        }
        if along.count < bends.count || total <= 0 { return nil }
        // A recording's metres are its own (its small steps are not counted): stretched to the line.
        let scale = total / max(1e-9, samples.last!.distance)
        var cuts: [Double] = []
        for r in runs { cuts.append(r.from * scale); cuts.append(r.to * scale) }
        for (a, b) in spans { cuts.append(a * scale); cuts.append(b * scale) }
        cuts.sort()
        var points: [Coordinate] = [], at: [Double] = []
        func put(_ p: Coordinate, _ d: Double) { if at.isEmpty || d - at.last! > 0.05 { points.append(p); at.append(d) } }
        var c = 0
        for i in bends.indices {
            if i > 0 {
                let a = bends[i - 1], b = bends[i], from = along[i - 1], to = along[i]
                while c < cuts.count && cuts[c] < to - 0.05 {
                    let d = cuts[c]; c += 1
                    if d <= from + 0.05 { continue }
                    let t = (d - from) / (to - from)
                    put(Coordinate(a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t), d)
                }
            }
            put(bends[i], along[i])
        }
        if points.count < 2 { return nil }
        var r = 0, colors = [UInt32](repeating: 0, count: points.count)
        for i in 0..<(points.count - 1) {
            let d = (at[i] + at[i + 1]) / 2 / scale
            while r < runs.count && runs[r].to < d { r += 1 }
            if r == runs.count { break }
            if runs[r].from <= d { colors[i] = levelColour(runs[r].level, !spans.isEmpty && !spans.contains { d >= $0.0 && d <= $0.1 }) }
        }
        return Painted(points: points, colors: colors)
    }
}
