import Foundation

/// A map tile (GpuUploadQueue.Id): its zoom and column/row, and its extent in Web
/// Mercator world units (0..1).
struct TileId: Hashable, CustomStringConvertible {
    let z: Int, x: Int, y: Int
    init(_ z: Int, _ x: Int, _ y: Int) { self.z = z; self.x = x; self.y = y }
    var bounds: [Double] { let n = Double(1 << z); return [Double(x) / n, Double(y) / n, (Double(x) + 1.0) / n, (Double(y) + 1.0) / n] }
    var packed: Int64 { (Int64(z) << 44) | (Int64(x) << 22) | Int64(y) }
    var description: String { "\(z)/\(x)/\(y)" }
}

/// Taps on drawn track lines (MapLayers.trackAt). (TrackHits.kt)
enum TrackHits {
    /// Distance from ([x], [y]) to the polyline [path], in its own units (Web
    /// Mercator world units: isotropic, so nearest is nearest on the ground).
    static func distance(_ path: [VectorTile.Point], _ x: Double, _ y: Double) -> Double {
        if path.isEmpty { return .infinity }
        if path.count == 1 { return hypot(path[0].x - x, path[0].y - y) }
        var best = Double.infinity
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i], dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy
            let t = len == 0.0 ? 0.0 : (((x - a.x) * dx + (y - a.y) * dy) / len).coerceIn(0.0, 1.0)
            let d = hypot(a.x + dx * t - x, a.y + dy * t - y)
            if d < best { best = d }
        }
        return best
    }
}

/// Immutable national geometry, indexed once. A rejected chunk terminates its fragment. (BoundaryIndex.kt)
final class BoundaryIndex {
    private struct Chunk { let first: Int, end: Int, bounds: [Double] }
    private struct Path { let points: [VectorTile.Point], bounds: [Double], chunks: [Chunk] }
    private let paths: [Path]
    private var cached: [TileId: [[VectorTile.Point]]] = [:], cacheOrder: [TileId] = []
    private(set) var segmentTests: Int64 = 0
    private let lock = NSLock()
    init(_ paths: [[VectorTile.Point]]) {
        self.paths = paths.filter { $0.count > 1 }.map { p in
            Path(points: p, bounds: BoundaryIndex.bounds(p, 0, p.count - 1), chunks: stride(from: 1, to: p.count, by: 32).map { first in
                let end = min(first + 32, p.count); return Chunk(first: first, end: end, bounds: BoundaryIndex.bounds(p, first - 1, end - 1))
            })
        }
    }
    func fragments(_ id: TileId) -> [[VectorTile.Point]] {
        lock.lock(); defer { lock.unlock() }
        if let c = cached[id] { return c }
        let box = id.bounds
        var result: [[VectorTile.Point]] = []
        for path in paths where BoundaryIndex.overlaps(path.bounds, box) {
            result += BoundaryIndex.clip(path.points, box, path.chunks.filter { BoundaryIndex.overlaps($0.bounds, box) }.map { $0.first..<$0.end }) { segmentTests += 1 }
        }
        cached[id] = result; cacheOrder.append(id)
        if cached.count > 128 { cached[cacheOrder.removeFirst()] = nil }
        return result
    }
    private static func bounds(_ p: [VectorTile.Point], _ first: Int, _ last: Int) -> [Double] {
        var b = [Double.infinity, Double.infinity, -Double.infinity, -Double.infinity]
        for i in first...last { b[0] = min(b[0], p[i].x); b[1] = min(b[1], p[i].y); b[2] = max(b[2], p[i].x); b[3] = max(b[3], p[i].y) }
        return b
    }
    private static func overlaps(_ a: [Double], _ b: [Double]) -> Bool { !(a[2] < b[0] || a[0] > b[2] || a[3] < b[1] || a[1] > b[3]) }
    static func clip(_ path: [VectorTile.Point], _ box: [Double], _ ranges: [Range<Int>]? = nil, _ tested: () -> Void = {}) -> [[VectorTile.Point]] {
        var result: [[VectorTile.Point]] = [], part: [VectorTile.Point] = [], previous = 0
        func flush() { if part.count > 1 { result.append(part) }; part = [] }
        for range in ranges ?? [1..<max(1, path.count)] {
            if range.lowerBound != previous + 1 { flush() }
            for i in range {
                tested()
                let a = path[i - 1], b = path[i], dx = b.x - a.x, dy = b.y - a.y
                var t0 = 0.0, t1 = 1.0
                func edge(_ p: Double, _ q: Double) -> Bool {
                    if p == 0.0 { return q >= 0 }
                    let t = q / p
                    if p < 0 { if t > t1 { return false }; t0 = max(t0, t) } else { if t < t0 { return false }; t1 = min(t1, t) }
                    return true
                }
                if edge(-dx, a.x - box[0]) && edge(dx, box[2] - a.x) && edge(-dy, a.y - box[1]) && edge(dy, box[3] - a.y) {
                    let p = VectorTile.Point(a.x + dx * t0, a.y + dy * t0), q = VectorTile.Point(a.x + dx * t1, a.y + dy * t1)
                    if !part.isEmpty && part.last! != p { flush() }
                    if part.isEmpty { part.append(p) }
                    part.append(q)
                } else if !part.isEmpty { flush() }
                previous = i
            }
        }
        flush()
        return result
    }
}

