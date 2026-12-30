import Foundation

// Small helpers with the Kotlin standard library's names, so the port reads line for
// line like the Android code it comes from.

extension Comparable {
    /// Kotlin's coerceIn: [self] limited to lo...hi.
    @inline(__always) func coerceIn(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}
extension Double {
    /// Degrees to radians, as Java's Math.toRadians (one multiplication by its constant).
    @inline(__always) var radians: Double { self * 0.017453292519943295 }
    /// Radians to degrees, as Java's Math.toDegrees.
    @inline(__always) var degrees: Double { self * 57.29577951308232 }
}

/// Kotlin's toLong() on a Double: toward zero, saturating, NaN as 0.
@inline(__always) func jlong(_ x: Double) -> Int64 {
    if x.isNaN { return 0 }
    if x >= 9.223372036854775807e18 { return Int64.max }
    if x <= -9.223372036854775808e18 { return Int64.min }
    return Int64(x)
}
/// URLEncoder.encode(s, "UTF-8"): letters, digits and .-*_ kept, space as +, the rest %XX.
func javaUrlEncode(_ s: String) -> String {
    var out = ""
    for b in s.utf8 {
        switch b {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2E, 0x2D, 0x2A, 0x5F: out.unicodeScalars.append(UnicodeScalar(b))
        case 0x20: out += "+"
        default: out += String(format: "%%%02X", b)
        }
    }
    return out
}
/// The iteration order of a java.util.HashMap/HashSet of Int keys inserted in [keys]
/// order: by bucket (the key's spread hash in the final table), then insertion.
func javaHashOrder(_ keys: [Int], initialCapacity: Int = 16) -> [Int] {
    javaHashOrder(keys, hash: { Int32(truncatingIfNeeded: $0) }, initialCapacity: initialCapacity)
}
/// As above for any keys, with their Java hashCode.
func javaHashOrder<K>(_ keys: [K], hash: (K) -> Int32, initialCapacity: Int = 16) -> [K] {
    var capacity = 1
    while capacity < max(1, initialCapacity) { capacity *= 2 }
    while Double(keys.count) > 0.75 * Double(capacity) { capacity *= 2 }
    func bucket(_ h: Int32) -> Int { Int(h ^ Int32(bitPattern: UInt32(bitPattern: h) >> 16)) & (capacity - 1) }
    var keyed: [(index: Int, key: K, bucket: Int)] = []
    for (i, k) in keys.enumerated() { keyed.append((i, k, bucket(hash(k)))) }
    keyed.sort { a, b in
        if a.bucket != b.bucket { return a.bucket < b.bucket }
        return a.index < b.index
    }
    return keyed.map { $0.key }
}
/// Java's String.hashCode.
func javaHash(_ s: String) -> Int32 {
    var h: Int32 = 0
    for u in s.utf16 { h = h &* 31 &+ Int32(u) }
    return h
}

/// java.util.PriorityQueue: the same binary heap, so equal keys come out in the same
/// order as on Android (Dijkstra's ties decide which of two equal ways is taken).
struct JavaPriorityQueue<T> {
    private var heap: [T] = []
    private let less: (T, T) -> Int
    /// [compare]: negative, zero or positive, as a Java Comparator.
    init(_ compare: @escaping (T, T) -> Int) { less = compare }
    var isEmpty: Bool { heap.isEmpty }
    var count: Int { heap.count }
    mutating func add(_ x: T) {
        var k = heap.count
        heap.append(x)
        while k > 0 {
            let parent = (k - 1) >> 1
            let e = heap[parent]
            if less(x, e) >= 0 { break }
            heap[k] = e; k = parent
        }
        heap[k] = x
    }
    mutating func poll() -> T? {
        guard !heap.isEmpty else { return nil }
        let result = heap[0]
        let x = heap.removeLast()
        let n = heap.count
        if n > 0 {
            var k = 0
            let half = n >> 1
            while k < half {
                var child = (k << 1) + 1
                var c = heap[child]
                let right = child + 1
                if right < n && less(c, heap[right]) > 0 { child = right; c = heap[child] }
                if less(x, c) <= 0 { break }
                heap[k] = c; k = child
            }
            heap[k] = x
        }
        return result
    }
}
/// Java's Double.compare: -0 before 0, NaN after everything.
@inline(__always) func javaCompare(_ a: Double, _ b: Double) -> Int {
    if a < b { return -1 }
    if a > b { return 1 }
    let x = a.isNaN ? Int64(0x7ff8000000000000) : Int64(bitPattern: a.bitPattern)
    let y = b.isNaN ? Int64(0x7ff8000000000000) : Int64(bitPattern: b.bitPattern)
    return x == y ? 0 : (x < y ? -1 : 1)
}
/// Dijkstra's queue as the Kotlin code builds it: (distance, point), by distance only.
typealias DistanceQueue = JavaPriorityQueue<(Double, Int)>
func distanceQueue() -> DistanceQueue { JavaPriorityQueue { javaCompare($0.0, $1.0) } }

/// Java's Math.round / Kotlin's roundToLong: the nearest integer, halves up (toward +∞).
@inline(__always) func jround(_ x: Double) -> Int64 {
    if x.isNaN { return 0 }
    if x >= 9.223372036854775807e18 { return Int64.max }
    if x <= -9.223372036854775808e18 { return Int64.min }
    let f = x.rounded(.down)
    return Int64(x - f >= 0.5 ? f + 1 : f)
}
/// Kotlin's roundToInt (saturating, halves up).
@inline(__always) func jroundInt(_ x: Double) -> Int {
    if x.isNaN { return 0 }
    return Int(max(Int64(Int32.min), min(Int64(Int32.max), jround(x))))
}
/// Kotlin's toInt() on a Double: toward zero, saturating, NaN as 0.
@inline(__always) func jint(_ x: Double) -> Int {
    if x.isNaN { return 0 }
    if x >= 2147483647 { return Int(Int32.max) }
    if x <= -2147483648 { return Int(Int32.min) }
    return Int(x)
}

/// String.format(Locale.ROOT, "%.Nf", v) as Java writes it: the shortest decimal for v,
/// rounded half up to [places] decimals.
func javaFixed(_ v: Double, _ places: Int) -> String {
    if v.isNaN { return "NaN" }
    if v.isInfinite { return v < 0 ? "-Infinity" : "Infinity" }
    let negative = v < 0 || (v == 0 && v.sign == .minus)
    // Digits and decimal exponent of the shortest representation.
    var text = "\(abs(v))"
    var exponent = 0
    if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        exponent = Int(text[text.index(after: e)...]) ?? 0
        text = String(text[..<e])
    }
    var digits = text.replacingOccurrences(of: ".", with: "")
    let point = (text.firstIndex(of: ".").map { text.distance(from: text.startIndex, to: $0) } ?? text.count) + exponent
    // digits[0..<point] is the integer part (padded as needed).
    var d = Array(digits.utf8).map { Int($0) - 48 }
    var intLen = point
    if intLen <= 0 { d = Array(repeating: 0, count: 1 - intLen) + d; intLen = 1 }
    while d.count < intLen + places + 1 { d.append(0) }
    let keep = intLen + places
    var kept = Array(d[0..<keep])
    if d[keep] >= 5 {
        var i = keep - 1
        while i >= 0 { if kept[i] == 9 { kept[i] = 0; i -= 1 } else { kept[i] += 1; break } }
        if i < 0 { kept.insert(1, at: 0); intLen += 1 }
    }
    var intPart = kept[0..<intLen].map(String.init).joined()
    while intPart.count > 1 && intPart.hasPrefix("0") { intPart.removeFirst() }
    let frac = kept[intLen...].map(String.init).joined()
    digits = places > 0 ? intPart + "." + frac : intPart
    return (negative ? "-" : "") + digits
}

