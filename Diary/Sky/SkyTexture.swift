import Metal
import SwiftUI
import Synchronization

// Core Animation can retain a CGImage for several display cycles. Reuse
// storage only after the provider releases it, never on a frame counter.
final class DustBuffers: Sendable {
    private final class Canvas: @unchecked Sendable {
        let pixels: UnsafeMutableRawPointer
        let capacity: Int
        init?(_ count: Int) {
            guard let pixels = calloc(1, count) else { return nil }
            self.pixels = pixels
            capacity = count
        }
        deinit { free(pixels) }
    }

    private let spare = Mutex<Canvas?>(nil)
    #if DEBUG
    private let reuseCount = Mutex(0)
    var reused: Int { reuseCount.withLock { $0 } }
    #endif

    func paint(_ count: Int, _ draw: (UnsafeMutablePointer<UInt8>) -> Void) -> NSData? {
        let cached = spare.withLock { slot in
            defer { slot = nil }
            return slot
        }
        let canvas: Canvas
        if let cached, cached.capacity == count {
            canvas = cached
            memset(canvas.pixels, 0, count)
            #if DEBUG
            reuseCount.withLock { $0 += 1 }
            #endif
        } else {
            guard let fresh = Canvas(count) else { return nil }
            canvas = fresh
        }
        draw(canvas.pixels.bindMemory(to: UInt8.self, capacity: count))
        return NSData(bytesNoCopy: canvas.pixels, length: count) { [weak self, canvas] _, _ in
            self?.spare.withLock { slot in if slot == nil { slot = canvas } }
        }
    }
}

/// One sRGB surface backs both the layer and its CPU sampler.
struct SkyTexture: Sendable {
    let image: CGImage
    private let pixels: Data
    private let span: Int
    private let aspect: CGFloat
    let firstRow: Int
    let daylight: Daylight?
    let gpu: DaylightBuffer?
    var cost: Int { (gpu?.cost ?? pixels.count) + (daylight?.cost ?? 0) }

