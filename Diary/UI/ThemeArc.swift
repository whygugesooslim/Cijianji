import SwiftUI

/// One position per scene. Both river finishes occupy the same position.
enum ThemeArc {
    static let themes = ThemePreferences.themes

    static func index(_ theme: SkyTheme) -> Int {
        themes.firstIndex(of: theme.isRiver ? .mist : theme) ?? 0
    }

    static func slot(_ n: Int) -> Int {
        (n % themes.count + themes.count) % themes.count
    }

    static func delta(_ d: CGFloat) -> CGFloat {
        let count = CGFloat(themes.count)
        return d - count * floor((d + count / 2) / count)
    }

    static func destination(_ position: CGFloat, inertia: CGFloat) -> CGFloat {
        (position + min(0.39, max(-0.39, inertia))).rounded()
    }
}

// Blend in position space, including across the 5 ↔ 0 seam. The motion
// curve is already eased. Only round the ends of each interval so the
// colours travel with the cards through the middle of a slow drag.
struct SceneMix {
    let first: Int
    let second: Int
    let advance: CGFloat
    let progress: Double
    let night: Double
    init(_ position: CGFloat) {
        let n = Int(floor(position))
        first = ThemeArc.slot(n)
        second = ThemeArc.slot(n + 1)
        let t = position - floor(position)
        advance = t
        let shoulder = 0.15
        let x = Double(min(t, 1 - t))
        let ramp = x < shoulder ? x * x / (2 * shoulder) : x - shoulder / 2
        let y = ramp / (1 - shoulder)
        progress = t < 0.5 ? y : 1 - y
        night =
            (ThemeArc.themes[first].isDaylight ? 0 : 1 - progress)
            + (ThemeArc.themes[second].isDaylight ? 0 : progress)
    }
    func weight(_ i: Int) -> Double {
        if i == first { return 1 - progress }
        if i == second { return progress }
        return 0
    }
}

struct SceneArt {
    private static let keys = ["Starlight", "Water", "Nebula", "Fragments", "Galaxy", "Cloud", "Crystal"]
    private let still: URL?
    let cut: UIImage
    let movie: URL?
    init(_ id: Int) {
        let name = "Arc" + Self.keys[id]
        still = Bundle.main.url(forResource: name, withExtension: "jpg")
        let tile = Bundle.main.url(forResource: name + "Tile", withExtension: "jpg")
        cut = Self.decode(tile)
        movie = Bundle.main.url(forResource: name, withExtension: "mp4")
    }
    static let all = keys.indices.map(SceneArt.init)
    private static func decode(_ url: URL?) -> UIImage {
        guard let url, let image = UIImage(contentsOfFile: url.path) else { return UIImage() }
        return image.preparingForDisplay() ?? image
    }
    struct FirstLight: Sendable {
        let seed: UInt64
        let center, scroll: CGFloat
        let largeScreen: Bool
        let aim: SkyAim?
        var offset: CGFloat { scroll - center }
    }

    // A JPEG already in ImageIO cannot be interrupted. Queue only one decode
    // at a time, checking for a superseded target before allocating its pixels.
    static let decoder = Decoder()
    actor Decoder {
        func portrait(_ index: Int, firstLight: FirstLight?) -> UIImage? {
            if index == 0, let firstLight {
                guard !Task.isCancelled,
                      let field = SkyTexture.window(.whiteNebula, seed: firstLight.seed, at: firstLight.center,
                                                    replacing: nil, progress: nil, largeScreen: firstLight.largeScreen) else { return nil }
                return UIImage(cgImage: field.image)
            }
            guard !Task.isCancelled, let url = SceneArt.all[index].still,
                  let image = UIImage(contentsOfFile: url.path), !Task.isCancelled else { return nil }
            let prepared = image.preparingForDisplay() ?? image
            return Task.isCancelled ? nil : prepared
        }
    }

    static func visible(at position: CGFloat, crystal: Bool, dissolving: Bool) -> [Int] {
        let mix = SceneMix(position)
        var result = [Int]()
        for slot in [mix.first, mix.second] where mix.weight(slot) > 0 {
            result.append(slot == 1 && crystal ? 6 : slot)
            if slot == 1 && dissolving { result.append(crystal ? 1 : 6) }
        }
        return result
    }

    // Keep both contributors across the 5 → 0 seam. A water-material
    // dissolve borrows one neighbor's slot until its animation finishes.
    static func window(at position: CGFloat, crystal: Bool, dissolving: Bool) -> [Int] {
        var result = visible(at: position, crystal: crystal, dissolving: dissolving)
        let center = Int(position.rounded())
        for i in [center - 1, center + 1] where result.count < 3 {
            let slot = ThemeArc.slot(i)
            let key = slot == 1 && crystal ? 6 : slot
            if !result.contains(key) { result.append(key) }
        }
        return result
    }
}

