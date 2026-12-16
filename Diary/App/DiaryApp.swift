import CloudKit
import SwiftUI

extension UIColor {
    static let diaryAccent = WritingInk.pair(0x825620, 0.94, 0.83, 0.67)
}

@main
struct DiaryApp: App {
    nonisolated static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "此间集"

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if NSClassFromString("XCTestCase") != nil && !ProcessInfo.processInfo.arguments.contains("-DiaryUI") {
                Color.black
            } else {
                diary
            }
            #else
            diary
            #endif
        }
    }

    private var diary: some View {
        PrivacyGate { LibraryRoot() }
            .tint(Color(uiColor: .diaryAccent))
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            #if DEBUG && targetEnvironment(simulator)
            .defaultAppStorage(Self.preferences)
            #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    // A fresh UI test library gets its own visit count and saved theme, even on relaunch.
    fileprivate static let preferences: UserDefaults = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-DiaryUI"), let id = UserDefaults.standard.string(forKey: "DiaryLibrary"),
              UUID(uuidString: id) != nil, let defaults = UserDefaults(suiteName: "Diary." + id) else { return .standard }
        if !args.contains("-DiaryFirst") { defaults.register(defaults: ["visits": 2, "theme": "nebula"]) }
        return defaults
    }()
    #else
    fileprivate static let preferences = UserDefaults.standard
    #endif
}

@MainActor @Observable
final class ThemePreferences {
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
            let pool = ThemeArc.themes.filter { $0.isDaylight != dark }
            let picked = draw(pool)
            choice = picked.isRiver && defaults.bool(forKey: "riverGlass") ? .glass : picked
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

// Keep the scene on the system appearance. Only the diary window follows the sky.
private struct DiaryAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    let changed: (Bool) -> Void

    final class Anchor: UIView {
        var changed: ((Bool) -> Void)?
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { applyStyle() }
        }
        private var observation: (any UITraitChangeRegistration)?

        private func applyStyle() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
            Task { @MainActor [weak window] in
                window?.rootViewController?.setNeedsStatusBarAppearanceUpdate()
            }
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if let observation {
                window?.windowScene?.unregisterForTraitChanges(observation)
                NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
                self.observation = nil
            }
            if window !== newWindow { window?.overrideUserInterfaceStyle = .unspecified }
            super.willMove(toWindow: newWindow)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            applyStyle()
            observation = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (_: UIWindowScene, _) in self?.report()
            }
            NotificationCenter.default.addObserver(self, selector: #selector(report),
                                                   name: UIScene.didActivateNotification, object: scene)
            Task { @MainActor [weak self] in self?.report() }
        }

        @objc private func report() {
            // iOS can render both appearances for background snapshots. Sample
            // the actual scene again on activation, including a change while away.
            guard let scene = window?.windowScene, scene.activationState == .foregroundActive else { return }
            let style = scene.traitCollection.userInterfaceStyle
            if style != .unspecified { changed?(style == .dark) }
        }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {
        view.changed = changed
        view.style = style
    }
}

private struct LibraryRoot: View {
    @State private var book: Notebook?
    @State private var problem: String?
    @State private var launch = 0
    @State private var interrupted = false
    @State private var visit = 1
    @State private var opening = true
    @State private var entrance: ColorScheme?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("visits") private var count = 0
    @State private var themes = ThemePreferences(defaults: DiaryApp.preferences)
    @State private var paintedDaylight: Bool?
    @Environment(PrivacyLock.self) private var lock
    private var first: Bool { count == 0 && themes.current == nil }

