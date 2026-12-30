import Foundation

/// O(log n) section statistics and grade over fixed profile samples
/// (ElevationProfileView.kt's ProfileIndex): the same values as NativeGeo.section
/// and grade, without scanning every sample on each drag event.
final class ProfileIndex {
    private let samples: [NativeGeo.ProfilePoint]
    private let distances: [Double]
    /// Sums over consecutive pairs (i-1, i) for i in 1...k: up, down, missing pairs.
    private var up: [Double], down: [Double], gaps: [Int], nulls: [Int]
    init(_ samples: [NativeGeo.ProfilePoint]) {
        self.samples = samples
        distances = samples.map { $0.distance }
        let n = samples.count
        up = [Double](repeating: 0, count: n); down = [Double](repeating: 0, count: n); gaps = [Int](repeating: 0, count: n); nulls = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            nulls[i + 1] = nulls[i] + (samples[i].height == nil ? 1 : 0)
            if i == 0 { continue }
            up[i] = up[i - 1]; down[i] = down[i - 1]; gaps[i] = gaps[i - 1]
            if let l = samples[i - 1].height, let r = samples[i].height { let d = r - l; if d > 0 { up[i] += d } else { down[i] -= d } } else { gaps[i] += 1 }
        }
    }
    /// First index whose distance is greater than [d].
    private func after(_ d: Double) -> Int { var lo = 0, hi = distances.count; while lo < hi { let mid = (lo + hi) >> 1; if distances[mid] <= d { lo = mid + 1 } else { hi = mid } }; return lo }
    /// First index whose distance is at least [d].
    private func atLeast(_ d: Double) -> Int { var lo = 0, hi = distances.count; while lo < hi { let mid = (lo + hi) >> 1; if distances[mid] < d { lo = mid + 1 } else { hi = mid } }; return lo }
    func section(_ a: Double, _ b: Double) -> NativeGeo.Section? {
        if samples.isEmpty || !a.isFinite || !b.isFinite { return nil }
        let start = max(distances.first!, min(a, b)), end = min(distances.last!, max(a, b))
        if end <= start { return nil }
        guard let first = NativeGeo.profileAt(samples, start), let last = NativeGeo.profileAt(samples, end) else { return nil }
        let i0 = after(start), i1 = atLeast(end) - 1
        var ascent = 0.0, descent = 0.0, complete = true
        func pair(_ l: Double?, _ r: Double?) { guard let l = l, let r = r else { complete = false; return }; let d = r - l; if d > 0 { ascent += d } else { descent -= d } }
        if i0 > i1 { pair(first.height, last.height) }
        else {
            pair(first.height, samples[i0].height)
            ascent += up[i1] - up[i0]; descent += down[i1] - down[i0]; if gaps[i1] - gaps[i0] > 0 { complete = false }
            pair(samples[i1].height, last.height)
        }
        return NativeGeo.Section(start: start, end: end, distance: end - start, ascent: ascent, descent: descent, complete: complete)
    }
    /// Per cent, over [reach] metres either way.
    func grade(_ distance: Double, _ reach: Double = 10) -> Double? {
        if samples.count < 2 || !distance.isFinite { return nil }
        let lo = max(distances.first!, distance - reach), hi = min(distances.last!, distance + reach)
        if hi <= lo { return nil }
        if nulls[atLeast(hi)] - nulls[after(lo)] > 0 { return nil }
        guard let a = NativeGeo.profileAt(samples, lo)?.height, let b = NativeGeo.profileAt(samples, hi)?.height else { return nil }
        return (b - a) / (hi - lo) * 100
    }
}
