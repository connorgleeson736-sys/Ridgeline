import QuartzCore
import UIKit

/// The 3D map (TerrainView.kt): a CAMetalLayer the Rust renderer draws to, one frame
/// per screen refresh while anything moves.
final class TerrainView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var handle: Int64 = 0
    private var link: CADisplayLink?
    private var revision: Int64 = 0
    /// The camera: longitude, latitude, zoom, bearing, pitch, and the ground's height under it.
    var longitude = 170.14, latitude = -43.60, zoom = 11.0
    var bearing: Float = 0, pitch: Float = 60, elevation: Float = 1500

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.contentsScale = UIScreen.main.scale
        metalLayer.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var pixelSize: (Int32, Int32) {
        let s = metalLayer.contentsScale
        return (Int32(max(1, (bounds.width * s).rounded())), Int32(max(1, (bounds.height * s).rounded())))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let (w, h) = pixelSize
        metalLayer.drawableSize = CGSize(width: CGFloat(w), height: CGFloat(h))
        if handle == 0 && w > 1 && h > 1 {
            NSLog("Razorback: creating the renderer (%d x %d)", w, h)
            handle = rl_create(Unmanaged.passUnretained(metalLayer).toOpaque(), w, h)
            NSLog("Razorback: renderer %lld", handle)
            if handle != 0 { start() } else { NSLog("Razorback: the renderer could not start") }
        }
    }
    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    @objc private func frame(_ link: CADisplayLink) {
        guard handle != 0 else { return }
        let (w, h) = pixelSize
        guard rl_acquire(handle, w, h) > 0 else { return }
        revision += 1
        if revision == 1 || revision % 300 == 0 { NSLog("Razorback: frame %lld", revision) }
        _ = rl_render(handle, w, h, longitude, latitude, zoom + log2(Double(metalLayer.contentsScale)), zoom, bearing, pitch, elevation, revision, 0, 0)
    }
    deinit {
        link?.invalidate()
        if handle != 0 { rl_destroy(handle) }
    }
}
