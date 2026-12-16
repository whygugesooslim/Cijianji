import SwiftUI

/// One position per scene. Both river finishes occupy the same position.
enum ThemeArc {
    static let themes: [SkyTheme] = [.whiteNebula, .mist, .nebula, .fragments, .galaxy, .cloudDream]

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
    // Pin the current scene and the two visible preview tiles on either
    // side. A fast reversal can reach the outer tile in a few frames.
    @MainActor private static var cache = [URL: UIImage]()
    @MainActor private func keep(_ image: UIImage) {
        if let still { Self.cache[still] = image }
    }
    // Use the full size still on the first frame, also when motion is off.
    @MainActor var portrait: UIImage {
        if let still, let image = Self.cache[still] { return image }
        let image = Self.decode(still)
        keep(image)
        return image
    }
    static func window(at position: CGFloat, crystal: Bool, dissolving: Bool, dragging: Bool) -> [Int] {
        let center = Int(position.rounded())
        func key(_ n: Int) -> Int { ThemeArc.slot(n) == 1 && crystal ? 6 : ThemeArc.slot(n) }
        var result = [key(center), key(center - 1), key(center + 1)]
        if (!dragging && ThemeArc.slot(center) == 1) || (dissolving && abs(ThemeArc.delta(position - 1)) < 1) {
            result.append(crystal ? 1 : 6)
        }
        result += [key(center - 2), key(center + 2)]
        // A flick can cross half the circle. Start the far plate at touch
        // down and drop it when the gesture ends, not on each detent.
        if dragging { result.append(key(center + 3)) }
        return result
    }
    @MainActor static func discardStills() { cache.removeAll() }
    @MainActor static func prepareNeighbors(_ window: [Int]) async {
        guard !Task.isCancelled else { return }
        let pinned = Set(window.compactMap { all[$0].still })
        cache = cache.filter { pinned.contains($0.key) }
        for i in window {
            guard !Task.isCancelled else { return }
            let art = all[i]
            guard let url = art.still else { continue }
            if cache[url] != nil { continue }
            let image = await Task.detached(priority: .userInitiated) { decode(url) }.value
            guard !Task.isCancelled else { return }
            if cache[url] == nil { art.keep(image) }
        }
    }
}