/// Huts on a planned route, marked on its elevation profile: every DOC hut
/// (offline place search) within [REACH] metres of the route's line, at its
/// distance along the profile (its nearest point on the line). (RouteHuts.kt)
enum RouteHuts {
    static let REACH = 200.0
    static func along(_ profile: [NativeGeo.ProfilePoint], _ within: ([Double]) -> [PlaceSearch.Place], _ reach: Double = REACH) -> [(Double, String)] {
        if profile.count < 2 { return [] }
        let line = profile.map { $0.point }
        guard let box = DocTracks.bounds(line, reach) else { return [] }
        let lat = line.sumOf { $0.latitude } / Double(line.count)
        // Local metres (equirectangular about the route): plenty at hut distances.
        let my = 111_320.0, mx = my * cos(lat.radians)
        var best: [String: (Double, Double, String)] = [:]
        for h in within(box) where h.kind == "hut" {
            let px = h.longitude * mx, py = h.latitude * my
            var near = Double.greatestFiniteMagnitude, at = 0.0
            for i in 1..<profile.count {
                let a = line[i - 1], b = line[i]
                let ax = a.longitude * mx, ay = a.latitude * my, dx = b.longitude * mx - ax, dy = b.latitude * my - ay
                let len = dx * dx + dy * dy
                let t = len > 0 ? (((px - ax) * dx + (py - ay) * dy) / len).coerceIn(0.0, 1.0) : 0.0
                let d = hypot(ax + dx * t - px, ay + dy * t - py)
                if d < near { near = d; at = profile[i - 1].distance + (profile[i].distance - profile[i - 1].distance) * t }
            }
            if near > reach { continue }
            let name = DocTracks.hutName(h.name), key = name.lowercased()
            if (best[key]?.0 ?? Double.greatestFiniteMagnitude) > near { best[key] = (near, at, name) }
        }
        return best.values.sorted { $0.1 < $1.1 || ($0.1 == $1.1 && $0.2 < $1.2) }.map { ($0.1, $0.2) }
    }
}

