import DiaryDomain
import SwiftUI
import UniformTypeIdentifiers

struct DiaryApp: App {
    nonisolated static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "此间集"
    @NSApplicationDelegateAdaptor(DesktopLifecycle.self) private var lifecycle
    @State private var library = DesktopLibrary()

    init() {
        Task.detached(priority: .userInitiated) { await JournalFace.prepare([.kai, .current]) }
    }

    var body: some Scene {
        WindowGroup(Self.displayName, id: "diary") {
            DesktopWindow(library: library)
                .scrollIndicators(.never)
                .environment(library.lock)
                .environment(\.locale, Locale(identifier: "zh-Hans"))
                .tint(WritingInk.gold)
                .frame(minWidth: 410, minHeight: 460)
                .onAppear { lifecycle.library = library }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 758)
        .windowResizability(.contentMinSize)
        .commands { DesktopCommands() }
    }
}

private struct DesktopWindow: View {
    let library: DesktopLibrary
    @State private var book = DesktopBook()
    @State private var unlockingRevision: Int?
    @Environment(\.colorScheme) private var system
    private var lock: PrivacyLock { library.lock }
    private var visible: Bool { book.desk == nil ? !lock.covered : book.currentDesk != nil && !lock.concealed }

    var body: some View {
        ZStack {
            WritingInk.paper.ignoresSafeArea()
                .environment(\.colorScheme, (library.themes.current ?? .whiteNebula).isDaylight ? .light : .dark)
            if let desk = book.currentDesk, let entry = book.deskPage {
                DesktopSpread(book: book, store: desk, entry: entry, active: visible)
                    .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
                    .privacySensitive()
            } else if lock.showsUnlockPanel(submitting: unlockingRevision) {
                CredentialPanel(initial: .unlock, notice: lock.unlockNotice, retryIn: lock.waitSeconds,
                                submitting: $unlockingRevision)
                    .id(lock.revision)
                    .safeAreaInset(edge: .bottom) {
                        if book.needsUnlockToClose {
                            Text("暂时无法关闭此窗口。解锁后可重试。").font(.callout).padding()
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if lock.writingKey != nil, library.writer == nil {
                            Button { book.compose(in: library, locked: true) } label: { SkySymbol.quill }
                                .buttonStyle(.plain).accessibilityLabel("只写此刻").padding(34)
                        }
                    }
                    .opacity(lock.concealed ? 0 : 1).allowsHitTesting(!lock.concealed).accessibilityHidden(lock.concealed)
            } else if library.interrupted && lock.status != .unavailable {
                VStack(spacing: 20) {
                    Text("上次加密中断，原件仍在本机。")
                    Button("继续加密") { Task { await library.resolve(encrypt: true) } }
                    Button("保留原库") { Task { await library.resolve(encrypt: false) } }
                    if let failure = library.failure { Text(failure) }
                }.padding(34)
            } else if let problem = library.failure ?? (lock.status == .unavailable ? "请重新打开日记库，以确认当前的应用锁设置。" : nil) {
                VStack(spacing: 18) {
                    Text(problem).textSelection(.enabled)
                    Button("重试") { Task { await library.open() } }
                }.padding(36)
            } else if let store = library.store, lock.status == .open {
                DesktopSurface(book: book, library: library, store: store)
                    .accessibilityElement(children: .contain)
                    .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
                    .privacySensitive()
                    .environment(\.colorScheme, (library.themes.current ?? .whiteNebula).isDaylight ? .light : .dark)
            }
        }
        .foregroundStyle(WritingInk.moon)
        .focusEffectDisabled()
        .modifier(DesktopWindowFrame(book: book))
        .focusedSceneValue(\.desktopBook, visible ? book : nil)
        .onAppear { library.attach(book) }
        .onDisappear { library.detach(book) }
        .task(id: lock.status) {
            if lock.status == .starting || lock.status == .open { await library.open() }
        }
        .onChange(of: system, initial: true) { _, value in
            library.themes.observe(dark: value == .dark, first: library.themes.current == nil)
        }
        .onChange(of: library.sync?.link) { library.watchFolder() }
        .onChange(of: lock.covered) { _, covered in
            if !covered && library.writer === book { Task { await book.flush() } }
        }
        .modifier(DesktopPanels(book: book, library: library, active: visible))
    }
}

private struct DesktopSurface: View {
    @Bindable var book: DesktopBook
    let library: DesktopLibrary
    let store: JournalStore
    @State private var appeared = false
    @State private var paintedTheme: SkyTheme?
    @AppStorage("fingerGlow") private var fingerGlow = true
    @Environment(\.accessibilityReduceMotion) private var quiet
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var theme: SkyTheme { library.themes.current ?? .whiteNebula }
    private var covered: Bool { book.page != nil || book.peek != nil || book.searching }
    private var atSky: Bool { book.page == nil && !book.searching }
    private var readable: Bool { !library.lock.covered }