/// Owned by a single selector. Cache misses keep all layers of the last
/// complete composition together, including title, status bar and glass.
@MainActor @Observable
final class ScenePortraits {
    struct Frame {
        let position: CGFloat
        let crystal: Bool
        let dissolving: Bool
        var visible: [Int] { SceneArt.visible(at: position, crystal: crystal, dissolving: dissolving) }
    }

    private(set) var images: [Int: UIImage] = [:]
    let firstLight: SceneArt.FirstLight?
    @ObservationIgnored private(set) var firstLightOffset: CGFloat = 0
    @ObservationIgnored private var last: Frame?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var pending: (index: Int, task: Task<UIImage?, Never>)?

    init(sky: SkyArt? = nil, at position: CGFloat = 0, timeline: SkyTimeline? = nil) {
        guard let sky, sky.theme == .whiteNebula else { firstLight = nil; return }
        let field = sky.field
        let scroll = field.bounded(position - (timeline?.fieldOrigin ?? 0))
        let aim: SkyAim?
        if sky.largeScreen, let timeline {
            aim = SkyAim(timeline: timeline, at: position) { sky.landing($0, in: timeline).x }
        } else { aim = nil }
        let crop = SceneArt.FirstLight(seed: sky.seed, center: field.center, scroll: scroll,
                                       largeScreen: sky.largeScreen, aim: aim)
        firstLight = crop
        firstLightOffset = crop.offset
        images[0] = UIImage(cgImage: field.image)
    }

    func firstLightShift(in projection: SkyProjection) -> CGPoint {
        let x = firstLight?.aim?.offset(in: projection, for: .whiteNebula) ?? 0
        return projection.vector(x: -x, y: firstLightOffset)
    }

    // A fast tap or an arc crossing can change the window before its first
    // portrait finishes. Hand that exact decode to the next request.
    private func load(_ index: Int) async -> UIImage? {
        if let pending, pending.index == index { return await pending.task.value }
        pending?.task.cancel()
        let task = Task { () -> UIImage? in
            if index == 0, SkyPlatform.largeScreen, firstLight == nil {
                guard let sky = await SkyCache.load(.whiteNebula), !Task.isCancelled else { return nil }
                // The current window can start above the centre if another
                // scene has scrolled. Keep the image and its origin together.
                firstLightOffset = sky.field.start + sky.field.length / 2 - 0.5
                return UIImage(cgImage: sky.field.image)
            }
            return await SceneArt.decoder.portrait(index, firstLight: firstLight)
        }
        pending = (index, task)
        let image = await task.value
        if pending?.task == task { pending = nil }
        return image
    }

    func frame(at position: CGFloat, crystal: Bool, dissolving: Bool) -> Frame? {
        let requested = Frame(position: position, crystal: crystal, dissolving: dissolving)
        if requested.visible.allSatisfy({ images[$0] != nil }) { last = requested }
        guard let last, last.visible.allSatisfy({ images[$0] != nil }) else { return nil }
        return last
    }

    // Pressing the theme button only requests its own portrait.
    // prepare() reuses this exact image when adding the two neighbours.
    func prepareMenu(_ theme: SkyTheme) async {
        await prepare([theme == .glass ? 6 : ThemeArc.index(theme)])
    }

    func trim(keepingFrame: Bool = true) {
        pending?.task.cancel()
        pending = nil
        revision &+= 1
        if !keepingFrame { last = nil }
        images = images.filter { last?.visible.contains($0.key) == true }
    }

    func prepare(_ window: [Int], required: Int = 1) async {
        guard !Task.isCancelled else { return }
        revision &+= 1
        let ticket = revision
        let wanted = Array(window.prefix(3))
        let goal = wanted.prefix(max(1, required))
        let desired = Set(wanted)
        // Keep the outgoing pair until all incoming layers are present.
        // Release it *before* preparing another neighbor, especially on a
        // jump between unrelated positions of the arc.
        let retained = Set(last?.visible ?? []).union(desired)
        if images.keys.contains(where: { !retained.contains($0) }) {
            images = images.filter { retained.contains($0.key) }
        }
        var next = images.filter { desired.contains($0.key) }
        for i in goal where next[i] == nil {
            guard let image = await load(i), !Task.isCancelled, ticket == revision else { return }
            next[i] = image
        }
        guard !Task.isCancelled, ticket == revision else { return }
        if images.keys != next.keys { images = next }
        for i in wanted.dropFirst(goal.count) where images[i] == nil {
            guard let image = await load(i), !Task.isCancelled, ticket == revision else { return }
            images[i] = image
        }
    }
}