/// World Magnetic Model (NOAA/NCEI and BGS; public domain): declination at
/// a place and date, from the model's coefficient file (assets/wmm). The
/// standard spherical-harmonic synthesis, as NOAA's reference software. (MagneticModel.kt)
final class MagneticModel {
    private let maxOrder = 12
    let epoch: Double
    private var c = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13)
    private var cd = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13)
    private var k = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13)
    private var fn = [Double](repeating: 0, count: 13), fm = [Double](repeating: 0, count: 13)
    init(_ cof: String) {
        let ws = JRegex("\\s+")
        let lines = cof.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).map { String($0).ktrim }.filter { !$0.isEmpty }
        epoch = Double(ws.split(lines.first ?? "0")[0]) ?? 0
        for line in lines.dropFirst() {
            if line.hasPrefix("9999") { break }
            let v = ws.split(line)
            guard v.count >= 6, let n = Int(v[0]), let m = Int(v[1]) else { continue }
            if n > maxOrder || m > n { continue }
            c[m][n] = Double(v[2]) ?? 0; cd[m][n] = Double(v[4]) ?? 0
            if m != 0 { c[n][m - 1] = Double(v[3]) ?? 0; cd[n][m - 1] = Double(v[5]) ?? 0 }
        }
        // Schmidt normalisation.
        var snorm = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13); snorm[0][0] = 1.0
        for n in 1...maxOrder {
            let dn = Double(n)
            snorm[0][n] = snorm[0][n - 1] * (2.0 * dn - 1) / dn
            var j = 2.0
            for m in 0...n {
                let dm = Double(m)
                k[m][n] = ((dn - 1.0) * (dn - 1) - dm * dm) / ((2.0 * dn - 1) * (2.0 * dn - 3))
                if m > 0 {
                    let flnmj = ((dn - dm + 1.0) * j) / (dn + dm)
                    snorm[m][n] = snorm[m - 1][n] * sqrt(flnmj); j = 1.0
                    c[n][m - 1] *= snorm[m][n]; cd[n][m - 1] *= snorm[m][n]
                }
                c[m][n] *= snorm[m][n]; cd[m][n] *= snorm[m][n]
            }
            fn[n] = dn + 1.0; fm[n] = dn
        }
        k[1][1] = 0.0; fn[0] = 1.0; fm[0] = 0.0
    }
    /// Declination in degrees (east positive) at geodetic [latitude], [longitude]
    /// (degrees), [altitudeKm] above the ellipsoid, on [year] (decimal).
    func declination(_ latitude: Double, _ longitude: Double, _ year: Double, _ altitudeKm: Double = 0.0) -> Double {
        let a = 6378.137, b = 6356.7523142, re = 6371.2
        let a2 = a * a, b2 = b * b, c2 = a2 - b2, a4 = a2 * a2, b4 = b2 * b2, c4 = a4 - b4
        let dt = year - epoch
        let rlon = longitude.radians, rlat = latitude.radians
        let srlon = sin(rlon), crlon = cos(rlon), srlat = sin(rlat), crlat = cos(rlat)
        let srlat2 = srlat * srlat, crlat2 = crlat * crlat
        // Geodetic to spherical coordinates.
        let q = sqrt(a2 - c2 * srlat2), q1 = altitudeKm * q, q2 = pow((q1 + a2) / (q1 + b2), 2)
        let ct = srlat / sqrt(q2 * crlat2 + srlat2), st = sqrt(1 - ct * ct)
        let r2 = altitudeKm * altitudeKm + 2 * q1 + (a4 - c4 * srlat2) / (q * q), r = sqrt(r2)
        let d = sqrt(a2 * crlat2 + b2 * srlat2)
        let ca = (altitudeKm + d) / r, sa = c2 * crlat * srlat / (r * d)
        var sp = [Double](repeating: 0, count: 13), cp = [Double](repeating: 0, count: 13)
        sp[0] = 0.0; cp[0] = 1.0; sp[1] = srlon; cp[1] = crlon
        for m in 2...maxOrder { sp[m] = sp[1] * cp[m - 1] + cp[1] * sp[m - 1]; cp[m] = cp[1] * cp[m - 1] - sp[1] * sp[m - 1] }
        var p = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13), dp = p
        p[0][0] = 1.0; dp[0][0] = 0.0
        let aor = re / r
        var ar = aor * aor, br = 0.0, bt = 0.0, bp = 0.0
        for n in 1...maxOrder {
            ar *= aor
            for m in 0...n {
                if n == m { p[m][n] = st * p[m - 1][n - 1]; dp[m][n] = st * dp[m - 1][n - 1] + ct * p[m - 1][n - 1] }
                else if n == 1 && m == 0 { p[m][n] = ct * p[m][n - 1]; dp[m][n] = ct * dp[m][n - 1] - st * p[m][n - 1] }
                else if n > 1 && n != m {
                    if m > n - 2 { p[m][n - 2] = 0.0; dp[m][n - 2] = 0.0 }
                    p[m][n] = ct * p[m][n - 1] - k[m][n] * p[m][n - 2]
                    dp[m][n] = ct * dp[m][n - 1] - st * p[m][n - 1] - k[m][n] * dp[m][n - 2]
                }
                let g = c[m][n] + dt * cd[m][n], h = m != 0 ? c[n][m - 1] + dt * cd[n][m - 1] : 0.0
                let par = ar * p[m][n]
                let temp1 = m == 0 ? g * cp[m] : g * cp[m] + h * sp[m]
                let temp2 = m == 0 ? g * sp[m] : g * sp[m] - h * cp[m]
                bt -= ar * temp1 * dp[m][n]
                bp += fm[m] * temp2 * par
                br += fn[n] * temp1 * par
            }
        }
        if st != 0.0 { bp /= st }
        let bx = -bt * ca - br * sa, by = bp
        return atan2(by, bx).degrees
    }
    /// Decimal year for [millis] (UTC).
    static func year(_ millis: Int64) -> Double {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: Double(millis) / 1000)
        let y = cal.component(.year, from: date), day = cal.ordinality(of: .day, in: .year, for: date) ?? 1
        let days = cal.range(of: .day, in: .year, for: date)?.count ?? 365
        return Double(y) + (Double(day - 1) + Double(cal.component(.hour, from: date)) / 24.0) / Double(days)
    }
}
