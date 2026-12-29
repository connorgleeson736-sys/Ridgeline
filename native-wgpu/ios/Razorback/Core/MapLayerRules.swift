import Foundation

/// MapLayers.kt's constants and pure rules (its companion object): which tiles and
/// zooms the overlays read, the trail's colours and widths, track pieces across tiles.
enum MapLayerRules {
    /// Capacitor's topographic source: maxzoom 14, overzoomed beyond.
    static let VECTOR_MAX_ZOOM = 14
    static let PARALLEL_TILES = 4
    /// Newly arrived overlay tiles appear within this time while moving (s).
    static let GESTURE_PUBLISH = 0.1
    /// View selection runs at most this often, never postponed by movement (s).
    static let SELECTION = 0.05
    static let POWER_PLACEMENT = 0.2, POWER_SELECTION = 0.25
    /// Hunting permit area outline and name colours (blaze orange).
    static let HUNTING_LINE = Int32(bitPattern: 0xF0FF6A13), HUNTING_TEXT = Int32(bitPattern: 0xFFFFA25F)
    /// Hunting areas shaded by translucent blaze-orange hatching under their outline.
    static let HUNTING_HATCH = Int32(bitPattern: 0x4DFF6A13)
    /// Te Araroa: the trail's red on a dark edge, its bypasses dashed, as on the website.
    static let TA_LINE = Int32(bitPattern: 0xFFEF3B5D), TA_HALO = Int32(bitPattern: 0xBF280A10), TA_OPTION = Int32(bitPattern: 0xE6EF3B5D)
    /// Food stops and shops by kind: supermarket, store, café, send a box.
    static func foodColour(_ kind: String) -> Int32 {
        switch kind {
        case "supermarket": return Int32(bitPattern: 0xFF22A35A)
        case "store": return Int32(bitPattern: 0xFF2B8C7E)
        case "cafe": return Int32(bitPattern: 0xFFC4742F)
        default: return TA_LINE
        }
    }
    /// A food badge (FoodIcons, set by the app) [size] points across; nil: a plain dot.
    /// A hut's or bivouac's symbol at a map zoom, drawn by the app (HutIcons); nil in tests: a dot.
    static var hutSymbol: ((String, Double) -> MapSpriteImage?)? = nil
    static var foodBadge: ((String, Int) -> MapSpriteImage?)? = nil
    /// Label keys: taps on them open Te Araroa's pages ([TA_NAME]: the trail).
    static let TA_NAME = "te-araroa-name", TA_STOP = "te-araroa-stop", TA_SHOP = "te-araroa-shop", TA_PLACE = "te-araroa-place"
    /// The data zoom Te Araroa's lines are simplified for, by camera zoom.
    static func taZoom(_ zoom: Double) -> Int { zoom < 7 ? 5 : zoom < 9.5 ? 8 : zoom < 12 ? 11 : 13 }
    /// DOC's walks drawn from this zoom, until the map's own tracks start.
    static let FAR_TRACKS_ZOOM = 9.0
    static let NEAR_TRACKS_ZOOM = 12.0
    /// The trail's name lettering (IM FELL English SC, OFL; assets/te-araroa).
    static let TA_FONT = "te-araroa/IMFellEnglishSC-Regular.ttf"
    static let TA_ORDER = 1_000_000
    /// The painted Te Araroa name's height (dp) at the middle of its zoom band.
    static let NAME_PX = 12.0
    /// Large DOC walks named from here, one zoom before the map's own track names start.
    static let FAR_NAMES_ZOOM = 11.0
    /// How far from a track line (in dp on screen) a tap still opens it.
    static let TAP_DP = 18.0
    /// The map's track style at its first zoom (topography-style.json nz-tracks, -halo).
    static let TRACK_HALO = Int32(bitPattern: 0xCC0F1E1F), TRACK_LINE = Int32(bitPattern: 0xFFF6DB94)
    /// Styled zoom bands kept per tile.
    static let STYLES_PER_TILE = 3
    /// Map tiles followed for a tapped track's line (zoom 14, ~1.7 km in NZ).
    static let TRACK_TILES = 160
    /// Map tiles visited along a large DOC walk (about 200 km of track).
    static let WALK_TILES = 240
    /// Map tiles read around a walk for its start and end options.
    static let AREA_TILES = 120
    /// The map this far around DOC's line is read for a walk's options.
    static let AREA_METERS = 2000.0
    /// DOC connections are re-warmed this often while track names are shown (s).
    static let WARM = 240.0
    /// Retry a refused request after this long (s).
    static let REFUSED_RETRY = 0.75
    /// An overlay download outstanding this long is released and retried (ms).
    static let STALE_LEASE_MILLIS: Int64 = 20_000
    /// Download rank of DOC pages read only for map names: after every map tile.
    static let BACKGROUND_RANK = 150
    /// DOC walk pages read at once for map names.
    static let NAMING_ROUTES = 2
    /// Tile zooms read to follow tracks between two taps, finest first.
    static let FOLLOW_ZOOMS = [14, 13, 12]
    /// A tap this close (dp) to a hut's dot locks onto the hut.
    static let HUT_TAP_DP = 24.0
    /// The same on NZ Topo, where tracks are often beside the hut's small printed square.
    static let PRINTED_HUT_TAP_DP = 16.0
    /// What taps on NZ Topo need of the map's tiles: its tracks and huts.
    static let PRINTED_LAYERS: Set<String> = ["streets", "pois"]
    /// A dragged point slides along track this close to where the drag began.
    static let DRAG_SPLIT_METERS = 2000.0

