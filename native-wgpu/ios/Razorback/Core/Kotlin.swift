import Foundation

// Small helpers with the Kotlin standard library's names, so the port reads line for
// line like the Android code it comes from.

extension Comparable {
    /// Kotlin's coerceIn: [self] limited to lo...hi.
    @inline(__always) func coerceIn(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}
extension Double {
    /// Degrees to radians (Math.toRadians).
    @inline(__always) var radians: Double { self * .pi / 180 }
    /// Radians to degrees (Math.toDegrees).
    @inline(__always) var degrees: Double { self * 180 / .pi }
}
extension Sequence {
    func sumOf(_ f: (Element) throws -> Double) rethrows -> Double { var s: Double = 0; for e in self { s += try f(e) }; return s }
    func sumOfInt(_ f: (Element) throws -> Int) rethrows -> Int { var s = 0; for e in self { s += try f(e) }; return s }
    func minByOrNull<T: Comparable>(_ f: (Element) throws -> T) rethrows -> Element? {
        var best: (Element, T)?
        for e in self { let v = try f(e); if best == nil || v < best!.1 { best = (e, v) } }
        return best?.0
    }
    func maxByOrNull<T: Comparable>(_ f: (Element) throws -> T) rethrows -> Element? {
        var best: (Element, T)?
        for e in self { let v = try f(e); if best == nil || v > best!.1 { best = (e, v) } }
        return best?.0
    }
    /// Stable sort by a key (Kotlin's sortedBy is stable).
    func sortedBy<T: Comparable>(_ f: (Element) throws -> T) rethrows -> [Element] {
        var keyed: [(index: Int, element: Element, key: T)] = []
        for (i, e) in enumerated() { keyed.append((i, e, try f(e))) }
        keyed.sort { a, b in a.key < b.key || (a.key == b.key && a.index < b.index) }
        return keyed.map { $0.element }
    }
}
extension Array {
    /// Kotlin's getOrNull.
    func getOrNull(_ i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
    var lastIndex: Int { count - 1 }
    /// Kotlin's sortBy (stable, in place).
    mutating func sortBy<T: Comparable>(_ f: (Element) -> T) { self = sortedBy(f) }
}
extension Collection where Element == Double {
    /// Kotlin's average (NaN when empty).
    func average() -> Double { isEmpty ? .nan : reduce(0, +) / Double(count) }
}