    var body: some View {
        let daylight = themes.previewDaylight ?? paintedDaylight ?? (themes.current?.isDaylight == true)
        ZStack {
            if let book {
                Home(book: book, visit: visit) { theme in
                    guard book.page == nil, theme == (themes.current ?? .nebula) else { return }
                    paintedDaylight = theme.isDaylight
                    guard opening else { return }
                    let duration = reduced ? 0.14 : (entrance == nil ? 0.32 : 0.46)
                    withAnimation(.easeInOut(duration: duration), completionCriteria: .removed) {
                        opening = false
                        entrance = nil
                    } completion: {
                        // Let the system ask over the actual sky. An earlier prompt
                        // suspends the renderer while the launch surface is still up.
                        guard !lock.covered, book.page == nil, book.sync.invitation == nil,
                              UIApplication.shared.applicationState == .active else { return }
                        book.askForLocationOnArrival()
                    }
                }
                    .environment(themes)
                    .accessibilityHidden(opening)
                    .task(id: !opening && phase == .active && !lock.covered, priority: .utility) {
                        guard !opening, phase == .active, !lock.covered else { return }
                        // Upgrade old libraries after the first sky. Searching can
                        // finish any outstanding batches, even after suspension.
                        try? await book.store.prepareIndex()
                    }
                    .onChange(of: book.page == nil) { _, home in
                        if !home { paintedDaylight = nil }
                    }
            } else if let problem {
                VStack(spacing: 20) {
                    Text(problem).font(.footnote)
                    Button("重试") { self.problem = nil; launch += 1 }.buttonStyle(.glass)
                }.padding(36)
            }
            // Keep the launch surface (or the first-run preview) until the
            // selected sky has drawn its actual journal positions.
            if first || entrance != nil {
                ThemeSelector(initial: .whiteNebula, first: true) { choice in
                    entrance = scheme
                    themes.choose(choice)
                }
                .environment(themes)
                .allowsHitTesting(first)
                .environment(\.colorScheme, entrance ?? scheme)
                .zIndex(1).transition(.opacity)
            } else if opening && problem == nil {
                (scheme == .dark ? Color.black : .white)
                    .ignoresSafeArea().accessibilityHidden(true)
                    .zIndex(1).transition(.opacity)
            }
        }
        .background {
            let waiting = opening && themes.previewDaylight == nil
            DiaryAppearance(style: waiting || lock.covered ? .unspecified : (daylight ? .light : .dark)) {
                themes.observe(dark: $0, first: first)
            }
        }
        .task(priority: .utility) { await JournalFace.prepare([.current]) }
        .onChange(of: lock.status) { _, status in
            if interrupted, status == .open {
                interrupted = false
                launch += 1
            }
        }
        .task(id: first ? -1 : launch) {
            guard !first, book == nil else { return }
            guard lock.status == .open else { interrupted = true; return }
            let revision = lock.revision
            do {
                var directory = "Notebook"
                var locate = true
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-DiaryUI") {
                    locate = ProcessInfo.processInfo.arguments.contains("-DiaryLocation")
                    if let name = UserDefaults.standard.string(forKey: "DiaryLibrary"), let test = UUID(uuidString: name) {
                        directory = test.uuidString
                    }
                }
                #endif
                let root = URL.applicationSupportDirectory.appending(path: directory, directoryHint: .isDirectory)
                let access = lock.access
                let store = try await Task.detached {
                    return try JournalStore(folder: root, access: access)
                }.value
                lock.store = store
                let notebook = Notebook(store: store, locate: locate)
                try await notebook.load()
                guard !Task.isCancelled else { return }
                visit = min(count + 1, 3)
                count = visit
                book = notebook
            } catch {
                guard !Task.isCancelled else { return }
                // Let the first open finish before starting another conversion.
                // A storage failure without an intervening lock still needs explicit retry.
                if lock.enabled, lock.revision != revision {
                    if lock.status == .open { launch += 1 }
                    else { interrupted = true }
                    return
                }
                entrance = nil
                problem = error.localizedDescription
            }
        }
    }
}

private struct Home: View {
    @Bindable var book: Notebook
    let visit: Int
    let painted: (SkyTheme) -> Void
    @Environment(ThemePreferences.self) private var themes
    private var theme: SkyTheme { themes.current ?? .nebula }
    @AppStorage("fingerGlow") private var fingerGlow = true
    @AppStorage("learned") private var learned = false
    @State private var panel: HomePanel?
    @State private var hint = false
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var inviting: Bool {
        book.sync.invitation != nil && !book.writing && !lock.covered && panel == nil
    }

    private var needsHours: Bool {
        theme == .cloudDream && phase == .active && !lock.covered && book.cloudHours == nil
    }