    /// The first of [zooms] whose tiles over [points] widened by [margin] metres number
    /// at most [AREA_TILES], or nil.
    static func areaZoom(_ points: [Coordinate], _ margin: Double, _ zooms: [Int]) -> Int? {
        let lat = points.sumOf { $0.latitude } / Double(points.count)
        let dy = margin / 111_320.0, dx = dy / cos(lat * 0.017453292519943295)
        let lons = points.map { $0.longitude }, lats = points.map { $0.latitude }
        for z in zooms {
            let n = Double(1 << z)
            let x0 = jint(floor((lons.min()! - dx + 180) / 360 * n)), x1 = jint(floor((lons.max()! + dx + 180) / 360 * n))
            let y0 = jint(floor(CameraMath.mercatorY(lats.max()! + dy) * n)), y1 = jint(floor(CameraMath.mercatorY(lats.min()! - dy) * n))
            if (x1 - x0 + 1) * (y1 - y0 + 1) <= AREA_TILES { return z }
        }
        return nil
    }
    /// One tile's pieces of the foot track [name], clipped to the tile, and the
    /// neighbouring tiles the track continues into (a piece ending on an edge or corner).
    static func trackPieces(_ id: TileId, _ features: [VectorTile.Feature], _ name: String) -> ([[VectorTile.Point]], [TileId]) {
        let b = id.bounds, eps = (b[2] - b[0]) * 1e-6, n = 1 << id.z
        var parts: [[VectorTile.Point]] = [], next: [TileId] = [], seen = Set<TileId>()
        for f in features where f.layer == "streets" && f.properties["kind"] as? String == "track" {
            // The same name however written ("Mt Iron Track" on the map, "Mount Iron Track" at DOC).
            guard let own = f.properties["name"] as? String, own == name || DocWalks.sameName(own, name) else { continue }
            for path in f.paths { for part in BoundaryIndex.clip(path, b) where part.count >= 2 {
                parts.append(part)
                for end in [part.first!, part.last!] {
                    let dx = abs(end.x - b[0]) < eps ? -1 : abs(end.x - b[2]) < eps ? 1 : 0
                    let dy = abs(end.y - b[1]) < eps ? -1 : abs(end.y - b[3]) < eps ? 1 : 0
                    for (ox, oy) in [(dx, 0), (0, dy), (dx, dy)] where ox != 0 || oy != 0 {
                        let t = TileId(id.z, id.x + ox, id.y + oy)
                        if t.x >= 0 && t.x < n && t.y >= 0 && t.y < n && seen.insert(t).inserted { next.append(t) }
                    }
                }
            } }
        }
        return (parts, next)
    }
    /// Leases older than [limit] at [now], given their start times (ms).
    static func staleLeases<K: Hashable>(_ started: [K: Int64], _ now: Int64, _ limit: Int64 = STALE_LEASE_MILLIS) -> Set<K> {
        Set(started.filter { now - $0.value >= limit }.keys)
    }
    /// The trail's halo and line widths for a data zoom.
    static func taWidths(_ z: Int) -> (Float, Float) { z <= 5 ? (2.6, 1.3) : z <= 8 ? (3.2, 1.7) : z <= 11 ? (4, 2.2) : (4.8, 2.7) }
    /// Douglas–Peucker in Mercator units (ends kept).
    static func simplify(_ points: [VectorTile.Point], _ tolerance: Double) -> [VectorTile.Point] {
        if points.count < 3 { return points }
        var keep = [Bool](repeating: false, count: points.count); keep[0] = true; keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            if b - a < 2 { continue }
            let p = points[a], q = points[b], dx = q.x - p.x, dy = q.y - p.y, len = hypot(dx, dy)
            var best = -1, bd = tolerance
            for i in (a + 1)..<b {
                let r = points[i]
                let d = len == 0 ? hypot(r.x - p.x, r.y - p.y) : abs(dy * r.x - dx * r.y + q.x * p.y - q.y * p.x) / len
                if d > bd { bd = d; best = i }
            }
            if best >= 0 { keep[best] = true; stack.append((a, best)); stack.append((best, b)) }
        }
        var out: [VectorTile.Point] = []
        for (i, p) in points.enumerated() where keep[i] { out.append(p) }
        return out
    }
    /// A coordinate in Web Mercator world units (0..1).
    static func mercator(_ c: Coordinate) -> VectorTile.Point { VectorTile.Point((c.longitude + 180) / 360, CameraMath.mercatorY(c.latitude)) }
    /// Mercator world units back to longitude/latitude.
    static func lonLat(_ p: VectorTile.Point) -> Coordinate { Coordinate(p.x * 360 - 180, CameraMath.latitude(p.y)) }
    /// [id]'s ancestor at zoom [z] (or [id] itself when coarser).
    static func parent(_ id: TileId, _ z: Int) -> TileId { id.z >= z ? TileId(z, id.x >> (id.z - z), id.y >> (id.z - z)) : id }
}
