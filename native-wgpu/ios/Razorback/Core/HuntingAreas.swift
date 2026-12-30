import Foundation

/// DOC recreational hunting permit areas, served live by the Department of
/// Conservation (ArcGIS "DOC Recreational Hunting Areas", CC BY 4.0). Only permitted
/// areas are requested; each map tile is one query in ArcGIS's compact tile mode.
/// (HuntingAreas.kt)
enum HuntingAreas {
    static let SERVICE = "https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_Recreational_Hunting_Areas/FeatureServer/0/query"
    static let MIN_ZOOM = 7.0
    static let NAME_ZOOM = 11.0
    /// Data tile zoom for a camera zoom: three levels keep requests few.
    static func dataZoom(_ zoom: Double) -> Int { zoom < 10.5 ? 8 : zoom < 12.5 ? 11 : 13 }
    private static let HALF = 20037508.342789244
    static func url(_ z: Int, _ x: Int, _ y: Int) -> String {
        let n = Double(1 << z), size = 2 * HALF / n
        let x0 = -HALF + Double(x) * size, x1 = x0 + size, y1 = HALF - Double(y) * size, y0 = y1 - size
        let tolerance = size / 1024
        func f(_ v: Double) -> String { javaFixed(v, 3) }
        let q = "{\"mode\":\"view\",\"originPosition\":\"upperLeft\",\"tolerance\":\(f(tolerance)),\"extent\":{\"xmin\":\(f(x0)),\"ymin\":\(f(y0)),\"xmax\":\(f(x1)),\"ymax\":\(f(y1)),\"spatialReference\":{\"wkid\":102100}}}"
        return SERVICE + "?where=" + enc("HuntStatus='Permitted'") + "&geometry=\(f(x0)),\(f(y0)),\(f(x1)),\(f(y1))&geometryType=esriGeometryEnvelope&inSR=102100" +
            "&spatialRel=esriSpatialRelIntersects&outFields=OBJECTID,HuntBlockName,PermitArea,BlockType,HuntingWebPage,Ha&returnGeometry=true&outSR=102100" +
            "&resultType=tile&quantizationParameters=" + enc(q) + "&f=pbf"
    }
    private static func enc(_ s: String) -> String { javaUrlEncode(s).replacingOccurrences(of: "+", with: "%20") }
    static func isUrl(_ url: String) -> Bool { url.hasPrefix(SERVICE) }