    init?(width: Int, height: Int, span: Int? = nil, firstRow: Int = 0, aspect: CGFloat = SkyCanvas.aspect,
          daylight: Daylight? = nil, gpu: DaylightBuffer? = nil, dust: DustBuffers? = nil,
          paint: (UnsafeMutablePointer<UInt8>) -> Void) {
        self.span = span ?? width
        self.aspect = aspect
        self.firstRow = firstRow
        self.daylight = daylight
        self.gpu = gpu
        // The provider owns the painted storage, including short-lived dust frames.
        let count = width * height * 4
        let bytes: NSData
        if let gpu {
            let storage = gpu.buffer.contents()
            paint(storage.bindMemory(to: UInt8.self, capacity: count))
            bytes = NSData(bytesNoCopy: storage, length: count) { _, _ in withExtendedLifetime(gpu) {} }
        } else if let dust {
            guard let buffer = dust.paint(count, paint) else { return nil }
            bytes = buffer
        } else {
            guard let storage = calloc(1, count) else { return nil }
            paint(storage.bindMemory(to: UInt8.self, capacity: count))
            bytes = NSData(bytesNoCopy: storage, length: count, freeWhenDone: true)
        }
        // In the landscape cloud strip the fourth byte describes the fold.
        // Keep it for Metal and CPU tracing. The visible painting is opaque.
        let alpha: CGImageAlphaInfo = daylight?.hasCloudEdges == true ? .noneSkipLast : .premultipliedLast
        guard let provider = CGDataProvider(data: bytes),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let result = CGImage(width: width, height: height,
                                   bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                   space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        pixels = Data(referencing: bytes)
        image = result
    }

    var density: CGFloat { CGFloat(span) * aspect }
    var start: CGFloat { CGFloat(firstRow) / density }
    var length: CGFloat { CGFloat(image.height) / density }
    var center: CGFloat { 0.5 - start - length * 0.5 }

    // A pullback can expose 8.83% beyond each edge. Keep the light sampler
    // inside real cloud texture as well, even if a flick outruns a paint.
    func bounded(_ position: CGFloat) -> CGFloat {
        return min(-start - 0.115, max(1.115 - start - length, position))
    }

    static func window(_ theme: SkyTheme, seed: UInt64, at position: CGFloat, replacing old: SkyTexture?,
                       progress: Progress?, largeScreen: Bool = false) -> SkyTexture? {
        #if targetEnvironment(simulator)
        let daytime = theme.isRiver ? 440 : 480
        #else
        let daytime = 480
        #endif
        let span: Int
        if largeScreen {
            // Spend the pixels on the visible width, instead of decoding a
            // phone-length strip and turning it sideways in a landscape window.
            span = switch theme {
            case .whiteNebula: 1680
            case .mist, .glass: 900
            case .cloudDream: 1050
            case .fragments: 1152
            case .galaxy: 1440
            case .nebula: 1320
            }
        } else {
            span = theme.isDaylight ? daytime : theme == .fragments ? 630 : 680
        }
        let aspect = largeScreen ? SkyCanvas.wideAspect : SkyCanvas.aspect
        let old = old?.span == span && old?.aspect == aspect ? old : nil
        let width = SkyCanvas.width(for: span)
        let density = CGFloat(span) * aspect
        let height = Int((2 * density).rounded())
        let top = Int((density * (0.5 - position) - CGFloat(height) / 2).rounded())
        let daylight: Daylight?
        if theme.isDaylight {
            guard let source = old?.daylight ?? Daylight(theme, seed: seed, largeScreen: largeScreen) else { return nil }
            daylight = source
        } else { daylight = nil }
        if let old, old.firstRow == top { return old }
        let gpu = theme.isRiver || theme == .cloudDream ? DaylightBuffer(width, height) : nil
        var success = true
        let window = SkyTexture(width: width, height: height, span: span, firstRow: top, aspect: aspect,
                                daylight: daylight, gpu: gpu) { raw in
            func paint(_ begin: Int, _ end: Int) {
                guard success, end > begin else { return }
                let start = raw.advanced(by: (begin - top) * width * 4)
                if let daylight {
                    success = daylight.paint(start, rows: begin..<end, width: width, density: density,
                                             aspect: aspect, progress: progress)
                    return
                }
                success = sky_paint_strip(start, Int32(width), Int32(end - begin), Int32(span),
                                          theme.plate, seed, Int64(begin), largeScreen ? 1 : 0) {
                    progress?.isCancelled == true ? 1 : 0
                } != 0
            }
            let end = top + height
            guard let old, old.span == span, abs(top - old.firstRow) < height else {
                paint(top, end)
                return
            }
            let lo = max(top, old.firstRow), hi = min(end, old.firstRow + height)
            let rowBytes = width * 4
            old.pixels.withUnsafeBytes { data in
                raw.advanced(by: (lo - top) * rowBytes).update(
                    from: data.bindMemory(to: UInt8.self).baseAddress!.advanced(by: (lo - old.firstRow) * rowBytes),
                    count: (hi - lo) * rowBytes)
            }
            paint(top, lo)
            paint(hi, end)
        }
        guard success, progress?.isCancelled != true, !Task.isCancelled else { return nil }
        gpu?.finish()
        return window
    }

    func landing(_ preferred: CGPoint, theme: SkyTheme, freedom: ClosedRange<CGFloat>) -> CGPoint {
        guard theme != .fragments, theme != .cloudDream else { return preferred }
        let row = Int((preferred.y * density).rounded()) - firstRow
        // The two site samplers measure vertical freedom in portrait units.
        let units = aspect / SkyCanvas.aspect
        let low = Float(freedom.lowerBound * units), high = Float(freedom.upperBound * units)
        if theme.isDaylight {
            guard row >= 80 && row < image.height - 80 else { return preferred }
            let site = pixels.withUnsafeBytes { raw in
                sky_sunlit_site(raw.bindMemory(to: UInt8.self).baseAddress, Int32(image.width), Int32(image.height),
                                Int32(span), Int32(row), Float(preferred.x),
                                low, high, theme == .whiteNebula ? 1 : 0)
            }
            return CGPoint(x: CGFloat(site.x), y: preferred.y + CGFloat(site.offset) / units)
        }
        let match = pixels.withUnsafeBytes { data in
            sky_landing(data.bindMemory(to: UInt8.self).baseAddress, Int32(image.width), Int32(image.height),
                        Int32(span), theme.plate, Int32(clamping: row), Float(preferred.x),
                        low, high)
        }
        return CGPoint(x: CGFloat(match.x), y: preferred.y + CGFloat(match.offset) / units)
    }

    /// Only visible days need a rim. Use their actual silhouette and cloud ridges.
    static func rim(_ image: CGImage, stamp: SkyRim) -> CGImage? {
        guard let bytes = image.dataProvider?.data else { return nil }
        let side = min(176, image.width)
        return SkyTexture(width: side, height: side) {
            sky_paint_rim($0, Int32(side), CFDataGetBytePtr(bytes), Int32(image.width), stamp)
        }?.image
    }

    // Bake scattered light from the same alpha as the day. Only the shadows
    // fall into the bitmap. The source stays one tile to the left, off-screen.
    static func afterglow(_ image: CGImage, warm: Bool, sunlight: Bool = false) -> CGImage? {
        let side = 126
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let gold = sunlight ? CGColor(red: 1, green: 0.974, blue: 0.858, alpha: 0.96)
                            : CGColor(red: 1, green: 0.82, blue: 0.57, alpha: 0.94)
        let pearl = sunlight ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.96)
                             : CGColor(red: 0.72, green: 0.86, blue: 1, alpha: 0.96)
        let tile = CGRect(x: 0, y: 0, width: side, height: side)
        let source = tile.insetBy(dx: tile.width / 6, dy: tile.height / 6)
        context.saveGState()
        for (blur, color) in [(23.0, warm ? gold : pearl), (9.0, warm ? pearl : gold)] {
            context.setShadow(offset: CGSize(width: tile.width, height: 0), blur: blur, color: color)
            context.draw(image, in: source.offsetBy(dx: -tile.width, dy: 0))
        }
        // Retain the original ridges and polished facets under the light.
        context.restoreGState()
        context.setBlendMode(.destinationOut)
        context.setAlpha(0.85)
        context.draw(image, in: source)
        return context.makeImage()
    }

