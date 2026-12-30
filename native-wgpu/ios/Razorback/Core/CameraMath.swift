import Foundation

/// The map camera (TerrainView.kt's CameraPose): centre, zoom, bearing and pitch
/// (degrees), and the ground's height under the centre (metres).
struct CameraPose: Hashable {
    var longitude: Double = 170.14219572
    var latitude: Double = -43.5955671
    var zoom: Double = 11.9
    var bearing: Float = -24
    var pitch: Float = 58
    var elevation: Float = 3724
    /// Kotlin's data-class copy.
    func copy(longitude: Double? = nil, latitude: Double? = nil, zoom: Double? = nil, bearing: Float? = nil, pitch: Float? = nil, elevation: Float? = nil) -> CameraPose {
        CameraPose(longitude: longitude ?? self.longitude, latitude: latitude ?? self.latitude, zoom: zoom ?? self.zoom,
                   bearing: bearing ?? self.bearing, pitch: pitch ?? self.pitch, elevation: elevation ?? self.elevation)
    }
}

/// Camera-plane algebra matching the native perspective; no GPU/depth readback (CameraMath.kt).
enum CameraMath {
    private static let lock = NSLock()
    private static var shiftValue = 0.0
    /// How far the native centre of perspective is raised, as a fraction of the
    /// view's height (a sheet over the map: rl_view_shift).
    static var shift: Double {
        get { lock.lock(); defer { lock.unlock() }; return shiftValue }
        set { lock.lock(); shiftValue = newValue; lock.unlock() }
    }
    /// The screen point where the camera's centre appears (x, y in pixels).
    /// Nearer the middle than this (points), a tapped hut is there already.
    static let CENTRED = 12.0
    /// How far a place is from the middle of the map, in points on a level map.
    static func apart(_ pose: CameraPose, _ longitude: Double, _ latitude: Double) -> Double {
        let world = 512 * pow(2.0, pose.zoom)
        return hypot((longitude - pose.longitude) / 360 * world, (mercatorY(latitude) - mercatorY(pose.latitude)) * world)
    }
    static func centre(_ width: Int, _ height: Int) -> (Double, Double) { (Double(width) * 0.5, Double(height) * 0.5 * (1 - shift)) }
    static func offset(_ width: Int, _ height: Int, _ bearing: Float, _ pitch: Float, _ x: Double, _ y: Double, _ planeZ: Double = 0.0) -> (Double, Double)? {
        if width <= 0 || height <= 0 { return nil }
        let b = Double(bearing).radians, p = Double(pitch).radians, distance = Double(height) * 1.5
        let sx = (x - Double(width) * 0.5) / distance, sy = (Double(height) * 0.5 * (1 - shift) - y) / distance
        let denominator = cos(p) - sin(p) * sy
        if denominator <= 0.001 { return nil }
        let t = (cos(p) * distance - planeZ) / denominator
        if t <= 0 || planeZ >= cos(p) * distance * 0.9 { return nil }
        return (-sin(b) * sin(p) * distance + t * (sin(b) * sin(p) + cos(b) * sx + sin(b) * cos(p) * sy),
                -cos(b) * sin(p) * distance + t * (cos(b) * sin(p) - sin(b) * sx + cos(b) * cos(p) * sy))
    }
    struct Anchor: Equatable { let mx: Double; let my: Double; let elevation: Double }
    private static func world(_ pose: CameraPose, _ scale: Double) -> Double { 512 * pow(2.0, pose.zoom) * scale }
    static func pixelsPerMeter(_ pose: CameraPose, _ scale: Double) -> Double { world(pose, scale) / 40030228.88407185 / cos(pose.latitude.radians) }
    static func anchor(_ pose: CameraPose, _ width: Int, _ height: Int, _ scale: Double, _ x: Double, _ y: Double, _ elevation: Double? = nil) -> Anchor? {
        let elevation = elevation ?? Double(pose.elevation)
        guard let offset = offset(width, height, pose.bearing, pose.pitch, x, y, (elevation - Double(pose.elevation)) * pixelsPerMeter(pose, scale)) else { return nil }
        let world = world(pose, scale)
        return Anchor(mx: (pose.longitude + 180) / 360 + offset.0 / world, my: mercatorY(pose.latitude) - offset.1 / world, elevation: elevation)
    }
    /// Solve a fixed geographic terrain point under the current finger, including
    /// latitude-dependent altitude scale. Two iterations converge well below a pixel.
    static func anchored(_ pose: CameraPose, _ anchor: Anchor, _ width: Int, _ height: Int, _ scale: Double, _ x: Double, _ y: Double) -> CameraPose? {
        var result = pose
        for _ in 0..<4 {
            guard let offset = offset(width, height, pose.bearing, pose.pitch, x, y, (anchor.elevation - Double(pose.elevation)) * pixelsPerMeter(result, scale)) else { return nil }
            let world = world(pose, scale)
            result = pose.copy(longitude: ((anchor.mx - offset.0 / world) * 360 - 180).coerceIn(165.0, 180.0),
                               latitude: latitude(anchor.my + offset.1 / world).coerceIn(-49.0, -33.0))
        }
        return result
    }
    struct Eye: Equatable { let mx: Double; let my: Double; let altitude: Double }
    static func eye(_ pose: CameraPose, _ height: Int, _ scale: Double) -> Eye {
        let distance = Double(height) * 1.5, world = world(pose, scale)
        let b = Double(pose.bearing).radians, p = Double(pose.pitch).radians
        return Eye(mx: (pose.longitude + 180) / 360 - sin(b) * sin(p) * distance / world,
                   my: mercatorY(pose.latitude) + cos(b) * sin(p) * distance / world,
                   altitude: Double(pose.elevation) + cos(p) * distance / pixelsPerMeter(pose, scale))
    }
    /// MapLibre transform_helper.recalculateZoomAndCenter: move the pivot along
    /// the view ray and change zoom, retaining eye position and pitch.
    static func recenter(_ pose: CameraPose, _ height: Int, _ scale: Double, _ elevation: Double) -> CameraPose? {
        if height <= 0 || !elevation.isFinite || abs(elevation - Double(pose.elevation)) < 0.001 { return nil }
        let eye = eye(pose, height, scale), p = Double(pose.pitch).radians
        if elevation >= eye.altitude || cos(p) <= 0.01 { return nil }
        let distance = (eye.altitude - elevation) / cos(p)
        let b = Double(pose.bearing).radians
        var meters = 40030228.88407185 * cos(pose.latitude.radians)
        var previousStep = Double.infinity
        var d = distance / meters, mx = eye.mx + sin(b) * sin(p) * d, my = eye.my - cos(b) * sin(p) * d
        for _ in 0..<8 {
            let next = 40030228.88407185 * cos(latitude(my).radians), step = abs(next - meters)
            if step <= 1e-12 * meters || step >= previousStep { break }
            previousStep = step; meters = next; d = distance / meters
            mx = eye.mx + sin(b) * sin(p) * d; my = eye.my - cos(b) * sin(p) * d
        }
        let z = log2(Double(height) * 1.5 / (512 * d * scale))
        // A nearer crest must not push an already-close view backwards at max zoom.
        if !(4.0...19.0).contains(z) || !(165.0...180.0).contains(mx * 360 - 180) || !(-49.0...(-33.0)).contains(latitude(my)) { return nil }
        return pose.copy(longitude: mx * 360 - 180, latitude: latitude(my), zoom: z, elevation: Float(elevation))
    }
    /// Outside a held gesture, raise a buried eye by pitch/zoom, keeping the
    /// terrain pivot fixed instead of moving the whole scene vertically.
    /// [pose] on the [ground] now loaded under its centre, if that is still the place ([longitude],
    /// [latitude]) the map was sent to; nil once it is anywhere else.
    static func settled(_ pose: CameraPose, _ longitude: Double, _ latitude: Double, _ ground: Float) -> CameraPose? {
        if !ground.isFinite || abs(pose.longitude - longitude) > 1e-9 || abs(pose.latitude - latitude) > 1e-9 { return nil }
        return abs(ground - pose.elevation) < 0.01 ? pose : pose.copy(elevation: ground)
    }
    static func clearTerrain(_ pose: CameraPose, _ height: Int, _ scale: Double, _ lift: Double) -> CameraPose {
        if !lift.isFinite || lift <= 0.01 { return pose }
        let distance = Double(height) * 1.5 / pixelsPerMeter(pose, scale)
        let p = Double(pose.pitch).radians, horizontal = distance * sin(p), vertical = distance * cos(p) + lift
        let newDistance = hypot(horizontal, vertical)
        return pose.copy(zoom: (pose.zoom + log2(distance / newDistance)).coerceIn(4.0, 19.0), pitch: Float(atan2(horizontal, vertical).degrees))
    }
    static func mercatorY(_ latitude: Double) -> Double { (1 - asinh(tan(latitude.radians)) / .pi) / 2 }
    static func latitude(_ y: Double) -> Double { atan(sinh(.pi * (1 - 2 * y))).degrees }
}
