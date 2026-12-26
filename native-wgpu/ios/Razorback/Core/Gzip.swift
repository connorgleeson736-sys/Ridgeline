import Foundation
#if canImport(Compression)
import Compression
#endif

/// gzip writing and checked reading, for PaintedArea's compact text (java.util.zip's
/// GZIP streams): Assets.swift's inflater reads every DEFLATE block type, so Java's
/// output reads too; the deflater is Apple's Compression where present, stored blocks
/// elsewhere (Linux, for the tests).
extension Gzip {
    static func compress(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff]
        out += deflate(raw)
        out += le32(crc32(raw)) + le32(UInt32(truncatingIfNeeded: raw.count))
        return out
    }
    /// The bytes, or nil unless the header, the data and its CRC-32 and size all check.
    static func decompress(_ data: [UInt8]) -> [UInt8]? {
        guard data.count >= 18, let inflated = inflate(Data(data)) else { return nil }
        let raw = [UInt8](inflated), tail = data.count - 8
        func u32(_ i: Int) -> UInt32 { UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24 }
        guard u32(tail) == crc32(raw), u32(tail + 4) == UInt32(truncatingIfNeeded: raw.count) else { return nil }
        return raw
    }
    private static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)] }
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xffffffff
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
        return c ^ 0xffffffff
    }
    /// Raw DEFLATE.
    static func deflate(_ raw: [UInt8]) -> [UInt8] {
        #if canImport(Compression)
        if !raw.isEmpty {
            var out = [UInt8](repeating: 0, count: raw.count + raw.count / 8 + 1024)
            let n = raw.withUnsafeBufferPointer { src in out.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB) } }
            if n > 0 { return Array(out.prefix(n)) }
        }
        #endif
        return stored(raw)
    }
    /// Stored (uncompressed) blocks of at most 65,535 bytes.
    static func stored(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var at = 0
        repeat {
            let n = min(65535, raw.count - at), last = at + n >= raw.count
            out.append(last ? 1 : 0)
            out += [UInt8(n & 255), UInt8(n >> 8), UInt8(~n & 255), UInt8(~n >> 8 & 255)]
            out += raw[at..<(at + n)]
            at += n
        } while at < raw.count
        return out
    }
}
