import Foundation

/// org.json's JSONObject and JSONArray (as the Android code reads JSON), over
/// JSONSerialization: get* throw when a value is missing or of the wrong type, opt*
/// give a default.
struct JSONError: Error, CustomStringConvertible { let description: String }

/// A JSON number's value as Java's Double.parseDouble gives it. JSONSerialization
/// returns long decimals (most coordinates) as NSDecimalNumber, whose doubleValue
/// can be a few units in the last place off; its text is exact, so parse that.
func exactDouble(_ n: NSNumber) -> Double {
    if let d = n as? NSDecimalNumber, let v = Double(d.stringValue) { return v }
    return n.doubleValue
}
private func number(_ v: Any?) -> Double? {
    switch v {
    case let n as NSNumber: return isBool(n) ? nil : exactDouble(n)
    case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
    default: return nil
    }
}
private func isBool(_ n: NSNumber) -> Bool {
    #if canImport(Darwin)
    return CFGetTypeID(n) == CFBooleanGetTypeID()
    #else
    return String(cString: n.objCType) == "c" && (n == NSNumber(value: true) || n == NSNumber(value: false))
    #endif
}
private func boolean(_ v: Any?) -> Bool? {
    if let n = v as? NSNumber, isBool(n) { return n.boolValue }
    if let s = v as? String { if s.lowercased() == "true" { return true }; if s.lowercased() == "false" { return false } }
    return nil
}
private func string(_ v: Any?) -> String? {
    switch v {
    case nil, is NSNull: return nil
    case let s as String: return s
    case let n as NSNumber:
        if isBool(n) { return n.boolValue ? "true" : "false" }
        let d = exactDouble(n)
        if d == d.rounded() && abs(d) < 1e15 && !String(describing: n).contains(".") { return String(Int64(d)) }
        return String(describing: n)
    default: return String(describing: v!)
    }
}


final class JSONObject {
    let map: [String: Any]
    init(_ map: [String: Any] = [:]) { self.map = map }
    convenience init(_ text: String) throws {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let map = any as? [String: Any] else { throw JSONError(description: "not a JSON object") }
        self.init(map)
    }
    static func parse(_ data: Data) throws -> JSONObject {
        guard let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw JSONError(description: "not a JSON object") }
        return JSONObject(map)
    }
    func has(_ key: String) -> Bool { map[key] != nil }
    func isNull(_ key: String) -> Bool { Razorback_isNull(map[key]) }
    func length() -> Int { map.count }
    func keys() -> [String] { Array(map.keys) }
    func opt(_ key: String) -> Any? { isNull(key) ? nil : map[key] }

    func getString(_ key: String) throws -> String { guard let s = map[key] as? String else { throw JSONError(description: "\(key) is not a string") }; return s }
    func getDouble(_ key: String) throws -> Double { guard let d = number(map[key]) else { throw JSONError(description: "\(key) is not a number") }; return d }
    func getInt(_ key: String) throws -> Int { Int(try getDouble(key)) }
    func getLong(_ key: String) throws -> Int64 { Int64(try getDouble(key)) }
    func getBoolean(_ key: String) throws -> Bool { guard let b = boolean(map[key]) else { throw JSONError(description: "\(key) is not a boolean") }; return b }
    func getJSONArray(_ key: String) throws -> JSONArray { guard let a = map[key] as? [Any] else { throw JSONError(description: "\(key) is not an array") }; return JSONArray(a) }
    func getJSONObject(_ key: String) throws -> JSONObject { guard let o = map[key] as? [String: Any] else { throw JSONError(description: "\(key) is not an object") }; return JSONObject(o) }

    func optString(_ key: String, _ fallback: String = "") -> String { string(map[key]) ?? fallback }
    func optDouble(_ key: String, _ fallback: Double = .nan) -> Double { number(map[key]) ?? fallback }
    func optInt(_ key: String, _ fallback: Int = 0) -> Int { number(map[key]).map { Int($0) } ?? fallback }
    func optLong(_ key: String, _ fallback: Int64 = 0) -> Int64 { number(map[key]).map { Int64($0) } ?? fallback }
    func optBoolean(_ key: String, _ fallback: Bool = false) -> Bool { boolean(map[key]) ?? fallback }
    func optJSONArray(_ key: String) -> JSONArray? { (map[key] as? [Any]).map(JSONArray.init) }
    func optJSONObject(_ key: String) -> JSONObject? { (map[key] as? [String: Any]).map(JSONObject.init) }
}

final class JSONArray {
    let list: [Any]
    init(_ list: [Any] = []) { self.list = list }
    convenience init(_ text: String) throws {
        guard let data = text.data(using: .utf8), let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw JSONError(description: "not a JSON array") }
        self.init(list)
    }
    func length() -> Int { list.count }
    private func at(_ i: Int) -> Any? { i >= 0 && i < list.count ? list[i] : nil }
    func isNull(_ i: Int) -> Bool { Razorback_isNull(at(i)) }
    func opt(_ i: Int) -> Any? { isNull(i) ? nil : at(i) }
    func getString(_ i: Int) throws -> String { guard let s = at(i) as? String else { throw JSONError(description: "[\(i)] is not a string") }; return s }
    func getDouble(_ i: Int) throws -> Double { guard let d = number(at(i)) else { throw JSONError(description: "[\(i)] is not a number") }; return d }
    func getInt(_ i: Int) throws -> Int { Int(try getDouble(i)) }
    func getLong(_ i: Int) throws -> Int64 { Int64(try getDouble(i)) }
    func getBoolean(_ i: Int) throws -> Bool { guard let b = boolean(at(i)) else { throw JSONError(description: "[\(i)] is not a boolean") }; return b }
    func getJSONArray(_ i: Int) throws -> JSONArray { guard let a = at(i) as? [Any] else { throw JSONError(description: "[\(i)] is not an array") }; return JSONArray(a) }
    func getJSONObject(_ i: Int) throws -> JSONObject { guard let o = at(i) as? [String: Any] else { throw JSONError(description: "[\(i)] is not an object") }; return JSONObject(o) }
    func optString(_ i: Int, _ fallback: String = "") -> String { string(at(i)) ?? fallback }
    func optDouble(_ i: Int, _ fallback: Double = .nan) -> Double { number(at(i)) ?? fallback }
    func optInt(_ i: Int, _ fallback: Int = 0) -> Int { number(at(i)).map { Int($0) } ?? fallback }
    func optBoolean(_ i: Int, _ fallback: Bool = false) -> Bool { boolean(at(i)) ?? fallback }
    func optJSONArray(_ i: Int) -> JSONArray? { (at(i) as? [Any]).map(JSONArray.init) }
    func optJSONObject(_ i: Int) -> JSONObject? { (at(i) as? [String: Any]).map(JSONObject.init) }
}
// (A free function so the classes' own isNull(_:) does not shadow it.)
func Razorback_isNull(_ v: Any?) -> Bool { v == nil || v is NSNull }
