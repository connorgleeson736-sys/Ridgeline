import Foundation

/// The app's bundled data (Android's assets folder, shared): read by path, as
/// AssetManager.open. In the app, the bundle; in tests, the folder itself.
protocol AssetSource: AnyObject {
    /// The file's bytes, or nil when it is not bundled.
    func data(_ path: String) -> Data?
}
extension AssetSource {
    func text(_ path: String) -> String? { data(path).map { String(decoding: $0, as: UTF8.self) } }
}
/// Assets in a folder (the app bundle's "assets", or Android's assets folder in tests).
final class FolderAssets: AssetSource {
    let root: URL
    init(_ root: URL) { self.root = root }
    func data(_ path: String) -> Data? { try? Data(contentsOf: root.appendingPathComponent(path)) }
}

/// Gzip (RFC 1952) inflation, for assets stored compressed (GZIPInputStream).
enum Gzip {
    static func inflate(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        let flags = b[3]
        var at = 10
        if flags & 4 != 0 { guard at + 2 <= b.count else { return nil }; at += 2 + Int(b[at]) | Int(b[at + 1]) << 8 }
        if flags & 8 != 0 { while at < b.count && b[at] != 0 { at += 1 }; at += 1 }
        if flags & 16 != 0 { while at < b.count && b[at] != 0 { at += 1 }; at += 1 }
        if flags & 2 != 0 { at += 2 }
        guard at < b.count else { return nil }
        return Inflate.raw(Array(b[at...]))
    }
}

/// DEFLATE (RFC 1951) decoding, in Swift so the core needs no system library.
enum Inflate {
    private struct Bits {
        let data: [UInt8]; var at = 0; var bit = 0
        mutating func next(_ n: Int) -> Int? {
            var v = 0
            for i in 0..<n {
                guard at < data.count else { return nil }
                v |= Int((data[at] >> UInt8(bit)) & 1) << i
                bit += 1; if bit == 8 { bit = 0; at += 1 }
            }
            return v
        }
        mutating func align() { if bit != 0 { bit = 0; at += 1 } }
    }
    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16), symbols: [Int] = []
        init(_ lengths: [Int]) {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var offs = [Int](repeating: 0, count: 16)
            for i in 1..<16 { offs[i] = offs[i - 1] + counts[i - 1] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (s, l) in lengths.enumerated() where l != 0 { symbols[offs[l]] = s; offs[l] += 1 }
        }
        func decode(_ bits: inout Bits) -> Int? {
            var code = 0, first = 0, index = 0
            for len in 1..<16 {
                guard let b = bits.next(1) else { return nil }
                code |= b
                let count = counts[len]
                if code - count < first { return symbols[index + (code - first)] }
                index += count; first += count; first <<= 1; code <<= 1
            }
            return nil
        }
    }
    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static func raw(_ input: [UInt8]) -> Data? {
        var bits = Bits(data: input)
        var out: [UInt8] = []
        out.reserveCapacity(input.count * 4)
        while true {
            guard let last = bits.next(1), let type = bits.next(2) else { return nil }
            switch type {
            case 0:
                bits.align()
                guard bits.at + 4 <= input.count else { return nil }
                let len = Int(input[bits.at]) | Int(input[bits.at + 1]) << 8
                bits.at += 4
                guard bits.at + len <= input.count else { return nil }
                out.append(contentsOf: input[bits.at..<bits.at + len]); bits.at += len
            case 1, 2:
                var lit: Huffman, dist: Huffman
                if type == 1 {
                    lit = Huffman((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
                    dist = Huffman([Int](repeating: 5, count: 30))
                } else {
                    guard let hlit = bits.next(5), let hdist = bits.next(5), let hclen = bits.next(4) else { return nil }
                    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                    var cl = [Int](repeating: 0, count: 19)
                    for i in 0..<(hclen + 4) { guard let v = bits.next(3) else { return nil }; cl[order[i]] = v }
                    let clh = Huffman(cl)
                    var lengths: [Int] = []
                    while lengths.count < hlit + 257 + hdist + 1 {
                        guard let sym = clh.decode(&bits) else { return nil }
                        switch sym {
                        case 0...15: lengths.append(sym)
                        case 16: guard let prev = lengths.last, let r = bits.next(2) else { return nil }; lengths += [Int](repeating: prev, count: 3 + r)
                        case 17: guard let r = bits.next(3) else { return nil }; lengths += [Int](repeating: 0, count: 3 + r)
                        default: guard let r = bits.next(7) else { return nil }; lengths += [Int](repeating: 0, count: 11 + r)
                        }
                    }
                    lit = Huffman(Array(lengths[0..<(hlit + 257)]))
                    dist = Huffman(Array(lengths[(hlit + 257)..<(hlit + 257 + hdist + 1)]))
                }
                while true {
                    guard let sym = lit.decode(&bits) else { return nil }
                    if sym < 256 { out.append(UInt8(sym)); continue }
                    if sym == 256 { break }
                    let li = sym - 257
                    guard li < 29, let le = bits.next(lengthExtra[li]), let ds = dist.decode(&bits), ds < 30, let de = bits.next(distExtra[ds]) else { return nil }
                    let length = lengthBase[li] + le, distance = distBase[ds] + de
                    guard distance <= out.count else { return nil }
                    let start = out.count - distance
                    for i in 0..<length { out.append(out[start + i]) }
                }
            default: return nil
            }
            if last == 1 { break }
        }
        return Data(out)
    }
}
