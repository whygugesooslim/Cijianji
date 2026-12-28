import Foundation
import Observation

@MainActor @Observable
final class ThemePreferences {
    nonisolated static let themes: [SkyTheme] = [.whiteNebula, .mist, .nebula, .fragments, .galaxy, .cloudDream]
    private let defaults: UserDefaults
    private let draw: ([SkyTheme]) -> SkyTheme
    private(set) var current: SkyTheme?
    private(set) var systemDark: Bool?
    private(set) var automaticChange = 0
    // Status bar follows the visible preview even before the first choice is saved.
    var previewDaylight: Bool?
    var follows: Bool {
        didSet {
            defaults.set(follows, forKey: "followSystemTheme")
            if follows && !oldValue, let systemDark { match(dark: systemDark, random: false) }
        }
    }
    var shuffle: Bool {
        didSet { defaults.set(shuffle, forKey: "shuffleThemes") }
    }

    init(defaults: UserDefaults, draw: @escaping ([SkyTheme]) -> SkyTheme = { choices in
        var source = SystemRandomNumberGenerator()
        return choices.randomElement(using: &source)!
    }) {
        self.defaults = defaults
        self.draw = draw
        current = defaults.string(forKey: "theme").flatMap(SkyTheme.init(rawValue:))
        systemDark = defaults.object(forKey: "lastSystemDark") as? Bool
        follows = defaults.object(forKey: "followSystemTheme") as? Bool ?? true
        shuffle = defaults.bool(forKey: "shuffleThemes")
    }

    func choose(_ choice: SkyTheme) {
        defaults.set(choice.rawValue, forKey: choice.isDaylight ? "dayTheme" : "nightTheme")
        if choice.isRiver { defaults.set(choice == .glass, forKey: "riverGlass") }
        save(choice)
    }

    var river: SkyTheme { defaults.bool(forKey: "riverGlass") ? .glass : .mist }

    func observe(dark: Bool, first: Bool = false) {
        guard dark != systemDark else { return }
        let initial = systemDark == nil
        systemDark = dark
        defaults.set(dark, forKey: "lastSystemDark")
        // The previous version stored only the user's active choice.
        if initial, let current {
            choose(current)
            return
        }
        guard !first, follows else { return }
        match(dark: dark, random: shuffle)
    }

    private func match(dark: Bool, random: Bool) {
        let key = dark ? "nightTheme" : "dayTheme"
        let choice: SkyTheme
        if !random, let raw = defaults.string(forKey: key),
           let manual = SkyTheme(rawValue: raw), manual.isDaylight != dark {
            choice = manual
        } else {
            // Sample slots, not textures. A repeat is a valid independent draw.
            let pool = Self.themes.filter { $0.isDaylight != dark }
            let picked = draw(pool)
            choice = picked.isRiver ? river : picked
        }
        if choice != current {
            automaticChange += 1
            save(choice)
        }
    }

    private func save(_ choice: SkyTheme) {
        current = choice
        defaults.set(choice.rawValue, forKey: "theme")
    }
}
