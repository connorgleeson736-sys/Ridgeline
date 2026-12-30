import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// Parity with the Android app: VectorTile decoding, TopographyStyle's lines and
/// labels and its crossings, against what the Kotlin code produced for the same
/// tiles (SwiftGoldens.kt → Goldens/topography.json). Must match exactly.
final class TopographyGoldenTests: XCTestCase {
    private func json(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Goldens/\(name)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func num(_ v: Any?) -> Double { (v as? NSNumber).map(exactDouble) ?? .nan }
    private func point(_ v: Any?) -> VectorTile.Point { let a = v as? [Any] ?? []; return VectorTile.Point(num(a.first), num(a.last)) }
    private func same(_ a: Double, _ b: Double) -> Bool { a == b || (a.isNaN && b.isNaN) }
    /// SwiftGoldens.digest: count, ends and an order-sensitive sum.
    private func check(_ points: [VectorTile.Point], _ want: [String: Any], _ what: String) {
        var d = 0.0
        for (i, x) in points.enumerated() { d += x.x * Double(i + 1) + x.y * Double(i + 2) }
        XCTAssertEqual(points.count, (want["n"] as? NSNumber)?.intValue, "\(what): points")
        guard !points.isEmpty else { return }
        XCTAssertEqual(points.first, point(want["first"]), "\(what): first point")
        XCTAssertEqual(points.last, point(want["last"]), "\(what): last point")
        XCTAssertEqual(d, num(want["sum"]), "\(what): point sum")
    }
    private func state(_ name: String) -> MapSettings.State {
        var s = MapSettings.State()
        switch name {
        case "contours": s.contours = true
        case "nothing": s.names = false; s.peaks = false; s.roads = false; s.tracks = false; s.huts = false
        default: break
        }
        return s
    }

    func testDecodingBuildingAndCrossingsMatchAndroid() throws {
        let style = try TopographyStyle(String(decoding: try Fixtures.asset("topography-style.json"), as: UTF8.self))
        let tiles = try XCTUnwrap(try json("topography.json")["tiles"] as? [[String: Any]])
        XCTAssertEqual(2, tiles.count)
        for tile in tiles {
            let file = tile["file"] as? String ?? ""
            let z = (tile["z"] as? NSNumber)?.intValue ?? 0, x = (tile["x"] as? NSNumber)?.intValue ?? 0, y = (tile["y"] as? NSNumber)?.intValue ?? 0
            let bytes = [UInt8](try Data(contentsOf: Fixtures.root.appendingPathComponent("android/app/src/test/fixtures/\(file)")))
            // The layers asked for, then every feature as decoded.
            let everything = style.sourceLayers(state("contours"), 16).union(["streets", "contours", "place_labels", "water_lines", "water_polygons", "pois", "boundaries"])
            XCTAssertEqual(everything.sorted(), tile["decodedLayers"] as? [String], "\(file): layers")
            let decoded = try VectorTile.decode(bytes, z, x, y, everything)
            let features = tile["features"] as? [[String: Any]] ?? []
            XCTAssertEqual(decoded.count, features.count, "\(file): features")
            for (i, (f, want)) in zip(decoded, features).enumerated() {
                let what = "\(file) feature \(i)"
                XCTAssertEqual(f.layer, want["layer"] as? String, what)
                XCTAssertEqual(String(f.id), want["id"] as? String, what)
                XCTAssertEqual(f.type, (want["type"] as? NSNumber)?.intValue, what)
                let props = want["properties"] as? [String: [String: Any]] ?? [:]
                XCTAssertEqual(Set(f.properties.keys), Set(props.keys), "\(what): property names")
                for (k, v) in f.properties {
                    let w = props[k] ?? [:]
                    switch v {
                    case let n as Int64: XCTAssertEqual(String(n), w["long"] as? String, "\(what).\(k)")
                    case let n as Double: XCTAssertTrue(same(n, num(w["double"])), "\(what).\(k): \(n) vs \(w)")
                    case let b as Bool: XCTAssertEqual(b, w["bool"] as? Bool, "\(what).\(k)")
                    default: XCTAssertEqual("\(v)", w["string"] as? String, "\(what).\(k)")
                    }
                }
                let paths = want["paths"] as? [[String: Any]] ?? []
                XCTAssertEqual(f.paths.count, paths.count, "\(what): paths")
                for (j, (p, w)) in zip(f.paths, paths).enumerated() { check(p, w, "\(what) path \(j)") }
            }
            // Lines and labels, per state, zoom and tile zoom.
            let builds = tile["builds"] as? [[String: Any]] ?? []
            XCTAssertFalse(builds.isEmpty)
            for build in builds {
                let s = state(build["state"] as? String ?? ""), zoom = num(build["zoom"]), tileZoom = num(build["tileZoom"])
                let what = "\(file) \(build["state"] ?? "") z\(zoom) tile z\(tileZoom)"
                let layers = style.sourceLayers(s, zoom)
                XCTAssertEqual(layers.sorted(), build["layers"] as? [String], "\(what): layers")
                let out = style.build(try VectorTile.decode(bytes, z, x, y, layers), s, zoom, tileZoom: tileZoom)
                let lines = build["lines"] as? [[String: Any]] ?? [], labels = build["labels"] as? [[String: Any]] ?? []
                XCTAssertEqual(out.lines.count, lines.count, "\(what): lines")
                for (i, (l, w)) in zip(out.lines, lines).enumerated() {
                    let at = "\(what) line \(i)"
                    check(l.points, w["points"] as? [String: Any] ?? [:], at)
                    XCTAssertEqual(Int(l.color), (w["color"] as? NSNumber)?.intValue, "\(at): colour")
                    XCTAssertTrue(same(Double(l.width), num(w["width"])), "\(at): width")
                    XCTAssertTrue(same(Double(l.dash), num(w["dash"])), "\(at): dash")
                    XCTAssertTrue(same(Double(l.gap), num(w["gap"])), "\(at): gap")
                    XCTAssertEqual(l.order, (w["order"] as? NSNumber)?.intValue, "\(at): order")
                }
                XCTAssertEqual(out.labels.count, labels.count, "\(what): labels")
                for (i, (l, w)) in zip(out.labels, labels).enumerated() {
                    let at = "\(what) label \(i) \(l.text)"
                    XCTAssertEqual(l.point, point(w["point"]), "\(at): point")
                    XCTAssertEqual(l.text, w["text"] as? String, at)
                    XCTAssertTrue(same(Double(l.size), num(w["size"])), "\(at): size")
                    XCTAssertEqual(Int(l.color), (w["color"] as? NSNumber)?.intValue, "\(at): colour")
                    XCTAssertTrue(same(l.priority, num(w["priority"])), "\(at): priority")
                    XCTAssertEqual(l.bold, w["bold"] as? Bool, "\(at): bold")
                    XCTAssertEqual(l.circle, w["circle"] as? Bool, "\(at): circle")
                    XCTAssertEqual(l.key, w["key"] as? String, "\(at): key")
                    XCTAssertEqual(l.anchor, w["anchor"] as? String, "\(at): anchor")
                    XCTAssertEqual(l.variable, w["variable"] as? Bool, "\(at): variable")
                    XCTAssertTrue(same(Double(l.spacing), num(w["spacing"])), "\(at): spacing")
                    XCTAssertEqual(l.ref, w["ref"] as? String, "\(at): ref")
                    XCTAssertEqual(l.section, w["section"] as? Bool, "\(at): section")
                }
            }
            // Where lines cross the label grid.
            for c in tile["crossings"] as? [[String: Any]] ?? [] {
                let raw: [Any] = c["path"] as? [Any] ?? []
                let path: [VectorTile.Point] = raw.map { point($0) }
                let g = (c["g"] as? NSNumber)?.intValue ?? 0
                let got = TopographyStyle.crossings(path, g), want = c["out"] as? [[String: Any]] ?? []
                XCTAssertEqual(got.count, want.count, "\(file) crossings g\(g)")
                for ((p, k), w) in zip(got, want) {
                    XCTAssertEqual(p, point(w["p"])); XCTAssertEqual(k, w["k"] as? String)
                }
            }
        }
    }
}
