import Combine
import SwiftUI

#if DEBUG && targetEnvironment(simulator)
extension JournalStore {
    // Historical dates cannot be backdated in the editor. Only seed a fresh UI test library.
    func seedTestEntries(_ data: Data) throws {
        guard writing == nil, try db.days().isEmpty else { return }
        let entries = try JSONDecoder().decode([String: String].self, from: data)
        let shared = ProcessInfo.processInfo.arguments.contains("-DiarySharedDraft") ? UUID() : nil
        let kinds = ProcessInfo.processInfo.environment["DiaryTestMedia"] ?? "{}"
        let media = try JSONDecoder().decode([String: DiaryBlock.Kind].self, from: Data(kinds.utf8))
        for (key, text) in entries.sorted(by: { $0.key < $1.key }) {
            guard let day = Day(key) else { throw JournalFailure.invalid }
            let date = day.date(in: .gmt)
            let ticket = try begin(day, at: date, zone: .gmt)
            // Search must work before the originals are downloaded.
            let kind = media[key] ?? .text
            let assets = kind == .text ? [] : [kind == .audio
                ? MediaFile(name: "sample.m4a", duration: 30, waveform: [0.4, 0.8, 0.6, 0.9, 0.2])
                : MediaFile(name: "sample.png")]
            let part = Passage(id: shared ?? UUID(), beganAt: date, modifiedAt: date,
                               blocks: [DiaryBlock(kind: kind, text: text, assets: assets)])
            _ = try save([part], in: ticket, revision: 1, mode: shared == nil ? .seal : .finish, at: date, zone: .gmt)
        }
    }
}
#endif

extension UIColor {
    static let diaryAccent = WritingInk.pair(0x825620, 0.94, 0.83, 0.67)
}

@main
struct DiaryApp: App {
    @State private var windows = LibraryWindows()
    @UIApplicationDelegateAdaptor(DiaryApplicationDelegate.self) var delegate
    nonisolated static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "此间集"

