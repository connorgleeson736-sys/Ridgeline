import Foundation

/// The default sky: the clear-sky gradient (zero alpha selects it in the renderer),
/// deep blue overhead to pale haze at the horizon.
let CLEAR_SKY: Int32 = 0x0078b5fe
/// The night sky for dark mode: the renderer's night gradient (#0d1a26 overhead, as the website).
let NIGHT_SKY: Int32 = 0x000d1a26

/// Immutable render/layer policy; readers never query preferences in frame loops
/// (MapSettings.kt). Stored in the same keys as the Android app's preferences.
final class MapSettings {
    /// SATELLITE (Esri's World Imagery as the whole map) is no longer offered: a saved
    /// choice of it opens as LINZ aerial, whose gaps Esri still fills. Kept for saved regions.
    enum Base: String { case LINZ, SATELLITE, TOPO }
    struct State: Hashable {
        var base: Base = .LINZ
        var natural = true, names = true, peaks = true, roads = true, tracks = true, huts = true, contours = false
        /// Lines and labels where one imagery source meets another (off unless asked for).
        var borders = false, hillshade = false
        var relief: Float = 1
        var sky: Int32 = CLEAR_SKY
        var threeD = true
        var lastPhoto: Base = .LINZ
        /// DOC hunting permit areas (served live by DOC).
        var hunting = false
        /// Te Araroa: the trail, its food stops, shops and places to stay (bundled).
        var teAraroa = false
        /// The map zoom where NZ Topo changes from Topo250 to Topo50 (NaN: LINZ's own; TopoLayers).
        var topoSwitch: Float = .nan
        /// The user's own waypoints as pins on the map.
        var waypoints = true
        /// The opened track or route, and its graph, coloured by how steep it is (Steepness).
        var gradient = false

        func needsElevation() -> Bool { threeD || hillshade && base != .TOPO }
        func overlays() -> Bool { base != .TOPO && (names || peaks || roads || tracks || huts || contours) }
        func enabled(_ group: String) -> Bool {
            switch group { case "names": return names; case "peaks": return peaks; case "roads": return roads; case "tracks": return tracks
            case "huts": return huts; case "contours": return contours; default: return false }
        }
        /// As Kotlin's data-class equality: NaN equals NaN (Float.compare).
        static func == (a: State, b: State) -> Bool {
            func same(_ x: Float, _ y: Float) -> Bool { x == y || (x.isNaN && y.isNaN) }
            return a.base == b.base && a.natural == b.natural && a.names == b.names && a.peaks == b.peaks && a.roads == b.roads && a.tracks == b.tracks
                && a.huts == b.huts && a.contours == b.contours && a.borders == b.borders && a.hillshade == b.hillshade && same(a.relief, b.relief)
                && a.sky == b.sky && a.threeD == b.threeD && a.lastPhoto == b.lastPhoto && a.hunting == b.hunting && a.teAraroa == b.teAraroa
                && same(a.topoSwitch, b.topoSwitch) && a.waypoints == b.waypoints && a.gradient == b.gradient
        }
        /// Consistent with [==] (NaN hashes as NaN).
        func hash(into h: inout Hasher) {
            func f(_ x: Float) -> UInt32 { x.isNaN ? Float.nan.bitPattern : (x == 0 ? 0 : x.bitPattern) }
            h.combine(base); h.combine(natural); h.combine(names); h.combine(peaks); h.combine(roads); h.combine(tracks); h.combine(huts); h.combine(contours)
            h.combine(borders); h.combine(hillshade); h.combine(f(relief)); h.combine(sky); h.combine(threeD); h.combine(lastPhoto); h.combine(hunting); h.combine(teAraroa); h.combine(f(topoSwitch)); h.combine(waypoints); h.combine(gradient)
        }
    }
    private let prefs: UserDefaults
    private let lock = NSLock()
    private var stateValue: State
    private(set) var state: State {
        get { lock.lock(); defer { lock.unlock() }; return stateValue }
        set { lock.lock(); stateValue = newValue; lock.unlock() }
    }
    /// On by default: nearby terrain shows from its own elevation while the
    /// neighbouring rim elevation is still downloading. Users can turn it off.
    private(set) var progressiveTerrain: Bool
    var onChange: (State, State) -> Void = { _, _ in }

