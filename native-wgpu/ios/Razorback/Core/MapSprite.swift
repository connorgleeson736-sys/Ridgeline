import Foundation

/// A picture's pixels for the map's label atlas: premultiplied RGBA, rows top first, at the
/// atlas's 2 px per point. Compared by identity (the atlas keeps one slot per picture).
final class MapSpriteImage: Hashable {
    let pixels: [UInt8]; let width: Int; let height: Int
    init(_ pixels: [UInt8], _ width: Int, _ height: Int) { self.pixels = pixels; self.width = width; self.height = height }
    static func == (a: MapSpriteImage, b: MapSpriteImage) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}

/// A picture fixed to a point on the map (a waypoint pin, a ruler point, A and B), drawn by
/// the renderer with the map's names so it moves exactly with the ground (MapSprites.kt):
/// [bottom], the picture's bottom centre on the point, else its centre. Hidden below [minZoom].
struct MapSprite {
    let point: Coordinate; let image: MapSpriteImage
    var bottom = false
    var minZoom = 0.0
}