    private var sky: DesktopSky {
        let browse: ((Int) -> Void)?
        if book.choosingTheme { browse = { library.themes.browse($0) } }
        else { browse = nil }
        return DesktopSky(days: library.days, focus: book.focus, theme: theme, fingerGlow: fingerGlow, cloudHours: library.hours,
                          history: readable ? library.history : nil,
                          active: atSky && !book.menu && book.sheet == nil && readable, limited: library.limited,
                          level: $book.level, onRead: { book.read($0, in: store) },
                          onCancelRead: book.cancelOpening,
                          onPreview: { book.preview($0, in: store) },
                          onPin: { book.pin($0, in: store) },
                          onCompose: { book.compose(in: library) },
                          onBlank: {
                              if book.choosingTheme { book.choosingTheme = false }
                              else { book.menu.toggle() }
                          },
                          onReady: { displayed in
                              paintedTheme = displayed
                              if !appeared { appeared = true; library.maintain() }
                          },
                          onBrowse: browse)
    }

    var body: some View {
        ZStack {
            sky
                .ignoresSafeArea()
                .blur(radius: !solid && covered ? (theme.isDaylight ? 8 : 12) : 0, opaque: true)
                .opacity(appeared ? 1 : 0)
                .accessibilityHidden(covered || book.menu || book.choosingTheme)
            PaperVeil()
                .opacity(covered ? 1 : 0)
                .ignoresSafeArea().allowsHitTesting(false)
            if let entry = book.page ?? book.peek {
                DesktopSpread(book: book, store: store, entry: entry, active: readable, preview: book.page == nil)
                    .allowsHitTesting(book.page != nil)
                    .accessibilityHidden(book.page == nil)
                    .transition(.opacity)
            } else if book.searching {
                DesktopSearch(book: book, store: store, revision: library.revision)
                    .transition(.opacity)
            } else if book.choosingTheme {
                DesktopThemes(themes: library.themes, painted: paintedTheme ?? theme,
                              settings: { book.present(.settings) }, close: { book.choosingTheme = false })
                    .transition(.opacity)
            } else {
                if let reference = book.reference, !book.menu {
                    Button { book.unpin() } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: reference.day.description).font(.custom("Georgia", size: 13))
                            Image(systemName: "pin.slash").font(.system(size: 12, weight: .light))
                        }.padding(.horizontal, 16).padding(.vertical, 11).modifier(WritingGlass(shape: Capsule()))
                    }
                    .buttonStyle(.plain).help("收起参照页").padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                if book.menu { menu.transition(.opacity) }
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: quiet ? 0.11 : 0.32), value: appeared)
        .animation(.easeInOut(duration: quiet ? 0.1 : 0.36), value: covered)
        .animation(.easeOut(duration: 0.18), value: book.menu)
        .animation(.easeInOut(duration: quiet ? 0.12 : 0.26), value: book.choosingTheme)
        .task(id: theme) { if theme == .cloudDream { await library.loadHours() } }
        .dropDestination(for: URL.self) { urls, _ in
            guard book.editing, book.sheet == nil, readable, !urls.isEmpty else { return false }
            return book.importPhotos(urls) != nil
        }
    }

    @ViewBuilder private func mark(_ day: DaylightSymbol, _ night: SkySymbol) -> some View {
        if theme.isDaylight { day } else { night }
    }

    private var menu: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { book.menu = false }
            HStack(spacing: 10) {
                Button { book.showThemes() } label: { mark(.planet, .planet) }
                    .help("选择主题 ⇧⌘T").accessibilityLabel("选择主题")
                Button { book.searchHistory() } label: { mark(.lens, .lens) }
                    .help("检索 ⌘F").accessibilityLabel("检索")
                Button {
                    if let day = library.days.dropFirst().randomElement() ?? library.days.first {
                        book.read(day, in: store)
                    }
                } label: { mark(.crossing, .crossing) }
                    .help("随机回看").accessibilityLabel("随机回看")
                    .disabled(library.days.isEmpty)
                Button { book.compose(in: library) } label: { SkySymbol.quill }
                    .help("写下此刻 ⌘N").accessibilityLabel("写下此刻")
            }
            .buttonStyle(JournalButtonStyle(resting: 0.92, disc: false))
            .shadow(color: .brown.opacity(theme.isDaylight ? 0.36 : 0), radius: 1, y: 0.5)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .modifier(WritingGlass(shape: Capsule()))
            .overlay(alignment: .top) {
                let today = Day(.now)
                if library.history.visited != today, let day = today.pastYears(in: library.days).first {
                    Button("那年今日") { book.read(day, in: store, anniversary: today) }
                        .font(Font(JournalFace.kai.font(19))).tracking(2).buttonStyle(.plain)
                        .foregroundStyle(WritingInk.moon).padding(10).offset(y: -54)
                        .accessibilityIdentifier("sky.revisit")
                }
            }
            .padding(.bottom, 42)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}
