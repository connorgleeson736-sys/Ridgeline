import Foundation

/// Walks that share a path, drawn once along it. DOC keeps a line per walk, so a Great
/// Walk, its sections and the circuits through it lie over one another (about 28% of all of
/// them); drawn dashed, each filled the others' gaps and the track looked solid.
/// SharedLines.kt, line for line.
enum SharedLines {
    /// Metres: within NEAR of a line already drawn is the same path, until LEAVE from it.
    private static let NEAR = 30.0, LEAVE = 45.0, STEP = 25.0
    /// A shorter shared stretch (a crossing) stays; a shorter stretch between two shared ones goes.
    private static let MIN_CUT = 150.0, MIN_KEEP = 60.0
    /// Grid cells of about 55 m in New Zealand.
    private static let CELLS = 524288.0

    private struct Sample { let point: VectorTile.Point; let d: Double; let vertex: Bool; var shared = false }
    private struct Run { let from: Int; var to: Int; let shared: Bool }

    /// The stretches of [lines]' paths to draw, each path first cut to the tile by [clip].
    /// The longest walk keeps a shared path.
    static func drawnOnce(_ lines: [DocWalks.Line], _ clip: ([VectorTile.Point]) -> [[VectorTile.Point]]) -> [[VectorTile.Point]] {
        var grid: [Int64: [VectorTile.Point]] = [:]
        var out: [[VectorTile.Point]] = []
        func cell(_ v: Double) -> Int { Int(floor(v * CELLS)) }
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(y) }
        let ordered = lines.sorted { (a: DocWalks.Line, b: DocWalks.Line) -> Bool in a.meters != b.meters ? a.meters > b.meters : a.guid < b.guid }
        for line in ordered { for whole in line.paths { for path in clip(whole) where path.count >= 2 {
            let unit = DocWalks.worldMeters(1.0, path[0].y)
            var samples = sample(path, unit)
            let n = Int(ceil(LEAVE * unit * CELLS))
            var on = false
            for s in samples.indices {
                let p = samples[s].point, cx = cell(p.x), cy = cell(p.y)
                var best = Double.greatestFiniteMagnitude
                for i in (cx - n)...(cx + n) { for j in (cy - n)...(cy + n) {
                    guard let near = grid[key(i, j)] else { continue }
                    for q in near { best = min(best, hypot(q.x - p.x, q.y - p.y)) }
                } }
                on = best / unit <= (on ? LEAVE : NEAR)
                samples[s].shared = on
            }
            out.append(contentsOf: cut(path, &samples))
            for s in samples where !s.shared { grid[key(cell(s.point.x), cell(s.point.y)), default: []].append(s.point) }
        } } }
        return out
    }
    /// Points every STEP metres or less along [path], its own among them.
    private static func sample(_ path: [VectorTile.Point], _ unit: Double) -> [Sample] {
        var out: [Sample] = [], d = 0.0
        for (i, p) in path.enumerated() {
            if i > 0 {
                let a = path[i - 1], m = hypot(p.x - a.x, p.y - a.y) / unit, n = Int(ceil(m / STEP))
                var k = 1
                while k < n {
                    let t = Double(k) / Double(n)
                    out.append(Sample(point: VectorTile.Point(a.x + (p.x - a.x) * t, a.y + (p.y - a.y) * t), d: d + m * t, vertex: false))
                    k += 1
                }
                d += m
            }
            out.append(Sample(point: p, d: d, vertex: true))
        }
        return out
    }
    private static func runs(_ samples: [Sample]) -> [Run] {
        var out: [Run] = []
        for (i, s) in samples.enumerated() {
            if let last = out.last, last.shared == s.shared { out[out.count - 1].to = i } else { out.append(Run(from: i, to: i, shared: s.shared)) }
        }
        return out
    }
    private static func flip(_ samples: inout [Sample], _ shared: Bool, _ shorter: Double) {
        let all = runs(samples)
        if all.count < 2 { return }
        for r in all where r.shared == shared && samples[r.to].d - samples[r.from].d < shorter {
            for i in r.from...r.to { samples[i].shared = !shared }
        }
    }
    /// [path] without its shared stretches (itself when it has none).
    private static func cut(_ path: [VectorTile.Point], _ samples: inout [Sample]) -> [[VectorTile.Point]] {
        flip(&samples, true, MIN_CUT); flip(&samples, false, MIN_KEEP)
        let all = runs(samples)
        if all.count == 1 { return all[0].shared ? [] : [path] }
        var out: [[VectorTile.Point]] = []
        for r in all where !r.shared {
            // One point into the shared stretch on each side, so the lines meet.
            let from = max(0, r.from - 1), to = min(samples.count - 1, r.to + 1)
            var part: [VectorTile.Point] = []
            for i in from...to where i == from || i == to || samples[i].vertex { part.append(samples[i].point) }
            if part.count > 1 { out.append(part) }
        }
        return out
    }
}