    func glowMask(position: CGPoint, angle: CGFloat, seed: Int) -> CGImage? {
        let side = aspect == SkyCanvas.wideAspect ? 512 : 208
        let v = position.y * density - CGFloat(firstRow)
        return SkyTexture(width: side, height: side) { raw in
            pixels.withUnsafeBytes { buffer in
                sky_paint_trace(raw, Int32(side), buffer.bindMemory(to: UInt8.self).baseAddress,
                                Int32(image.width), Int32(image.height), Int32(span), Float(position.x), Float(v),
                                Float(angle), UInt32(truncatingIfNeeded: seed), daylight?.hasCloudEdges == true ? 1 : 0)
            }
        }?.image
    }
}

private extension SkyTheme {
    var plate: SkyPlate {
        switch self {
        case .nebula: SkyNebula
        case .galaxy: SkyGalaxy
        case .fragments: SkyFragments
        case .glass, .mist, .whiteNebula, .cloudDream: preconditionFailure("Daylight uses its own sampler")
        }
    }
}

final class SkyArt: Sendable {
    static let coverage = SkyCanvas.coverage
    // The three buttons share this soft background.
    static let halo = SkyTexture(width: 216, height: 216) {
        sky_paint_stamp($0, 216, SkyHalo, 0)
    }?.image
    let theme: SkyTheme
    let seed: UInt64
    let field: SkyTexture
    let largeScreen: Bool
    let twilight: CloudLight?
    let water: WaterLight?
    let sunlit: [CGImage]
    let emblems: SkyEmblems
    let stars: [CGImage]
    let chips: [CGImage]
    let marks: [String: CGImage]
    let themeCost: Int
    let sharedCost: Int

