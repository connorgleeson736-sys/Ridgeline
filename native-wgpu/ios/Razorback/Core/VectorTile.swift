import Foundation

/// Bounded MVT 2.x decoder (VectorTile.kt). Unknown protobuf fields/layers are
/// skipped without allocation.
enum VectorTile {
    struct DecodeError: Error, CustomStringConvertible { let description: String }
    struct Point: Hashable { let x: Double; let y: Double; init(_ x: Double, _ y: Double) { self.x = x; self.y = y } }
    /// properties: String, Double, Int64 or Bool values (as the Kotlin decoder gives).
    struct Feature { let layer: String; let id: Int64; let type: Int; let properties: [String: Any]; let paths: [[Point]] }

    private final class Reader {
        let data: [UInt8]; var at: Int; let end: Int
        init(_ data: [UInt8], _ at: Int = 0, _ end: Int? = nil) { self.data = data; self.at = at; self.end = end ?? data.count }
        func number() throws -> Int64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                if at >= end { throw DecodeError(description: "Truncated vector tile") }
                let b = UInt64(data[at]); at += 1
                if shift == 63 && b > 1 { throw DecodeError(description: "Invalid vector integer") }
                value |= (b & 127) << UInt64(shift)
                if b < 128 { return Int64(bitPattern: value) }
            }
            throw DecodeError(description: "Invalid vector integer")
        }
        func size() throws -> Int {
            let n = try number()
            if n < 0 || n > Int64(end - at) { throw DecodeError(description: "Invalid vector field size") }
            return Int(n)
        }
        func child() throws -> Reader { let size = try size(); let r = Reader(data, at, at + size); at += size; return r }
        func string() throws -> String {
            let size = try size()
            if size > 65536 { throw DecodeError(description: "Oversized vector text") }
            let s = String(decoding: data[at..<at + size], as: UTF8.self); at += size; return s
        }
        func skip(_ wire: Int) throws {
            switch wire {
            case 0: _ = try number()
            case 1: if end - at < 8 { throw DecodeError(description: "Truncated vector value") }; at += 8
            case 2: let n = try size(); at += n
            case 5: if end - at < 4 { throw DecodeError(description: "Truncated vector value") }; at += 4
            default: throw DecodeError(description: "Unsupported vector wire type")
            }
        }
        func floating(_ bytes: Int) throws -> Double {
            if end - at < bytes { throw DecodeError(description: "Truncated vector float") }
            var bits: UInt64 = 0
            for i in 0..<bytes { bits |= UInt64(data[at + i]) << UInt64(8 * i) }
            at += bytes
            return bytes == 4 ? Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits))) : Double(bitPattern: bits)
        }
    }
    /// Kotlin's (n ushr 1) xor -(n and 1).
    @inline(__always) private static func zigzag(_ n: Int64) -> Int64 { Int64(bitPattern: UInt64(bitPattern: n) >> 1) ^ -(n & 1) }
    private static func value(_ r: Reader) throws -> Any {
        var result: Any = ""
        while r.at < r.end {
            let tag = Int(truncatingIfNeeded: try r.number())
            switch tag {
            case 10: result = try r.string()
            case 21: result = try r.floating(4)
            case 25: result = try r.floating(8)
            case 32, 40: result = try r.number()
            case 48: result = zigzag(try r.number())
            case 56: result = try r.number() != 0
            default: try r.skip(tag & 7)
            }
        }
        return result
    }
    static func decode(_ bytes: [UInt8], _ z: Int, _ x: Int, _ y: Int, _ layers: Set<String>) throws -> [Feature] {
        guard bytes.count <= 8 * 1024 * 1024 && (0...15).contains(z) && (0..<(1 << z)).contains(x) && (0..<(1 << z)).contains(y) else {
            throw DecodeError(description: "Invalid vector tile request")
        }
        var result: [Feature] = []
        let tile = Reader(bytes)
        var totalPoints = 0, totalFeatures = 0
        while tile.at < tile.end {
            let tag = Int(truncatingIfNeeded: try tile.number())
            if tag != 26 { try tile.skip(tag & 7); continue }
            let layer = try tile.child()
            var name = "", extent = 4096
            var keys: [String] = [], values: [Any] = [], features: [Reader] = []
            while layer.at < layer.end {
                let t = Int(truncatingIfNeeded: try layer.number())
                switch t {
                case 10: name = try layer.string()
                case 18: features.append(try layer.child()); totalFeatures += 1; if totalFeatures > 50000 { throw DecodeError(description: "Too many vector features") }
                case 26: keys.append(try layer.string())
                case 34: values.append(try value(try layer.child()))
                case 40: extent = Int(truncatingIfNeeded: try layer.number())
                default: try layer.skip(t & 7)
                }
            }
            if !layers.contains(name) { continue }
            if !(1...65536).contains(extent) { throw DecodeError(description: "Invalid vector extent") }
            let n = Double(1 << z), scale = 1.0 / (Double(extent) * n)
            for feature in features {
                var id: Int64 = 0, type = 0
                var geometry: Reader?
                var tags: [Int] = []
                while feature.at < feature.end {
                    let t = Int(truncatingIfNeeded: try feature.number())
                    switch t {
                    case 8: id = try feature.number()
                    case 18:
                        let tagsReader = try feature.child()
                        while tagsReader.at < tagsReader.end {
                            tags.append(Int(truncatingIfNeeded: try tagsReader.number()))
                            if tags.count > 1024 { throw DecodeError(description: "Too many vector tags") }
                        }
                    case 24: type = Int(truncatingIfNeeded: try feature.number())
                    case 34: geometry = try feature.child()
                    default: try feature.skip(t & 7)
                    }
                }
                guard let geo = geometry else { continue }
                if !(1...3).contains(type) { continue }
                if tags.count % 2 != 0 { throw DecodeError(description: "Invalid vector tags") }
                var props: [String: Any] = [:]
                props.reserveCapacity(tags.count / 2)
                for i in stride(from: 0, to: tags.count, by: 2) {
                    guard let k = keys.getOrNull(tags[i]) else { throw DecodeError(description: "Invalid vector key") }
                    guard let v = values.getOrNull(tags[i + 1]) else { throw DecodeError(description: "Invalid vector value") }
                    props[k] = v
                }
                var paths: [[Point]] = [], path: [Point] = []
                var px: Int64 = 0, py: Int64 = 0
                while geo.at < geo.end {
                    let command = try geo.number()
                    let kind = Int(command & 7)
                    let count = Int64(bitPattern: UInt64(bitPattern: command) >> 3)
                    if !(1...262144).contains(count) { throw DecodeError(description: "Invalid vector geometry count") }
                    switch kind {
                    case 1, 2:
                        for _ in 0..<Int(count) {
                            if kind == 1 && !path.isEmpty { paths.append(path); path = [] }
                            let dx = try geo.number(), dy = try geo.number()
                            px &+= zigzag(dx); py &+= zigzag(dy)
                            if !(-1048576...1048576).contains(px) || !(-1048576...1048576).contains(py) { throw DecodeError(description: "Invalid vector coordinate") }
                            path.append(Point(Double(x) / n + Double(px) * scale, Double(y) / n + Double(py) * scale))
                            totalPoints += 1
                            if totalPoints > 262144 { throw DecodeError(description: "Too many vector vertices") }
                        }
                    case 7:
                        if type != 3 || count != 1 { throw DecodeError(description: "Invalid vector ring") }
                        if !path.isEmpty && path.last! != path.first! { path.append(path.first!) }
                    default: throw DecodeError(description: "Unsupported vector command")
                    }
                }
                if !path.isEmpty { paths.append(path) }
                result.append(Feature(layer: name, id: id, type: type, properties: props, paths: paths))
            }
        }
        return result
    }
}
