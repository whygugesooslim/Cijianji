import Foundation
import QuartzCore
import Metal
import Synchronization

/// Compiled pipelines survive a change of theme. Atlases, command buffers
/// and textures still belong to the evictable sky. Retry a failed build.
final class SkyProgram<State: Sendable>: Sendable {
    private let saved = Mutex<(UInt64, State)?>(nil)

    func load(on device: MTLDevice, build: () throws -> State) rethrows -> State {
        try saved.withLock { current in
            if let (id, state) = current, id == device.registryID { return state }
            let state = try build()
            current = (device.registryID, state)
            return state
        }
    }
}

/// Both animated materials share one presentation policy. Weak references
/// observe queue pressure without keeping drawables or their textures alive.
@MainActor final class SkyMetal {
    let layer = CAMetalLayer()
    private weak var latest: MTLCommandBuffer?
    private weak var prior: MTLCommandBuffer?

    init(device: MTLDevice, name: String) {
        layer.name = name
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = true
        layer.framebufferOnly = true
        layer.presentsWithTransaction = true
    }

    var backedUp: Bool {
        guard let status = (layer.maximumDrawableCount > 2 ? prior : latest)?.status else { return false }
        return status != .completed && status != .error
    }

    func present(_ encode: (MTLTexture) -> MTLCommandBuffer?) -> Bool {
        guard SkyPlatform.canPresent,
              let drawable = layer.nextDrawable(), let command = encode(drawable.texture),
              SkyPlatform.canPresent else { return false }
        prior = latest
        latest = command
        command.commit()
        // The lights, lettering and hit targets belong to this same CA
        // transaction. Schedule before presenting, never wait for completion.
        command.waitUntilScheduled()
        guard command.status != .error else { return false }
        drawable.present()
        return true
    }
}

/// A sublayer of the native sky. Its only clock and camera are SkySurface's.
/// The cached bed still serves as the still background behind the calendar.
@MainActor
final class WaterSurface {
    private let presentation: SkyMetal
    var layer: CAMetalLayer { presentation.layer }
    var backedUp: Bool { presentation.backedUp }
    private let gpu: WaterLight
    private var reflections: MTLTexture?

    init(_ gpu: WaterLight) {
        self.gpu = gpu
        presentation = SkyMetal(device: gpu.device, name: "sky.river")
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
        let aspect = f.projection.expanded ? min(4, max(0.25, f.height / f.width)) : 13.0 / 6
        let w = f.projection.expanded ? Int((CGFloat(resolution) * sqrt((13.0 / 6) / aspect)).rounded()) : resolution
        let h = Int((CGFloat(w) * aspect).rounded())
        if reflections?.width != w || reflections?.height != h { reflections = gpu.intermediate(width: w, height: h) }
        guard let reflections else { layer.isHidden = true; return }
        let centre = f.worldPoint(0.5, 0.5)
        let state = WaterLight.Scene(
            projection: SIMD4(Float(centre.x / f.width), Float(centre.y / f.height), Float(f.scale), Float(f.worldScroll)),
            light: SIMD4(Float(f.time) + 0.5, art.theme == .glass ? 1 : 0, 0, 0),
            window: SIMD4(Float(art.field.start + f.worldScroll), Float(1 / SkyArt.coverage),
                          Float(1 / art.field.length), Float(SkyIdentity.mix(art.seed) & 65535) / 512),
            basis: f.projection.inverse)
        layer.isHidden = !presentation.present { gpu.draw(state, bed: bed, light: reflections, into: $0) }
    }
}