    func landing(_ index: Int, in timeline: SkyTimeline) -> CGPoint {
        field.landing(timeline.suggested(index, theme: theme), theme: theme, freedom: timeline.freedom(index))
    }

    init?(theme: SkyTheme, seed: UInt64 = SkyIdentity.local, at position: CGFloat = 0,
          progress: Progress? = nil, sharing source: SkyArt? = nil, largeScreen: Bool = false) {
        let sharedRiver = theme.isRiver && source?.theme.isRiver == true
        let sameMaterial = source?.largeScreen == largeScreen
        let prior = source?.seed == seed && sameMaterial && (source?.theme == theme || sharedRiver) ? source : nil
        guard !Task.isCancelled, progress?.isCancelled != true,
              let field = SkyTexture.window(theme, seed: seed, at: position,
                                            replacing: prior?.field, progress: progress, largeScreen: largeScreen),
              !Task.isCancelled, progress?.isCancelled != true else { return nil }
        self.seed = seed
        self.theme = theme
        self.field = field
        self.largeScreen = largeScreen
        twilight = theme == .cloudDream && field.gpu != nil
            ? (prior?.twilight ?? CloudLight(largeScreen: largeScreen)) : nil
        water = theme.isRiver && field.gpu != nil ? (prior?.water ?? (try? WaterLight(largeScreen: largeScreen))) : nil

        func stamps(_ stamp: SkyStamp, count: Int, side: Int) -> [CGImage] {
            (0..<count).compactMap { i in
                guard !Task.isCancelled else { return nil }
                return SkyTexture(width: side, height: side) { raw in
                    let slot = stamp == SkyNacre ? UInt32(truncatingIfNeeded: SkyIdentity.mix(seed &+ UInt64(i))) : UInt32(i)
                    sky_paint_stamp(raw, Int32(side), stamp, slot)
                }?.image
            }
        }
        guard let calendar = (prior?.theme == theme ? prior?.emblems : nil)
            ?? SkyEmblems(theme: theme, seed: seed, progress: progress) else { return nil }
        emblems = calendar
        let shared = source?.theme.lettering == theme.lettering ? source : nil
        stars = shared?.stars ?? stamps(SkyStar, count: 2, side: 176)
        if let prior { chips = prior.chips }
        else if theme.isRiver { chips = Daylight.tiles("Pearls.png", rows: 3) }
        else if theme == .whiteNebula { chips = stamps(SkyDayStar, count: 6, side: 256) }
        else { chips = stamps(SkyNacre, count: theme == .fragments ? 9 : 0, side: 300) }
        guard stars.count == 2,
              theme != .whiteNebula || chips.count == 6,
              (!theme.isRiver && theme != .fragments) || chips.count == 9 else { return nil }
        marks = shared?.marks ?? SkyCalendarInk.tiles(theme.lettering)
        guard !Task.isCancelled, progress?.isCancelled != true else { return nil }
        sunlit = theme.isRiver ? (prior?.sunlit ?? WaterLight.sunlit(chips)) : []
        let gpuCost = (twilight?.cost ?? 0) + (water?.cost ?? 0)
        themeCost = field.cost + emblems.cost + gpuCost + (chips + sunlit).reduce(0) { $0 + $1.bytesPerRow * $1.height }
        sharedCost = shared?.sharedCost ?? (stars + marks.values).reduce(0) { $0 + $1.bytesPerRow * $1.height }
    }
}