    var body: some View {
        let appearance: ColorScheme = theme.isDaylight ? .light : .dark
        ZStack {
            // Both backgrounds share permanent, full-screen bounds. Only the
            // text and controls participate in keyboard layout and scale.
            ZStack {
                WritingInk.paper
                if book.page == nil {
                    sky.zIndex(1).transition(.asymmetric(insertion: .identity, removal: .opacity))
                } else {
                    SkyBackdrop(theme: theme).id(theme).zIndex(2).transition(.opacity)
                }
            }
            .ignoresSafeArea(.all)
            if let page = book.page {
                JournalPage(book: book, day: page.day)
                    .zIndex(1)
                    .transition(.asymmetric(insertion: book.writing && !reduceMotion
                        ? .opacity.combined(with: .scale(scale: 0.962)) : .opacity, removal: .opacity))
            } else if hint {
                Text("还没有日记")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(theme.isDaylight ? 0.96 : 0.55))
                    .shadow(color: Color(uiColor: SkyCalendarInk.relief(theme.lettering)), radius: 1.6)
                    .allowsHitTesting(false)
                    .task {
                        try? await Task.sleep(for: .seconds(1.5))
                        hint = false
                    }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: book.page == nil)
        .environment(\.colorScheme, appearance)
        .accessibilityHidden(panel != nil)
        .overlay {
            HomePanels(panel: $panel, fingerGlow: $fingerGlow, book: book)
                .environment(\.colorScheme, themes.systemDark == true ? .dark : .light)
        }
        .alert(DiaryApp.displayName, isPresented: Binding(get: { book.notice != nil }, set: { if !$0 { book.notice = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(book.notice ?? "") }
        .alert("启用 iCloud 加密同步？", isPresented: Binding(
            get: { inviting },
            set: { if !$0 { book.sync.invitation = nil } }),
            presenting: book.sync.invitation) { request in
                Button("开启") { Task { await book.sync.choose(true, for: request.id); await book.updateCloud() } }
                Button("仅在本机", role: .cancel) { Task { await book.sync.choose(false, for: request.id) } }
        } message: { request in
            Text(request.changed ? "iCloud 账号已更换。开启后，本机所有日记，包括曾从原账号同步的内容，都会合入新账号。"
                                 : "启用后，会与当前 iCloud 账号下的其他设备合并日记。")
        }
        .task(id: book.sync.enabled && phase == .active && !lock.covered) {
            if phase == .active && !lock.covered {
                await book.sync.watchConnectivity { Task { await book.updateCloud() } }
            }
        }
        .onChange(of: phase) { _, state in
            if state != .active { book.preserveDraft() }
            if state == .background {
                book.places.forget()
                SkyCache.trim(background: true)
            }
        }
        .onChange(of: phase == .active && !lock.covered, initial: true) { wasActive, active in
            book.sync.active = active
            if active { resume(refresh: !wasActive) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            SkyCache.trim(background: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in resume() }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            if book.sync.active { Task { await book.updateCloud() } }
        }
    }

    private var sky: some View {
        DiarySky(days: book.days, focus: book.focus, theme: theme, cloudHours: book.cloudHours ?? [:],
                 previewing: panel != nil && phase == .active && !lock.covered,
                 fingerGlow: fingerGlow, visit: learned ? 0 : visit, painted: painted,
                 onCompose: {
                    book.perform {
                        try await book.start()
                        learned = true
                    }
                 },
                 onRead: { day in book.perform { try await book.read(day) } },
                 onPanel: { panel = $0 },
                 onRandom: {
                    if let day = book.days.dropFirst().randomElement() ?? book.days.first {
                        book.perform { try await book.read(day) }
                    } else { hint = true }
                 })
        .disabled(panel != nil || book.busy || book.notice != nil || lock.covered || inviting)
        .task(id: needsHours) {
            if needsHours { try? await book.loadCloudHours() }
        }
    }

    private func resume(refresh: Bool = true) {
        guard phase == .active, !lock.covered else { return }
        Task {
            if refresh {
                if book.writing { await book.flush() }
                do { try await book.refresh() } catch { book.notice = error.localizedDescription }
            }
            await book.updateCloud()
        }
    }
}
