import UIKit
import Metal

/// A sublayer of the native sky. Its only clock and camera are SkySurface's.
/// The cached bed still serves as the still background behind the calendar.
@MainActor
final class WaterSurface {
    let layer = CAMetalLayer()
    private let gpu: WaterLight
    private var reflections: MTLTexture?

    init(_ gpu: WaterLight) {
        self.gpu = gpu
        layer.name = "sky.river"
        layer.device = gpu.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = true
        layer.framebufferOnly = true
        layer.presentsWithTransaction = true
    }

    func draw(_ f: SkyFrame, art: SkyArt) {
        guard f.home > 0, let bed = art.field.gpu?.texture else { layer.isHidden = true; return }
        let width = min(f.constrained ? 576 : 768, Int(ceil(2*f.width)))
        let height = Int(ceil(CGFloat(width)*f.height/f.width))
        layer.frame = CGRect(origin: .zero, size: f.size)
        layer.opacity = Float(f.home * (1 - f.lift * 0.86))
        let outputSize = CGSize(width: width, height: height)
        if layer.drawableSize != outputSize { layer.drawableSize = outputSize }
        let resolution = f.constrained ? 256 : 336
        if reflections?.width != resolution { reflections = gpu.intermediate(width: resolution, height: resolution * 13 / 6) }
        guard let reflections, let drawable = layer.nextDrawable() else { layer.isHidden = true; return }
        let centre = f.point(0.5, 0.5)
        let state = WaterLight.Scene(
            projection: SIMD4(Float(centre.x / f.width), Float(centre.y / f.height), Float(f.scale), Float(f.worldScroll)),
            light: SIMD4(Float(f.time) + 0.5, art.theme == .glass ? 1 : 0, 0, 0),
            window: SIMD4(Float(art.field.start + f.worldScroll), Float(1 / SkyArt.coverage),
                          Float(1 / art.field.length), Float(SkyIdentity.mix(art.seed) & 65535) / 512))
        guard let command = gpu.draw(state, bed: bed, light: reflections, into: drawable.texture) else {
            layer.isHidden = true
            return
        }
        layer.isHidden = false
        // Present in the same Core Animation transaction as the diary layers.
        command.commit()
        command.waitUntilScheduled()
        drawable.present()
    }
}