/// Only the selected sky is rendered. The home and reading page share the result.
@MainActor
enum SkyCache {
    private static weak var visible: SkyArt?
    private static var recent: [SkyArt] = []
    @MainActor private final class Paint {
        let theme: SkyTheme
        let position: CGFloat
        let progress: Progress
        let task: Task<SkyArt?, Never>
        var ahead: Bool
        var clients = Set<UUID>()

        init(theme: SkyTheme, position: CGFloat, sharing source: SkyArt?, ahead: Bool) {
            self.theme = theme
            self.position = position
            self.ahead = ahead
            let progress = Progress(totalUnitCount: 1)
            self.progress = progress
            let large = SkyPlatform.largeScreen
            task = Task.detached(priority: ahead ? .utility : .userInitiated) {
                SkyArt(theme: theme, at: position, progress: progress, sharing: source, largeScreen: large)
            }
        }
    }
    // A backdrop and its window may join the same work. Two windows looking
    // at different years must both receive their first complete frame.
    private static var loading: [Paint] = []
    static let initialCamera = (scroll: CGFloat.zero, scale: CGFloat(1), pivot: UnitPoint.center, offset: CGPoint.zero)
    static var camera = initialCamera

    static func ready(_ theme: SkyTheme, at position: CGFloat? = nil) -> SkyArt? {
        let candidate = visible?.theme == theme ? visible : recent.first { $0.theme == theme }
        if let position, candidate?.field.bounded(position) != position { return nil }
        return candidate
    }

    static func trim(background: Bool) {
        recent.removeAll()
        // The current sky may be the one being left. A selected scene or
        // distant destination is still needed to complete the handoff.
        cancelPaint { background || $0.ahead }
    }

    private static func cancelPaint(where shouldCancel: (Paint) -> Bool) {
        loading.removeAll { paint in
            guard shouldCancel(paint) else { return false }
            paint.progress.cancel()
            paint.task.cancel()
            return true
        }
    }

    private static func withdraw(_ client: UUID, from paint: Paint) {
        guard paint.clients.remove(client) != nil, paint.clients.isEmpty else { return }
        cancelPaint { $0 === paint }
    }

    static func load(_ theme: SkyTheme, at position: CGFloat = 0, advance: Bool = false,
                     sharing current: SkyArt? = nil) async -> SkyArt? {
        guard !Task.isCancelled else { return nil }
        if !advance, let match = ready(theme, at: position) { return match }
        let source = current ?? ready(theme) ?? visible ?? recent.first
        let ahead = advance && source?.theme == theme && source?.field.bounded(position) == position
        let paint: Paint
        if let pending = loading.first(where: { $0.theme == theme && abs($0.position - position) < 0.08 }) {
            if !ahead { pending.ahead = false }
            paint = pending
        } else {
            if !SkyPlatform.largeScreen {
                // Keep only one render in flight on a phone.
                if ahead, loading.contains(where: { !$0.ahead }) { return nil }
                cancelPaint { _ in true }
            }
            recent.removeAll { $0 !== source }
            paint = Paint(theme: theme, position: position, sharing: source, ahead: ahead)
            loading.append(paint)
        }
        // The first caller and every joiner have equal lifetimes. Closing
        // the reading backdrop cannot cancel the home already using its work.
        let client = UUID()
        paint.clients.insert(client)
        let texture = await withTaskCancellationHandler {
            await paint.task.value
        } onCancel: {
            Task { @MainActor in withdraw(client, from: paint) }
        }
        guard !Task.isCancelled, !paint.progress.isCancelled else {
            withdraw(client, from: paint)
            return nil
        }
        loading.removeAll { $0 === paint }
        if !advance, let texture { keep(texture) }
        return texture
    }

