import Foundation

/// Round numbers for a graph's axes: 1, 2, 2.5 or 5 times a power of ten apart (Axis.kt).
enum Axis {
    static func step(_ range: Double, _ n: Int) -> Double {
        let raw = range / Double(n), p = pow(10, floor(log10(max(1e-9, raw)))), f = raw / p
        return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p
    }
    /// The round values within [lo]..[hi], about [n] of them.
    static func ticks(_ lo: Double, _ hi: Double, _ n: Int) -> [Double] {
        guard hi > lo, n >= 1 else { return [] }
        let s = step(hi - lo, n), first = Int(ceil(lo / s - 1e-9)), last = Int(floor(hi / s + 1e-9))
        return first <= last ? (first...last).map { Double($0) * s } : []
    }
    /// A distance for ticks [step] metres apart: as many decimals as the step needs, no more.
    static func kilometres(_ d: Double, _ step: Double) -> String {
        let whole = step.truncatingRemainder(dividingBy: 1000) == 0, tenth = step.truncatingRemainder(dividingBy: 100) == 0
        return String(format: whole ? "%.0f" : tenth ? "%.1f" : "%.2f", d / 1000)
    }
}
