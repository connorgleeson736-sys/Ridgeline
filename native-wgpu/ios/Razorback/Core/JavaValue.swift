import Foundation

/// A value as the Android code holds it after org.json or the tile decoder: its
/// equality (Java's equals: an Integer is not a Long) and its toString (a Double
/// prints "12.0") decide style expressions, so they are kept exactly.
indirect enum JavaValue {
    case null
    case bool(Bool)
    /// org.json's Integer (a JSON integer that fits 32 bits).
    case int(Int32)
    /// A Long: tile integers, and JSON integers beyond 32 bits.
    case long(Int64)
    case double(Double)
    case string(String)
    case array([JavaValue])
    case object([String: JavaValue])

    /// From JSONSerialization's output (org.json's types).
    init(json any: Any?) {
        switch any {
        case nil, is NSNull: self = .null
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { JavaValue(json: $0) })
        case let o as [String: Any]: self = .object(o.mapValues { JavaValue(json: $0) })
        case let n as NSNumber: self = JavaValue.number(n)
        default: self = .string(String(describing: any!))
        }
    }
    private static func number(_ n: NSNumber) -> JavaValue {
        #if canImport(Darwin)
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
        #endif
        let type = String(cString: n.objCType)
        if type == "c" || type == "B" { return .bool(n.boolValue) }
        // A long decimal (see exactDouble); an integer too long for Int64 as a Double too.
        if n is NSDecimalNumber {
            let text = n.stringValue
            if text.contains(".") || text.contains("e") || text.contains("E") || Int64(text) == nil { return .double(exactDouble(n)) }
            let v = Int64(text)!
            return v >= Int64(Int32.min) && v <= Int64(Int32.max) ? .int(Int32(v)) : .long(v)
        }
        if type == "d" || type == "f" { return .double(n.doubleValue) }
        let v = n.int64Value
        return v >= Int64(Int32.min) && v <= Int64(Int32.max) ? .int(Int32(v)) : .long(v)
    }
    /// A tile feature's property (VectorTile: String, Double, Int64 or Bool).
    init(property any: Any?) {
        switch any {
        case let s as String: self = .string(s)
        case let d as Double: self = .double(d)
        case let l as Int64: self = .long(l)
        case let b as Bool: self = .bool(b)
        case nil: self = .null
        default: self = .string(String(describing: any!))
        }
    }
    var isNull: Bool { if case .null = self { return true }; return false }
    var isNumber: Bool { switch self { case .int, .long, .double: return true; default: return false } }
    /// Number.toDouble(), for numbers.
    var doubleValue: Double? {
        switch self { case .int(let v): return Double(v); case .long(let v): return Double(v); case .double(let v): return v; default: return nil }
    }
    var arrayValue: [JavaValue]? { if case .array(let a) = self { return a }; return nil }
    var objectValue: [String: JavaValue]? { if case .object(let o) = self { return o }; return nil }
    var stringValue: String? { if case .string(let s) = self { return s }; return nil }

    /// Java's equals: same type and value (Double by bits, as Double.equals).
    func javaEquals(_ other: JavaValue) -> Bool {
        switch (self, other) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.long(a), .long(b)): return a == b
        case let (.double(a), .double(b)): return a.bitPattern == b.bitPattern || (a.isNaN && b.isNaN)
        case let (.string(a), .string(b)): return a == b
        default: return false // arrays and objects: identity in Java
        }
    }
    /// Java's toString.
    var javaString: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let v): return String(v)
        case .long(let v): return String(v)
        case .double(let d): return JavaValue.doubleString(d)
        case .string(let s): return s
        case .array(let a): return "[" + a.map { $0.jsonText }.joined(separator: ",") + "]"
        case .object(let o): return "{" + o.map { "\"\($0.key)\":\($0.value.jsonText)" }.joined(separator: ",") + "}"
        }
    }
    private var jsonText: String { if case .string(let s) = self { return "\"\(s)\"" }; return javaString }
    /// Double.toString: plain from 1e-3 up to 1e7 ("12.0"), else scientific ("1.0E7").
    static func doubleString(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
        if d == 0 { return d.sign == .minus ? "-0.0" : "0.0" }
        let a = abs(d)
        if a >= 1e-3 && a < 1e7 {
            var s = "\(d)"
            if !s.contains(".") && !s.contains("e") { s += ".0" }
            return s
        }
        // Shortest digits, as Java: d.dddE±x.
        let parts = String(format: "%.17e", d) // to find the exponent
        guard let e = parts.firstIndex(of: "e"), let exponent = Int(parts[parts.index(after: e)...]) else { return "\(d)" }
        let mantissa = d / pow(10, Double(exponent))
        var m = "\(mantissa)"
        if !m.contains(".") { m += ".0" }
        return "\(m)E\(exponent)"
    }
}