    static func keep(_ texture: SkyArt) {
        cancelPaint { $0.theme != texture.theme && ($0.ahead || !SkyPlatform.largeScreen) }
        visible = texture
        // Charge shared type and glints once. Count any shared riverbed conservatively.
        recent.removeAll { $0.theme == texture.theme || $0.stars.first !== texture.stars.first }
        recent.insert(texture, at: 0)
        while recent.count > 1 && (recent.count > 2 || recent.reduce(texture.sharedCost, { $0 + $1.themeCost }) > 26 * 1024 * 1024) {
            recent.removeLast()
        }
    }
}

// Keep one quiet reading surface across a spread. Its centre softens the
// field beneath the type, while the margins retain the sky's orientation.
struct PaperVeil: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if solid {
            WritingInk.paper
        } else {
            GeometryReader { proxy in
                let side = max(proxy.size.width, proxy.size.height)
                let light = scheme == .light
                let weight = contrast == .increased ? 0.17 : 0
                RadialGradient(colors: [
                    WritingInk.paper.opacity((light ? 0.65 : 0.81) + weight),
                    WritingInk.paper.opacity((light ? 0.55 : 0.74) + weight),
                    WritingInk.paper.opacity((light ? 0.36 : 0.62) + weight)
                ], center: .center, startRadius: side * 0.11, endRadius: side * 0.59)
            }
        }
    }
}

struct SkyBackdrop: View {
    let theme: SkyTheme
    @State private var art: SkyArt?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var camera = SkyCache.camera

    init(theme: SkyTheme, layout: SkyLayout) {
        self.theme = theme
        if SkyPlatform.largeScreen {
            _camera = State(initialValue: layout.camera)
            if let scene = layout.scene, scene.theme == theme { _art = State(initialValue: scene) }
        }
    }

    // Prismatic ripples and distant stars are finer than cloud banks.
    private var diffusion: CGFloat {
        switch theme {
        case .fragments: 1.5
        case .glass: 3.5
        default: 8
        }
    }

    var body: some View {
        ZStack {
            WritingInk.paper
            if SkyPlatform.largeScreen && !solid {
                texture.blur(radius: diffusion, opaque: true)
                PaperVeil()
            } else if !solid {
                texture
                    .blur(radius: diffusion, opaque: true)
                    .saturation(1.16)
                    .opacity(theme.isDaylight || theme == .fragments ? 0.46 : 0.36)
                LinearGradient(colors: [0.08, 0.46, 0.28].map { WritingInk.paper.opacity($0) },
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var texture: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .top) {
                WritingInk.paper
                // Keep the current full-size texture across a system colour
                // change. Let the new paper and ink take effect immediately.
                if let source = SkyCache.ready(theme, at: camera.scroll) ?? art ?? SkyCache.ready(theme) {
                    let texture = source.field
                    let projection = SkyProjection(size, expanded: SkyPlatform.largeScreen)
                    let height = projection.canvas.height * texture.length
                    let delta = projection.vector(x: -camera.offset.x, y: texture.start + texture.bounded(camera.scroll) + texture.length / 2 - 0.5 - camera.offset.y)
                    Image(decorative: texture.image, scale: 1)
                        .resizable()
                        .frame(width: projection.canvas.width * SkyArt.coverage, height: height)
                        .offset(x: delta.x, y: (size.height - height) * 0.5 + delta.y)
                        .opacity(source.theme.isDaylight == theme.isDaylight ? 1 : 0.5)
                        .id(source.theme)
                        .zIndex(1)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped()
            .scaleEffect(max(1.11, camera.scale), anchor: camera.scale > 1.11 ? camera.pivot : .center)
        }
        .task(id: phase == .background ? nil : theme) {
            guard phase != .background, art?.theme != theme else { return }
            let blend = art != nil && !reduced && SkyCache.ready(theme, at: camera.scroll) == nil
            guard let value = await SkyCache.load(theme, at: camera.scroll), !Task.isCancelled else { return }
            withAnimation(blend ? .easeInOut(duration: 0.2) : nil) { art = value }
        }
    }
}