    init() {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-DiaryUI"), let action = UserDefaults.standard.string(forKey: "DiaryShortcut") {
            DiaryShortcuts.shared.receive(action)
        }
        #endif
        // Every calendar uses Kai for month labels, whatever the writing font.
        // Register only this bundled face while the system prepares the window.
        if !DiaryImages.powerLimited {
            Task.detached(priority: .userInitiated) { await JournalFace.prepare([.kai]) }
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if NSClassFromString("XCTestCase") != nil && !ProcessInfo.processInfo.arguments.contains("-DiaryUI") {
                // A hosted unit test owns a separate app on the trial simulator.
                // Keep its launch art visible without opening the user's library.
                LaunchSurface().overlay {
                    Text("正在运行单元测试")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .background(.background.opacity(0.88), in: Capsule())
                }
            } else {
                diary
            }
            #else
            diary
            #endif
        }
        .commands { PadCommands() }
    }

    private var diary: some View {
        PrivacyGate(windows: windows)
            .scrollIndicators(.never)
            .tint(Color(uiColor: .diaryAccent))
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            #if DEBUG && targetEnvironment(simulator)
            .defaultAppStorage(Self.preferences)
            #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    // A fresh UI test library gets its own visit count and saved theme, even on relaunch.
    static let preferences: UserDefaults = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-DiaryUI"), let id = UserDefaults.standard.string(forKey: "DiaryLibrary"),
              UUID(uuidString: id) != nil, let defaults = UserDefaults(suiteName: "Diary." + id) else { return .standard }
        if !args.contains("-DiaryFirst") { defaults.register(defaults: ["visits": 2, "theme": "nebula"]) }
        return defaults
    }()
    #else
    static let preferences = UserDefaults.standard
    #endif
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
            UIView.performWithoutAnimation {
                window.overrideUserInterfaceStyle = style
                window.rootViewController?.setNeedsStatusBarAppearanceUpdate()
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

struct LibraryRoot: View {
    let windows: LibraryWindows
    let windowID: UUID
    var writingKey: Data? = nil
    private var publicDesk: Bool { writingKey != nil }
    private var covered: Bool { publicDesk ? lock.concealed || lock.review != nil : lock.covered }
    static let sharedThemes = ThemePreferences(defaults: DiaryApp.preferences)
    @State private var book: Notebook?
    @State private var problem: String?
    @State private var interruptedLibrary: URL?
    @State private var recoveryNotice: String?
    @State private var launch = 0
    @State private var interrupted = false
    @State private var visit = 1
    @State private var opening = true
    @State private var rotating = false
    @State private var powerLimited = DiaryImages.powerLimited
    @State private var memoryWarning = false
    private var limited: Bool { powerLimited || memoryWarning }
    @State private var entrance: ColorScheme?
    @State private var launchScheme: ColorScheme?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("visits") private var count = 0
    @State private var themes = Self.sharedThemes
    @State private var paintedDaylight: Bool?
    @Environment(PrivacyLock.self) private var lock
    private var first: Bool { !publicDesk && count == 0 && themes.current == nil }

    var body: some View {
        let daylight = themes.previewDaylight ?? paintedDaylight ?? (themes.current?.isDaylight == true)
        let previewReady = first && themes.previewDaylight != nil
        let launchFade = Animation.easeInOut(duration: reduced ? 0.14 : 0.32)
        let showingCover = opening && problem == nil && entrance == nil && !previewReady
        ZStack {
            if let book {
                Home(book: book, visit: visit, limited: limited, ready: !opening && !rotating) { theme in
                    guard book.page == nil, theme == (themes.current ?? .nebula) else { return }
                    guard theme != .cloudDream || book.cloudHours != nil else { return }
                    paintedDaylight = theme.isDaylight
                    guard opening else { return }
                    // The shortcut is consumed as soon as the sky becomes usable,
                    // before the launch animation completes.
                    let ordinaryLaunch = !publicDesk && lock.review == nil && DiaryShortcuts.shared.pending == nil
                    let duration = reduced ? 0.14 : (entrance == nil ? 0.32 : 0.46)
                    withAnimation(.easeInOut(duration: duration), completionCriteria: .removed) {
                        opening = false
                        entrance = nil
                    } completion: {
                        // Let the system ask over the actual sky. An earlier prompt
                        // suspends the renderer while the launch surface is still up.
                        guard ordinaryLaunch, !covered, book.page == nil,
                              UIApplication.shared.applicationState == .active else { return }
                        book.askForLocationOnArrival()
                    }
                }
                    .environment(themes)
                    .accessibilityHidden(opening)
                    .allowsHitTesting(!rotating && !opening)
                    .task(id: !opening && book.watchesSharedFolder, priority: .utility) {
                        guard !publicDesk, !opening, book.watchesSharedFolder,
                              !limited, phase == .active, !lock.covered else { return }
                        // Upgrade old libraries and prune unreferenced media only after
                        // the first sky is up, never while editing, restoring, or downloading.
                        try? await book.store.prepareIndex()
                        guard !Task.isCancelled, phase == .active, !lock.covered,
                              !book.writing, !book.sync.running else { return }
                        try? await book.store.pruneMedia()
                    }
                    .onChange(of: book.page == nil) { _, home in
                        if !home {
                            paintedDaylight = nil
                            SkyCache.trim(background: false)
                        } else if publicDesk { rotateDesk(book) }
                    }
                    .onDisappear {
                        if publicDesk {
                            Task {
                                await book.flush()
                                await book.store.retireWriting()
                            }
                        }
                    }
            } else if let problem {
                VStack(spacing: 20) {
                    Text(problem).font(.footnote)
                    if let interruptedLibrary {
                        if let conversion = lock.conversion {
                            ProgressView(conversion).progressViewStyle(.linear)
                            Button("取消转换") { lock.cancelConversion() }.buttonStyle(.glass)
                        } else {
                            Button("继续加锁") { resolve(interruptedLibrary, encrypt: true) }.buttonStyle(.glass)
                            Button("取消这次加锁，打开原库") { resolve(interruptedLibrary, encrypt: false) }
                                .buttonStyle(.glass)
                        }
                    } else {
                        Button("重试") { self.problem = nil; launch += 1 }.buttonStyle(.glass)
                    }
                    if publicDesk {
                        Button("解锁日记") { lock.requestReview(.latest) }
                    }
                }.padding(36)
            }
            // Keep the launch surface (or the first-run preview) until the
            // selected sky has drawn its actual journal positions.
            if first || entrance != nil {
                ThemeSelector(initial: .whiteNebula, first: true, controlsHidden: entrance != nil) { choice in
                    entrance = scheme
                    themes.choose(choice)
                }
                .environment(themes)
                .allowsHitTesting(first)
                .environment(\.colorScheme, entrance ?? scheme)
                .zIndex(1).transition(.opacity)
            }
            // Both paths keep the same cover outside the preview's changing
            // appearance. The preview announces its style only once it can draw.
            ZStack {
                if showingCover {
                    LaunchSurface()
                        .environment(\.colorScheme, launchScheme ?? scheme)
                        .transition(.opacity)
                }
            }
            .animation(launchFade, value: previewReady)
            .zIndex(2)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .merge(with: NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification))
            .receive(on: DispatchQueue.main)) { _ in
            powerLimited = DiaryImages.powerLimited
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            memoryWarning = true
            SkyCache.trim(background: false)
        }
        .onChange(of: phase) { old, _ in
            if old == .background {
                memoryWarning = false
                powerLimited = DiaryImages.powerLimited
            }
        }
        .environment(\.diaryResourcesLimited, limited)
        .onChange(of: limited, initial: true) { _, value in DiaryImages.setConstrained(value) }
        .onChange(of: scheme, initial: true) { _, current in
            if launchScheme == nil { launchScheme = current }
        }
        .background {
            // Keep status bar contrast until the new sky dominates the cover.
            // The window can have the opposite colour from the system scene.
            ScenePosition(position: showingCover ? 0 : 1) { progress in
                DiaryAppearance(style: !publicDesk && (progress < 0.5 || covered) ? .unspecified : (daylight ? .light : .dark)) {
                    themes.observe(dark: $0, first: first)
                }
            }
            .animation(launchFade, value: previewReady)
        }
        .task(priority: .utility) { await JournalFace.prepare([.current]) }
        .onChange(of: lock.status) { _, status in
            if interrupted, status == .open {
                interrupted = false
                launch += 1
            }
        }
        .task(id: first || windows.phases[windowID] == nil ? -1 : launch) {
            guard !first, book == nil, windows.phases[windowID] != nil else { return }
            guard publicDesk || lock.status == .open else { interrupted = true; return }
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
                let notebook: Notebook
                do {
                    if let writingKey {
                        notebook = try await windows.desk(windowID, root: root, key: writingKey, locate: locate)
                    } else {
                        var seed: Data?
                        #if DEBUG && targetEnvironment(simulator)
                        if UUID(uuidString: directory) != nil,
                           let sample = ProcessInfo.processInfo.environment["DiaryTestEntries"] {
                            seed = Data(sample.utf8)
                        }
                        #endif
                        notebook = try await windows.notebook(windowID, root: root, locate: locate, seed: seed)
                        if notebook.notice == nil { notebook.notice = recoveryNotice }
                        recoveryNotice = nil
                    }
                } catch LibraryProtection.Failure.interruptedEnable {
                    interruptedLibrary = root
                    throw LibraryProtection.Failure.interruptedEnable
                }
                try await notebook.load()
                guard !Task.isCancelled else { return }
                if (themes.current ?? .nebula) == .cloudDream {
                    try await notebook.loadCloudHours()
                    guard !Task.isCancelled else { return }
                }
                if publicDesk { visit = 0 }
                else {
                    visit = min(count + 1, 3)
                    count = visit
                }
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

    private func resolve(_ root: URL, encrypt: Bool) {
        Task {
            do {
                recoveryNotice = try await lock.resolveInterruptedEnable(in: root, encrypt: encrypt)
                interruptedLibrary = nil
                problem = nil
                launch += 1
            } catch LibraryProtection.Failure.committed {
                interruptedLibrary = nil
                problem = LibraryProtection.Failure.committed.localizedDescription
            } catch {
                problem = error is CancellationError ? LibraryProtection.Failure.interruptedEnable.localizedDescription
                    : error.localizedDescription
            }
        }
    }

    // Keep the sky mounted across visits. A fresh editor never inherits a draft,
    // media vault, index, or cached paragraph from the last visit.
    private func rotateDesk(_ old: Notebook) {
        guard let writingKey, !rotating, let inbox = old.store.writing else { return }
        rotating = true
        let library = inbox.library
        Task {
            defer { rotating = false }
            await old.store.retireWriting()
            do {
                let next = try await windows.desk(windowID, root: library, key: writingKey, locate: old.allowsLocation)
                guard lock.status == .locked, book === old else { return }
                if themes.current == .cloudDream { try await next.loadCloudHours() }
                next.updateViewport(size: old.viewport, scale: old.displayScale)
                book = next
            } catch {
                problem = error.localizedDescription
                book = nil
            }
        }
    }
}

private struct Home: View {
    @Bindable var book: Notebook
    let visit: Int
    let limited: Bool
    let ready: Bool
    let painted: (SkyTheme) -> Void
    @Environment(ThemePreferences.self) private var themes
    private var theme: SkyTheme { themes.current ?? .nebula }
    @AppStorage("fingerGlow") private var fingerGlow = true
    @AppStorage("learned") private var learned = false
    @State private var panel: HomePanel?
    @State private var readyTheme: SkyTheme?
    @State private var hint = false
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var publicDesk: Bool { book.store.writing != nil }
    private var covered: Bool { publicDesk ? lock.concealed || lock.review != nil : lock.covered }
    @State private var overview = false
    @State private var sheetBusy = false
    @State private var skyLayout = SkyLayout()
    @State private var writingScroll: CGFloat?
    private var needsHours: Bool {
        theme == .cloudDream && phase == .active && !covered && book.cloudHours == nil
    }

    private func pageView(_ day: Day) -> some View {
        let review: (() -> Void)? = publicDesk ? {
            lock.requestReview(book.reviewTarget(day))
        } : nil
        // Keep the outgoing paper's layout after close clears the live notebook.
        // In the editor, continue observing changes locally as the user types.
        return JournalPage(book: book, day: day, reading: book.writing ? nil : book.visible,
                           years: book.revisit == nil ? [] : book.readingDays, review: review)
            .id(ObjectIdentifier(book))
            .environment(publicDesk ? nil : lock)
    }

    private var openingDay: Bool {
        book.page != nil && !book.writing && book.skyOrigin?.fromMonth == true
    }

    private var pageAnimation: Animation? {
        if covered { return nil }
        if openingDay {
            return .easeInOut(duration: reduceMotion ? SkyRenderer.quietOpening : SkyRenderer.dayOpening)
        }
        return reduceMotion ? nil : .easeInOut(duration: SkyRenderer.pageReturn)
    }

    private var paperTransition: AnyTransition {
        if openingDay && !covered {
            let total = reduceMotion ? SkyRenderer.quietOpening : SkyRenderer.dayOpening
            let calendar = total * SkyRenderer.labelExit
            let enter = Animation.easeInOut(duration: total - calendar).delay(calendar)
            let leave = Animation.easeOut(duration: SkyRenderer.pageReturn * SkyRenderer.inkExit)
            return .asymmetric(insertion: .opacity.animation(enter),
                               removal: reduceMotion ? .identity : .opacity.animation(leave))
        }
        let enter = book.writing && !reduceMotion ? AnyTransition.opacity.combined(with: .scale(scale: 0.962)) : .opacity
        return .asymmetric(insertion: enter, removal: .opacity)
    }

    @ViewBuilder private var canvas: some View {
        let appearance: ColorScheme = theme.isDaylight ? .light : .dark
        ZStack {
            // Both backgrounds share permanent, full-screen bounds. Only the
            // text and controls participate in keyboard layout and scale.
            ZStack {
                WritingInk.paper
                if book.page == nil || book.returning {
                    sky.zIndex(1).transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                if book.page != nil {
                    SkyBackdrop(theme: theme, layout: skyLayout).zIndex(2).transition(.opacity)
                }
            }
            .ignoresSafeArea(.all)
            if let page = book.page {
                pageView(page.day)
                    .zIndex(1)
                    .transition(paperTransition)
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
        .animation(pageAnimation, value: book.page == nil)
        // The privacy window already covers this handoff. Starting a second
        // paper fade at uncover would briefly expose the bare background.
        .transaction(value: covered) { transaction in
            guard !publicDesk else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _, size in
            book.updateViewport(size: size, scale: displayScale)
        }
        .onChange(of: displayScale) { _, scale in
            book.updateViewport(size: book.availableSize, scale: scale)
        }
        .environment(\.colorScheme, appearance)
        .accessibilityHidden(panel != nil)
        .overlay {
            HomePanels(panel: $panel, fingerGlow: $fingerGlow, book: book, readyTheme: readyTheme)
                .environment(\.colorScheme, themes.systemDark == true ? .dark : .light)
        }
    }

    private var panels: some View {
        canvas
            .alert(DiaryApp.displayName, isPresented: Binding(get: { book.notice != nil }, set: { if !$0 { book.notice = nil } })) {
                if let action = book.noticeAction {
                    Button(action.title) { action.run(book) }
                    Button(action.dismissTitle, role: .cancel) {}
                } else {
                    Button("好", role: .cancel) {}
                }
            } message: { Text(book.notice ?? "") }
    }

    private var canStartShortcut: Bool {
        ready && (book.page != nil || readyTheme == theme) && !covered && phase == .active && !book.busy && !book.returning
            && lock.review == nil && book.receivesShortcuts && DiaryShortcuts.shared.pending != nil
    }

    private func compose() {
        guard !book.writing else { return }
        // A new entry has no day bookmark yet. Keep the visible cloud until the page closes.
        let camera = SkyPlatform.largeScreen ? skyLayout.camera : SkyCache.camera
        let offset = theme == .whiteNebula && book.page == nil ? camera.scroll : nil
        book.perform {
            try await book.start()
            writingScroll = offset
            learned = true
        }
    }

    private var padActions: PadCommands.Actions? {
        guard SkyPlatform.largeScreen, ready, phase == .active, !covered,
              !sheetBusy, panel == nil, !book.busy, !book.returning, book.notice == nil else { return nil }
        return PadCommands.Actions(book: book, write: compose, search: {
            if publicDesk { lock.requestReview(.search) } else { panel = .search(nil) }
        }, history: {
            if publicDesk { lock.requestReview(.overview) } else { overview = true }
        })
    }

    var body: some View {
        panels
        .focusedSceneValue(\.padActions, padActions)
        .onPreferenceChange(ComposerBusyKey.self) { sheetBusy = $0 }
        .task(id: canStartShortcut) {
            guard canStartShortcut, let action = DiaryShortcuts.shared.take(), !book.writing else { return }
            // Do not dismiss an in-progress backup, picker or security form.
            if case .search = panel, action != .search {
                book.cancelRead()
                panel = nil
            }
            guard panel == nil, book.notice == nil, book.sync.pairing == nil else { return }
            switch action {
            case .write: compose()
            case .search:
                if publicDesk { lock.requestReview(.search) } else { panel = .search(nil) }
            case .random: randomEntry()
            }
        }
        .task(id: watchedFolder) {
            guard let link = watchedFolder else { return }
            await book.watchFolder(link)
        }
        .onChange(of: phase) { _, state in
            if state != .active { book.preserveDraft() }
            if state == .background {
                if book.page == nil { book.cancelRead() }
                book.places.forget()
                book.firstScreen?.clear()
                book.referenceImages?.clear()
                if !book.hasOtherActiveWindows {
                    SkyCache.trim(background: true)
                    DiaryImages.trim(keeping: [], aggressive: true)
                }
            }
        }
        .task(id: !publicDesk && !covered && phase == .active && readyTheme == theme && book.receivesReview && lock.review != nil) {
            guard !publicDesk, !covered, phase == .active, readyTheme == theme, book.receivesReview,
                  let target = lock.takeReview() else { return }
            panel = nil
            if book.page != nil { book.close() }
            switch target {
            case .overview: overview = true
            case .settings: panel = .settings
            case .search: panel = .search(nil)
            case .random, .latest, .entry:
                if let item = target.destination(in: book.days) {
                    book.requestRead(item.day, containing: item.passage)
                } else { hint = true }
            }
        }
        .onChange(of: lock.status) { _, state in
            if state == .locked, !publicDesk {
                writingScroll = nil
                book.firstScreen?.clear()
                if !book.busy { panel = nil }
                overview = false
            }
        }
        .onChange(of: phase == .active && !covered, initial: true) { wasActive, active in
            if !active { skyLayout.clear() }
            book.setWindowActivity(active: !publicDesk && active, limited: limited)
            book.pausePredictions(!active || limited)
            if active && !publicDesk { resume(refresh: !wasActive) }
        }
        .onChange(of: limited) { _, value in
            if value { skyLayout.clear() }
            let active = phase == .active && !covered
            book.setWindowActivity(active: !publicDesk && active, limited: value)
            book.pausePredictions(value || !active)
            if !value && active && !publicDesk { resume(refresh: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            skyLayout.clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in resume() }
    }

    private var watchedFolder: FolderLink? {
        phase == .active && !covered && !publicDesk && !limited && book.watchesSharedFolder ? book.sync.link : nil
    }

    private var revisitAction: ((SkyBookmark?) -> Void)? {
        guard !publicDesk, !covered, let day = book.pastYears.first,
              book.skyHistory.visited != book.window.today else { return nil }
        return { bookmark in
            book.requestRead(day, revisit: .init(source: .home, today: book.window.today, bookmark: bookmark))
        }
    }

    private var sky: some View {
        let review: ((PrivacyLock.Review) -> Void)? = publicDesk ? { lock.requestReview($0) } : nil
        let selector: ScenePortraits? = if case .themes(let scenes) = panel, SkyPlatform.largeScreen { scenes } else { nil }
        return DiarySky(days: publicDesk ? [] : book.days, focus: publicDesk ? nil : book.focus, theme: theme,
                 cloudHours: publicDesk ? [:] : book.cloudHours, limited: limited,
                 previewing: (panel != nil || book.returning || book.notice != nil) && phase == .active && !covered,
                 selector: selector,
                 fingerGlow: fingerGlow, visit: learned ? 0 : visit, painted: { ready in
                    guard ready == theme, !covered, phase == .active,
                          ready != .cloudDream || book.cloudHours != nil else { return }
                    readyTheme = ready
                    if book.page == nil || book.returning { writingScroll = nil }
                    if book.returning {
                        if let visit = book.revisit, visit.source == .search {
                            panel = .search(visit.bookmark, returningTo: book.page?.day)
                        }
                        book.close()
                    }
                    painted(ready)
                 },
                 onCompose: compose,
                 bookmark: book.returning ? book.skyOrigin : nil,
                 writingScroll: writingScroll,
                 onVisible: book.updateVisibleDays,
                 onRead: { mark, ready in
                    book.requestRead(mark.day, origin: mark) {
                        if book.page?.day == mark.day { ready() }
                    }
                 },
                 cancelRead: book.cancelRead,
                 onPanel: {
                    book.cancelRead()
                    if publicDesk, case .search = $0 { lock.requestReview(.search) }
                    else { panel = $0 }
                 },
                 onRandom: randomEntry,
                 onRevisit: revisitAction,
                 restoreMenu: book.returning && book.revisit?.source == .home,
                 protectedReview: review,
                 overview: $overview,
                 layout: publicDesk || covered || limited || phase != .active ? nil : skyLayout,
                 history: publicDesk || covered ? nil : book.skyHistory)
        .overlay(alignment: .top) {
            if let reference = book.reference, !publicDesk && !covered {
                ReferenceDate(day: reference.day, inSky: true, action: book.dropReference)
                    .padding(.top, 32)
            }
        }
        .disabled(panel != nil || book.busy || book.returning || book.notice != nil || covered)
        .task(id: needsHours) {
            if needsHours { try? await book.loadCloudHours() }
        }
    }

    private func randomEntry() {
        if publicDesk { lock.requestReview(.random) }
        else if let day = book.days.dropFirst().randomElement() ?? book.days.first { book.requestRead(day) }
        else { hint = true }
    }

    private func resume(refresh: Bool = true) {
        guard !publicDesk, phase == .active, !covered else { return }
        Task {
            if refresh {
                if book.writing { await book.flush() }
                do { try await book.refresh() } catch { book.notice = error.localizedDescription }
            }
            if book.watchesSharedFolder { await book.syncFolder() }
        }
    }
}