    init(defaults: UserDefaults? = UserDefaults(suiteName: "map-layers")) {
        let prefs = defaults ?? .standard
        self.prefs = prefs
        func bool(_ k: String, _ d: Bool) -> Bool { prefs.object(forKey: k) == nil ? d : prefs.bool(forKey: k) }
        func float(_ k: String, _ d: Float) -> Float { (prefs.object(forKey: k) as? NSNumber)?.floatValue ?? d }
        func base(_ k: String) -> Base { let b = Base(rawValue: prefs.string(forKey: k) ?? "LINZ") ?? .LINZ; return b == .SATELLITE ? .LINZ : b }
        let topo = float("topoSwitch", .nan)
        let relief = float("relief", 1)
        let storedSky = (prefs.object(forKey: "sky") as? NSNumber)?.int32Value ?? CLEAR_SKY
        var s = State(
            base: base("base"), natural: bool("natural", true), names: bool("names", true), peaks: bool("peaks", true), roads: bool("roads", true),
            tracks: bool("tracks", true), huts: bool("huts", true), contours: bool("contours", false), borders: bool("imageryBorders", false),
            hillshade: bool("hillshade", false), relief: relief.isFinite ? relief.coerceIn(1, 2) : 1,
            sky: storedSky == Int32(bitPattern: 0xffbdcbd0) && !bool("clearSkyDefault", false) ? CLEAR_SKY : storedSky,
            lastPhoto: base("lastPhoto") == .TOPO ? .LINZ : base("lastPhoto"),
            hunting: bool("hunting", false), teAraroa: bool("teAraroa", false),
            topoSwitch: topo.isFinite ? topo.coerceIn(TopoLayers.MIN_SWITCH, TopoLayers.MAX_SWITCH) : .nan,
            waypoints: bool("waypoints", true), gradient: bool("gradient", false))
        s.threeD = s.base != .TOPO
        // Natural colour, no soft shading and the clear sky (night in dark mode: TerrainView)
        // are fixed; peak names follow the place names switch.
        s.natural = true; s.hillshade = false; s.sky = CLEAR_SKY; s.peaks = s.names
        stateValue = s
        progressiveTerrain = true
    }
    func progressiveTerrain(_ enabled: Bool) { progressiveTerrain = enabled; prefs.set(enabled, forKey: "progressiveTerrain") }
    /// The offline Region page is open: the map lies flat under its frame, whatever the base map.
    private(set) var flat = false
    func flat(_ on: Bool) { if flat != on { flat = on; change { $0 } } }
    /// The aerial map has its terrain (3D) and NZ Topo is flat: there is no switch between them.
    func change(_ update: (State) -> State) {
        let before = state
        var after = update(before)
        after.peaks = after.names
        if after.base == .SATELLITE { after.base = .LINZ }
        after.threeD = !flat && after.base != .TOPO
        after.lastPhoto = after.base != .TOPO ? after.base : before.lastPhoto
        if after == before { return }
        state = after
        prefs.set(true, forKey: "clearSkyDefault")
        prefs.set(after.base.rawValue, forKey: "base")
        for (k, v) in [("natural", after.natural), ("names", after.names), ("peaks", after.peaks), ("roads", after.roads), ("tracks", after.tracks),
                       ("huts", after.huts), ("contours", after.contours), ("hunting", after.hunting), ("teAraroa", after.teAraroa),
                       ("imageryBorders", after.borders), ("hillshade", after.hillshade),
                       ("waypoints", after.waypoints), ("gradient", after.gradient)] { prefs.set(v, forKey: k) }
        prefs.removeObject(forKey: "threeD"); prefs.removeObject(forKey: "slope"); prefs.removeObject(forKey: "avalanche")
        prefs.set(after.topoSwitch, forKey: "topoSwitch")
        prefs.set(after.relief, forKey: "relief")
        prefs.set(Int(after.sky), forKey: "sky")
        prefs.set(after.lastPhoto.rawValue, forKey: "lastPhoto")
        onChange(before, after)
    }
}