    /// One permitted area. [rings] are in Web Mercator world units (0..1).
    final class Area {
        let id: Int64, name: String, permitArea: String, type: String, webPage: String, hectares: Double, rings: [[VectorTile.Point]]
        let bounds: [Double]
        init(_ id: Int64, _ name: String, _ permitArea: String, _ type: String, _ webPage: String, _ hectares: Double, _ rings: [[VectorTile.Point]]) {
            self.id = id; self.name = name; self.permitArea = permitArea; self.type = type; self.webPage = webPage; self.hectares = hectares; self.rings = rings
            var b = [Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude]
            for r in rings { for p in r { b[0] = min(b[0], p.x); b[1] = min(b[1], p.y); b[2] = max(b[2], p.x); b[3] = max(b[3], p.y) } }
            bounds = b
        }
        /// Even-odd over all rings, so holes are outside.
        func contains(_ x: Double, _ y: Double) -> Bool {
            if x < bounds[0] || x > bounds[2] || y < bounds[1] || y > bounds[3] { return false }
            var inside = false
            for r in rings where r.count >= 2 { for i in 1..<r.count { let a = r[i - 1], b = r[i]; if (a.y > y) != (b.y > y) && x < a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y) { inside.toggle() } } }
            return inside
        }
        /// A point well inside the area for its name (widest interior span).
        lazy var anchor: VectorTile.Point? = {
            var best: VectorTile.Point?, width = 0.0
            for fraction in [0.5, 0.35, 0.65, 0.2, 0.8] {
                let y = bounds[1] + (bounds[3] - bounds[1]) * fraction
                var hits: [Double] = []
                for r in rings where r.count >= 2 { for i in 1..<r.count { let a = r[i - 1], b = r[i]; if (a.y > y) != (b.y > y) { hits.append(a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)) } } }
                hits.sort()
                var i = 0
                while i < hits.count - 1 { let w = hits[i + 1] - hits[i]; if w > width { width = w; best = VectorTile.Point((hits[i] + hits[i + 1]) / 2, y) }; i += 2 }
            }
            return best
        }()
    }

    /// The area shaded as map lines: diagonal hatching inside it (even-odd over all its
    /// rings), clipped to [box] (world units), on the world's diagonals x+y=k·[spacing].
    static func hatch(_ area: Area, _ box: [Double], _ spacing: Double) -> [[VectorTile.Point]] {
        var out: [[VectorTile.Point]] = []
        let b = area.bounds
        let x0 = max(b[0], box[0]), y0 = max(b[1], box[1]), x1 = min(b[2], box[2]), y1 = min(b[3], box[3])
        if x0 >= x1 || y0 >= y1 || spacing <= 0 { return out }
        var edges: [(Double, Double, Double, Double, Double, Double)] = []
        for r in area.rings where r.count >= 2 { for i in 1..<r.count { let a = r[i - 1], c = r[i]; edges.append((a.x, a.y, c.x, c.y, a.x + a.y, c.x + c.y)) } }
        var crossings: [Double] = []
        var k = ((x0 + y0) / spacing).rounded(.up)
        while k * spacing <= x1 + y1 {
            let u = k * spacing; k += 1.0
            crossings.removeAll(keepingCapacity: true)
            for e in edges {
                let ua = e.4, uc = e.5
                if (ua > u) == (uc > u) { continue }
                let t = (u - ua) / (uc - ua), x = e.0 + (e.2 - e.0) * t, y = e.1 + (e.3 - e.1) * t
                crossings.append(x - y)
            }
            if crossings.count < 2 { continue }
            crossings.sort()
            var i = 0
            while i + 1 < crossings.count {
                var va = crossings[i], vb = crossings[i + 1]; i += 2
                va = max(va, max(2 * x0 - u, u - 2 * y1)); vb = min(vb, min(2 * x1 - u, u - 2 * y0))
                if vb - va <= 1e-12 { continue }
                out.append([VectorTile.Point((u + va) / 2, (u - va) / 2), VectorTile.Point((u + vb) / 2, (u - vb) / 2)])
            }
        }
        return out
    }
    /// Hatch spacing for a data tile of zoom [z]: about 96 lines across it.
    static func hatchSpacing(_ z: Int) -> Double { 1.0 / Double(1 << z) / 96.0 }

    struct DecodeError: Error { let reason: String }
    /// Decodes ArcGIS's FeatureCollection protocol buffer (query f=pbf).
    static func decode(_ bytes: [UInt8]) throws -> [Area] {
        let root = try Pb(bytes, 0, bytes.count)
        guard let query = try root.message(2), let result = try query.message(1) else { return [] }
        var sx = 1.0, sy = 1.0, tx = 0.0, ty = 0.0
        if let t = try result.message(12) {
            if let s = try t.message(2) { sx = s.double(1) ?? 1.0; sy = s.double(2) ?? 1.0 }
            if let o = try t.message(3) { tx = o.double(1) ?? 0.0; ty = o.double(2) ?? 0.0 }
        }
        let fields = try result.messages(13).map { $0.string(1) ?? "" }
        var areas: [Area] = []
        for f in try result.messages(15) {
            let values = try f.messages(1).map { $0.value() }
            var a: [String: Any] = [:]
            for i in fields.indices { if let v = values.getOrNull(i) ?? nil { a[fields[i]] = v } }
            guard let g = try f.message(2) else { continue }
            let lengths = try g.packed(2, false), coords = try g.packed(3, true)
            var rings: [[VectorTile.Point]] = [], x: Int64 = 0, y: Int64 = 0, k = 0
            for n in lengths {
                var ring: [VectorTile.Point] = []
                for _ in 0..<max(0, Int(n)) {
                    if k + 1 >= coords.count { break }
                    x &+= coords[k]; y &+= coords[k + 1]; k += 2
                    let mx = tx + Double(x) * sx, my = ty - Double(y) * sy
                    ring.append(VectorTile.Point((mx / HALF + 1) / 2, (1 - my / HALF) / 2))
                }
                if ring.count >= 2 { rings.append(ring) }
            }
            if rings.isEmpty { continue }
            func number(_ v: Any?) -> Double? { if let l = v as? Int64 { return Double(l) }; return v as? Double }
            areas.append(Area((a["OBJECTID"] as? Int64) ?? number(a["OBJECTID"]).map { jlong($0) } ?? 0, (a["HuntBlockName"] as? String) ?? "", (a["PermitArea"] as? String) ?? "",
                              (a["BlockType"] as? String) ?? "", (a["HuntingWebPage"] as? String) ?? "", number(a["Ha"]) ?? 0.0, rings))
        }
        return areas
    }
    /// A minimal protocol-buffer reader over one message.
    private struct Pb {
        struct Field { let number: Int, wire: Int, start: Int, length: Int, value: UInt64 }
        let bytes: [UInt8]
        let fields: [Field]
        init(_ bytes: [UInt8], _ start: Int, _ end: Int) throws {
            self.bytes = bytes
            var out: [Field] = [], at = start
            while at < end {
                let key = try Pb.varint(bytes, &at, end)
                let number = Int(key >> 3), wire = Int(key & 7)
                switch wire {
                case 0: out.append(Field(number: number, wire: 0, start: 0, length: 0, value: try Pb.varint(bytes, &at, end)))
                case 1: guard at + 8 <= end else { throw DecodeError(reason: "Truncated hunting data") }; out.append(Field(number: number, wire: 1, start: at, length: 8, value: 0)); at += 8
                case 2:
                    let n = Int(truncatingIfNeeded: try Pb.varint(bytes, &at, end))
                    guard n >= 0 && n <= end - at else { throw DecodeError(reason: "Truncated hunting data") }
                    out.append(Field(number: number, wire: 2, start: at, length: n, value: 0)); at += n
                case 5: guard at + 4 <= end else { throw DecodeError(reason: "Truncated hunting data") }; out.append(Field(number: number, wire: 5, start: at, length: 4, value: 0)); at += 4
                default: throw DecodeError(reason: "Unsupported protocol buffer wire type \(wire)")
                }
            }
            fields = out
        }
        static func varint(_ b: [UInt8], _ at: inout Int, _ end: Int) throws -> UInt64 {
            var shift: UInt64 = 0, v: UInt64 = 0
            while true {
                guard at < end && shift < 64 else { throw DecodeError(reason: "Truncated hunting data") }
                let c = UInt64(b[at]); at += 1
                v |= (c & 0x7f) << shift
                if c < 0x80 { return v }
                shift += 7
            }
        }
        func message(_ n: Int) throws -> Pb? { guard let f = fields.first(where: { $0.number == n && $0.wire == 2 }) else { return nil }; return try Pb(bytes, f.start, f.start + f.length) }
        func messages(_ n: Int) throws -> [Pb] { try fields.filter { $0.number == n && $0.wire == 2 }.map { try Pb(bytes, $0.start, $0.start + $0.length) } }
        private func le64(_ at: Int) -> UInt64 { var v: UInt64 = 0; for i in 0..<8 { v |= UInt64(bytes[at + i]) << (8 * UInt64(i)) }; return v }
        private func le32(_ at: Int) -> UInt32 { var v: UInt32 = 0; for i in 0..<4 { v |= UInt32(bytes[at + i]) << (8 * UInt32(i)) }; return v }
        func double(_ n: Int) -> Double? { fields.first { $0.number == n && $0.wire == 1 }.map { Double(bitPattern: le64($0.start)) } }
        func string(_ n: Int) -> String? { fields.first { $0.number == n && $0.wire == 2 }.map { String(decoding: bytes[$0.start..<($0.start + $0.length)], as: UTF8.self) } }
        func packed(_ n: Int, _ signed: Bool) throws -> [Int64] {
            guard let f = fields.first(where: { $0.number == n && $0.wire == 2 }) else { return [] }
            var out: [Int64] = [], at = f.start
            let end = f.start + f.length
            while at < end {
                let v = try Pb.varint(bytes, &at, end)
                out.append(signed ? Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1))) : Int64(bitPattern: v))
            }
            return out
        }
        /// An ArcGIS Value: string, float, double, or one of the integer kinds.
        func value() -> Any? {
            guard let f = fields.first else { return nil }
            switch f.number {
            case 1: return string(1)
            case 2: return f.wire == 5 ? Double(Float(bitPattern: le32(f.start))) : nil
            case 3: return f.wire == 1 ? Double(bitPattern: le64(f.start)) : nil
            case 4, 8: return Int64(bitPattern: (f.value >> 1) ^ (0 &- (f.value & 1)))
            case 5, 6, 7: return Int64(bitPattern: f.value)
            case 9: return f.value != 0
            default: return nil
            }
        }
    }
}