/// A Java/Kotlin regular expression (ICU's syntax is the same for what the app uses).
/// Named JRegex: Swift's own Regex is another thing.
final class JRegex {
    let re: NSRegularExpression
    init(_ pattern: String, ignoreCase: Bool = false, dotAll: Bool = false) {
        var options: NSRegularExpression.Options = []
        if ignoreCase { options.insert(.caseInsensitive) }
        if dotAll { options.insert(.dotMatchesLineSeparators) }
        re = try! NSRegularExpression(pattern: JRegex.javaClasses(pattern), options: options)
    }
    /// Java's \s, \w and \d are ASCII-only (ICU's are Unicode): spelled out so both match the same.
    static func javaClasses(_ pattern: String) -> String {
        let classes: [Character: String] = ["s": "[ \\t\\n\\x0B\\f\\r]", "S": "[^ \\t\\n\\x0B\\f\\r]", "w": "[a-zA-Z0-9_]", "W": "[^a-zA-Z0-9_]", "d": "[0-9]", "D": "[^0-9]"]
        var out = "", escaped = false
        for c in pattern {
            if escaped { if let r = classes[c] { out += r } else { out.append("\\"); out.append(c) }; escaped = false }
            else if c == "\\" { escaped = true }
            else { out.append(c) }
        }
        if escaped { out.append("\\") }
        return out
    }
    private func all(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }
    func containsMatchIn(_ s: String) -> Bool { re.firstMatch(in: s, range: all(s)) != nil }
    func matches(_ s: String) -> Bool {
        guard let m = re.firstMatch(in: s, options: [.anchored], range: all(s)) else { return false }
        return m.range.length == (s as NSString).length
    }
    /// The first match's groups (0: the whole match; nil for a group that did not take part).
    func find(_ s: String) -> [String?]? {
        guard let m = re.firstMatch(in: s, range: all(s)) else { return nil }
        let ns = s as NSString
        return (0..<m.numberOfRanges).map { i in let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r) }
    }
    /// Every match's groups, in order.
    func findAll(_ s: String) -> [[String?]] {
        let ns = s as NSString
        return re.matches(in: s, range: all(s)).map { m in (0..<m.numberOfRanges).map { i in let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r) } }
    }
    /// Every match's range (UTF-16).
    func ranges(_ s: String) -> [NSRange] { re.matches(in: s, range: all(s)).map { $0.range } }
    /// Kotlin's replace(Regex, String) ($1 for a group, as Java).
    func replace(_ s: String, _ template: String) -> String {
        re.stringByReplacingMatches(in: s, range: all(s), withTemplate: template)
    }
    /// Kotlin's replace(Regex) { … }.
    func replace(_ s: String, _ transform: ([String?]) -> String) -> String {
        let ns = s as NSString
        var out = "", at = 0
        for m in re.matches(in: s, range: all(s)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            out += transform((0..<m.numberOfRanges).map { i in let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r) })
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
    /// Kotlin's split(Regex): every piece, empty ones kept.
    func split(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = [], at = 0
        for m in re.matches(in: s, range: all(s)) where m.range.length > 0 || m.range.location > at {
            out.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
        }
        out.append(ns.substring(from: at))
        return out
    }
}
extension String {
    func replace(_ r: JRegex, _ template: String) -> String { r.replace(self, template) }
    func contains(_ r: JRegex) -> Bool { r.containsMatchIn(self) }
    /// Kotlin's split(char): every piece, empty ones kept.
    func ksplit(_ c: Character) -> [String] { split(separator: c, omittingEmptySubsequences: false).map(String.init) }
    /// Kotlin's trim() (whitespace and control characters ≤ U+0020 and Unicode spaces).
    var ktrim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Kotlin's take(n) on UTF-16 units.
    func take(_ n: Int) -> String {
        let u = Array(utf16); return u.count <= n ? self : String(decoding: u[0..<max(0, n)], as: UTF16.self)
    }
    /// Kotlin's String.lowercase()/uppercase() (Locale.ROOT).
    var lower: String { lowercased() }
    var upper: String { uppercased() }
    /// Kotlin's replaceFirstChar { it.uppercase() }.
    var capitalizedFirst: String { isEmpty ? self : prefix(1).uppercased() + dropFirst() }
    /// Kotlin's ifEmpty.
    func ifEmpty(_ other: @autoclosure () -> String) -> String { isEmpty ? other() : self }
    /// Kotlin's isBlank.
    var isBlank: Bool { allSatisfy { $0.isWhitespace } }
    /// Kotlin's lines(): split at \r\n, \n and \r.
    func klines() -> [String] {
        var out: [String] = [], cur = String.UnicodeScalarView(), it = unicodeScalars.makeIterator(), pendingCR = false
        while let c = it.next() {
            if pendingCR { pendingCR = false; if c == "\n" { continue } }
            if c == "\n" || c == "\r" { out.append(String(cur)); cur = String.UnicodeScalarView(); pendingCR = c == "\r"; continue }
            cur.append(c)
        }
        out.append(String(cur))
        return out
    }
    /// Kotlin's trimEnd(chars).
    func trimEnd(_ chars: Set<Character>) -> String { var s = self; while let l = s.last, chars.contains(l) { s.removeLast() }; return s }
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
