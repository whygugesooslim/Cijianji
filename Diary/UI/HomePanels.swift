import DiaryDomain
import SwiftUI

enum HomePanel { case themes(ScenePortraits), settings, search(SkyBookmark?, returningTo: Day? = nil) }

private enum Destination: Hashable {
    case settings, fonts, lock, folder, backup, repair, export, storage(LibraryUsage)

    var needsAuthorization: Bool {
        switch self {
        case .lock, .folder, .backup, .repair: true
        default: false
        }
    }
}

extension EnvironmentValues {
    @Entry var measuringDrawer = false
    @Entry var drawerHasKeyboard = false
}

private let panelSurface = Color(uiColor: WritingInk.pair(0xf6f4f1, 0.069, 0.081, 0.10))
private let handleHeight: CGFloat = 16

struct DrawerHandle: View {
    var body: some View {
        Capsule().fill(.secondary.opacity(0.58))
            .frame(width: 48, height: 5)
            .frame(height: handleHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The dimmer and geometry stay at screen size. Only the fitted drawer travels.
struct HomePanels: View {
    @Binding var panel: HomePanel?
    @Binding var fingerGlow: Bool
    let book: Notebook
    let readyTheme: SkyTheme?
    @Environment(ThemePreferences.self) private var themes
    @State private var pendingDismiss: SkyTheme?
    @State private var closing = false
    @State private var openingResult: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { box in
            let entry: AnyTransition = reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
            ZStack(alignment: .bottom) {
                if let panel {
                    switch panel {
                    case .themes(let portraits):
                        ThemePanel(fingerGlow: $fingerGlow, book: book, portraits: portraits, size: box.size, dismiss: dismiss)
                            .onAppear { DiaryImages.trim(keeping: [], aggressive: true) }
                            .transition(.opacity)
                    case .settings:
                        ThemePanel(fingerGlow: $fingerGlow, book: book, portraits: nil, size: box.size, dismiss: dismiss)
                            .transition(entry)
                    case .search(let bookmark, let year):
                        Color.black.opacity(SkyPlatform.largeScreen ? 0.075 : 0.32)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { dismiss() }
                            .accessibilityHidden(true)
                            .transition(.opacity)
                        SearchPanel(store: book.store, revision: { book.libraryRevision }, size: box.size,
                                    days: book.days, pastYears: book.pastYears, returningTo: year,
                                    dismiss: dismiss, cancelOpen: cancelOpen,
                                    open: { openResult($0.id, late: $0.late) },
                                    revisit: { day in
                                        openResult(day, revisit: .init(source: .search, today: book.window.today,
                                                                       bookmark: bookmark))
                                    })
                        .transition(SkyPlatform.largeScreen ? .opacity : entry)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .animation(slide, value: panel != nil && !closing)
            .overlay {
                if closing {
                    Color.clear.ignoresSafeArea().contentShape(Rectangle())
                        .onTapGesture { }.accessibilityHidden(true)
                }
            }
        }
        .allowsHitTesting(panel != nil || closing)
        .onDisappear(perform: cancelOpen)
        .onChange(of: panel == nil) { _, hidden in
            if hidden {
                book.releaseSettings()
                cancelOpen()
            }
        }
        .onChange(of: readyTheme) { _, painted in
            if let pendingDismiss, pendingDismiss == painted, case .themes = panel { dismiss() }
        }
        .onChange(of: themes.current) { _, current in
            if pendingDismiss != current { pendingDismiss = nil }
        }
    }

    private func openResult(_ day: Day, late: Bool = false, revisit: Notebook.Revisit? = nil) {
        cancelOpen()
        openingResult = Task {
            do {
                try await book.read(day, late: late, revisit: revisit)
                guard !Task.isCancelled else { return }
                resultOpened()
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                book.reportReadFailure(error, day: day, late: late, revisit: revisit) {
                    if book.page?.day == day { resultOpened() }
                }
            }
        }
    }

    private func resultOpened() {
        // The mounted page now owns any offer to read without images.
        openingResult = nil
        dismiss()
    }

    private func cancelOpen() {
        guard let task = openingResult else { return }
        task.cancel()
        openingResult = nil
        // A text-only retry runs in Notebook. A shortcut replacing the
        // drawer already cancelled it and may have started its own read.
        if case .search = panel { book.cancelRead() }
    }

    private var slide: Animation { reduceMotion ? .easeOut(duration: 0.14) : .smooth(duration: 0.36) }

    private func dismiss() {
        guard !closing, panel != nil else { return }
        if case .themes = panel, let theme = themes.current, theme != readyTheme {
            pendingDismiss = theme
            return
        }
        pendingDismiss = nil
        cancelOpen()
        book.endEditing()
        closing = true
        withAnimation(slide, completionCriteria: .removed) {
            panel = nil
        } completion: { closing = false }
    }
}

private struct BottomDrawer<Content: View>: View {
    let size: CGSize
    let preferredHeight: CGFloat
    var compactLimit: CGFloat?
    var handleTarget: CGFloat = 48
    var shortReveal = false
    var preserveFormHeight = false
    let dismiss: () -> Void
    let escape: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var expanded = false
    @State private var unobscuredHeight: CGFloat = 0
    @State private var restingHeight: CGFloat = 0
    @GestureState private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Keep the form's original footprint when its inner spacing contracts.
        // A password bar can appear after focus moves to the second field.
        let editing = preserveFormHeight && size.height < unobscuredHeight
        let requested = editing ? max(restingHeight, preferredHeight) : preferredHeight
        let natural = min(size.height, requested)
        let fitted = typeSize.isAccessibilitySize ? natural : min(natural, compactLimit ?? natural)
        let height = expanded ? natural : fitted
        // A single line should clear the keyboard early, then settle gently.
        // Longer moves keep the original spring and its interruption behavior.
        let resize = shortReveal ? Animation.timingCurve(0.24, 0.92, 0.3, 1, duration: 0.15) : .smooth(duration: 0.42)
        let stretch = reduceMotion ? 0 : min(12, max(0, -drag * 0.09))
        let ceiling = min(size.height, natural + stretch)
        let rim = UnevenRoundedRectangle(topLeadingRadius: 34, topTrailingRadius: 34)
        VStack(spacing: 0) {
            DrawerHandle()
            content()
                .environment(\.drawerHasKeyboard, editing)
        }
        .frame(maxWidth: .infinity)
        .frame(height: min(ceiling, max(fitted, height - drag)), alignment: .top)
        .clipShape(rim)
        .background(alignment: .top) {
            // Keep the backing at full height while the form and the keyboard
            // travel on independent curves, including an interactive dismissal.
            rim.fill(panelSurface)
                .frame(height: max(size.height, unobscuredHeight) + 60)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            Color.clear.frame(width: min(170, size.width * 0.46), height: handleTarget)
                .contentShape(Rectangle()).gesture(pull(canExpand: natural > fitted))
                .accessibilityHidden(true)
        }
        .offset(y: max(0, drag - (height - fitted)))
        .animation(reduceMotion ? nil : resize, value: editing ? requested : height)
        .animation(reduceMotion || drag != 0 ? nil : .smooth(duration: 0.23), value: drag == 0)
        .onChange(of: size.height, initial: true) { _, available in
            if available > unobscuredHeight { unobscuredHeight = available }
        }
        .onChange(of: preferredHeight, initial: true) { _, value in
            if preserveFormHeight && !editing { restingHeight = value }
        }
        .onChange(of: natural > fitted) { _, canExpand in
            if !canExpand { expanded = false }
        }
        .accessibilityAction(.escape) { escape() }
    }

    private func pull(canExpand: Bool) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.disablesAnimations = true
                state = value.translation.height
            }
            .onEnded { value in
                if value.translation.height > 70 || value.predictedEndTranslation.height > 150 {
                    if canExpand && expanded { expanded = false } else { dismiss() }
                } else if canExpand && value.translation.height < -36 { expanded = true }
            }
    }
}

// Switching two secure fields can drop the password bar from the reported
// keyboard frame and put it straight back, with zero animation. Reserve its
// space only for that exact resize. Use a delta, never a screen-space origin.
struct CredentialKeyboard {
    private var held: (size: CGSize, expectedHeight: CGFloat)?

    mutating func change(from begin: CGRect, to end: CGRect, duration: Double, available: CGSize) {
        guard duration == 0, begin.minX == end.minX, begin.width == end.width,
              begin.maxY == end.maxY, end.height > 0 else {
            held = nil
            return
        }
        let drop = begin.height - end.height
        guard drop != 0 else { return }
        // A change larger than a single control row is a different layout,
        // for example when a hardware keyboard is connected.
        held = drop > 0 && drop <= 44 ? (available, available.height + drop) : nil
    }

    func fit(_ size: CGSize) -> CGSize {
        guard let held, size.width == held.size.width,
              abs(size.height - held.expectedHeight) < 0.5 else { return size }
        return held.size
    }
}

private struct ThemePanel: View {
    @Environment(ThemePreferences.self) private var preferences
    @Binding var fingerGlow: Bool
    let book: Notebook
    let portraits: ScenePortraits?
    let size: CGSize
    let dismiss: () -> Void

    @State private var openedFromSelector = false
    private var inSettings: Bool { portraits == nil || openedFromSelector }
    @State private var keyboard = CredentialKeyboard()
    @State private var path = [Destination]()
    @State private var repairedUsage: LibraryUsage?
    @State private var sizes: [Destination: CGFloat] = [:]
    @State private var initialSizes: [Destination: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.diaryResourcesLimited) private var limited
    @Environment(PrivacyLock.self) private var lock

    // Keep only heights. Measure a single lightweight form at a time, while
    // its parent is visible. The empty storage form never scans the library.
    private var measurement: Destination? {
        guard path.isEmpty, !lock.covered || (book.store.writing != nil && !lock.concealed) else { return nil }
        guard !limited else { return nil }
        let candidates: [Destination] = inSettings ? (book.store.writing == nil ? [.lock, .fonts, .folder, .backup, .export, .storage(LibraryUsage())] : [.fonts]) : [.settings]
        return candidates.first { initialSizes[$0] == nil }
    }

    var body: some View {
        let available = keyboard.fit(size)
        let settingsHeight = min(available.height, (sizes[.settings] ?? initialSizes[.settings] ?? 0) + handleHeight)
        let limit = path.last == .export ? max(560, settingsHeight) : nil
        ZStack(alignment: .bottom) {
            // A direct visit keeps the live sky underneath and never loads a selector.
            if let portraits {
                ThemeSelector(initial: preferences.current ?? .nebula, first: false, portraits: portraits,
                              controlsHidden: inSettings,
                              settings: { withAnimation(slide) { openedFromSelector = true } },
                              dismiss: dismiss, apply: preferences.choose)
                    .allowsHitTesting(!inSettings)
                    .accessibilityHidden(inSettings)
            }
            if inSettings {
                Color.black.opacity(0.24)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { closeSettings() }
                    .accessibilityHidden(true)
                    .zIndex(1)
                    .transition(.opacity)
                BottomDrawer(size: available, preferredHeight: contentHeight, compactLimit: limit,
                             preserveFormHeight: path.last == .lock, dismiss: closeSettings, escape: back) {
                    SettingsHost(content: settings)
                        .frame(minHeight: max(0, settingsHeight - handleHeight), alignment: .top)
                }
                .padding(.bottom, size.height - available.height)
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                    guard path.last == .backup || path.last == .repair || path.last == .lock,
                          let info = note.userInfo,
                          let begin = info[UIResponder.keyboardFrameBeginUserInfoKey] as? CGRect,
                          let end = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                          let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }
                    keyboard.change(from: begin, to: end, duration: duration, available: size)
                }
                // A removing sibling at the default Z position would slip
                // behind the opaque sky on its first frame.
                .zIndex(2)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
        .background {
            if let screen = measurement {
                SettingsHost(content: NavigationStack { page(screen, measuring: true) })
                    .environment(\.measuringDrawer, true)
                    .id(screen)
                    .frame(width: size.width, height: size.height)
                    .frame(width: 0, height: 0).clipped()
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .transaction { $0.disablesAnimations = true }
            }
        }
        .onChange(of: path) { _, current in
            if !current.contains(where: \.needsAuthorization) { book.releaseSettings() }
            keyboard = CredentialKeyboard()
            sizes = sizes.filter { $0.key == .settings || current.contains($0.key) }
        }
        .onChange(of: size.width) { initialSizes.removeAll(); keyboard = CredentialKeyboard() }
        .onChange(of: typeSize) { initialSizes.removeAll() }
        .onChange(of: lock.enabled) { initialSizes[.lock] = nil; initialSizes[.backup] = nil }
        .onChange(of: lock.hasRecoveryKey) { initialSizes[.backup] = nil }
        .onChange(of: book.sync.link) { initialSizes[.folder] = nil }
        .onChange(of: book.days.isEmpty) { initialSizes[.export] = nil }
    }

    private var slide: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .smooth(duration: 0.36)
    }

    private var navigation: Binding<[Destination]> {
        Binding(get: { path }, set: { next in
            guard next.last?.needsAuthorization != true || book.claimSettings() else { return }
            path = next
        })
    }

    private var settings: some View {
        NavigationStack(path: navigation) {
            page(.settings)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: back) { Image(systemName: "chevron.backward") }
                            .accessibilityLabel("返回主题")
                            .accessibilityIdentifier("settings.back")
                    }
                }
                .navigationDestination(for: Destination.self) { screen in
                    if !screen.needsAuthorization || book.ownsSettings { page(screen) }
                }
        }
    }

    private func back() {
        if path.isEmpty { closeSettings() }
        else { path.removeLast() }
    }

    private func closeSettings() {
        guard inSettings else { return }
        book.endEditing()
        guard portraits != nil else { dismiss(); return }
        withAnimation(slide, completionCriteria: .removed) {
            openedFromSelector = false
        } completion: {
            if !inSettings { path = [] }
        }
    }

    private var contentHeight: CGFloat {
        let target = path.last ?? .settings
        let template: Destination
        if case .storage = target { template = .storage(LibraryUsage()) } else { template = target }
        if let measured = sizes[target] ?? initialSizes[template] ?? sizes[.settings] ?? initialSizes[.settings] {
            return measured + handleHeight
        }
        return min(size.height, 565)
    }

    private func page(_ screen: Destination, measuring: Bool = false) -> some View {
        Group {
            switch screen {
            case .settings: SettingsPanel(book: book, fingerGlow: $fingerGlow) {
                repairedUsage = nil
                path.append(.storage($0))
            }
            case .storage(let usage): StoragePanel(usage: repairedUsage ?? usage, store: book.store)
            case .repair: BackupPanel(book: book, repaired: { repairedUsage = $0 })
            case .fonts: FontPanel()
            case .lock: LockSettingsView()
            case .folder: FolderSyncPanel(book: book)
            case .backup: BackupPanel(book: book)
            case .export: ExportPanel(book: book)
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .contentMargins(.bottom, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        // Let the navigation bar see the same surface as the handle and form.
        // A separate opaque toolbar background runs its own appearance animation.
        .background(panelSurface)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            guard geometry.contentInsets.top > 0, geometry.contentSize.height > 0 else { return 0 }
            return ceil(geometry.contentSize.height + geometry.contentInsets.top)
        } action: { _, measured in
            guard measured > 0 else { return }
            if measuring {
                guard measurement == screen else { return }
                initialSizes[screen] = measured
            } else if screen == .settings || path.contains(screen) {
                sizes[screen] = measured
            }
        }
    }
}

// NavigationStack otherwise recolours the status bar above the drawer.
// Keep the system appearance inside it, and the painted sky above it.
private struct SettingsHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    final class Controller: UIHostingController<AnyView> {
        override var childForStatusBarStyle: UIViewController? { nil }
        override var preferredStatusBarStyle: UIStatusBarStyle {
            viewIfLoaded?.window?.overrideUserInterfaceStyle == .dark ? .lightContent : .darkContent
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let host = Controller(rootView: AnyView(content.environment(\.self, context.environment)))
        host.safeAreaRegions = []
        host.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ host: Controller, context: Context) {
        // Secure fields borrow their keyboard style from the UIKit host.
        let style: UIUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        if host.overrideUserInterfaceStyle != style { host.overrideUserInterfaceStyle = style }
        host.rootView = AnyView(content.environment(\.self, context.environment))
    }
}

private struct SettingsPanel: View {
    let book: Notebook
    @Binding var fingerGlow: Bool
    let showStorage: (LibraryUsage) -> Void
    @State private var inspecting = false
    @State private var showInspectionHint = false
    @Environment(\.measuringDrawer) private var measuring
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace
    @Environment(PrivacyLock.self) private var lock
    @Environment(ThemePreferences.self) private var themes

    var body: some View {
        @Bindable var themes = themes
        Form {
            Section {
                Toggle("跟随系统切换主题", isOn: $themes.follows)
                    .accessibilityIdentifier("settings.followTheme")
                Toggle("每次随机", isOn: $themes.shuffle)
                    .disabled(!themes.follows)
                    .accessibilityIdentifier("settings.shuffleThemes")
            } footer: {
                Text(!themes.follows ? "保持当前主题，随时可以横滑或点选换景。" :
                     themes.shuffle ? "系统切换深浅色时，从对应的三款主题中随机选一款。" :
                     "深浅色分别记住上次手选的主题，未选过时随机选择。")
            }
            Section {
                if book.store.writing == nil {
                    NavigationLink(value: Destination.lock) {
                        LabeledContent("应用锁", value: lock.enabled ? "开启" : "关闭")
                    }
                    .accessibilityIdentifier("settings.lock")
                }
                Toggle("光尘汇聚", isOn: $fingerGlow)
                    .accessibilityIdentifier("settings.fingerGlow")
                NavigationLink(value: Destination.fonts) {
                    LabeledContent("正文字体", value: face.title)
                }
                .accessibilityIdentifier("settings.fonts")
            }
            if book.store.writing != nil {
                Section {
                    Button("解锁日记设置") { lock.requestReview(.settings) }
                        .accessibilityIdentifier("settings.unlock")
                } footer: {
                    Text("解锁后可管理应用锁、同步、备份与本机储存空间。")
                }
            } else {
                Section {
                    NavigationLink(value: Destination.folder) {
                        LabeledContent("文件夹同步", value: book.sync.enabled ? "已开启" : "关闭")
                    }
                    .accessibilityIdentifier("settings.folder")
                    .task {
                        if !measuring { await book.sync.prepareKeyOptions() }
                    }
                    NavigationLink("加密备份与恢复", value: Destination.backup)
                        .accessibilityIdentifier("settings.backup")
                    NavigationLink("导出日记", value: Destination.export)
                        .accessibilityIdentifier("settings.export")
                    Button { inspecting.toggle() } label: {
                        HStack {
                            Text("本机储存空间")
                            Spacer()
                            if inspecting && showInspectionHint {
                                Text("正在统计，轻点取消").font(.footnote).foregroundStyle(.secondary)
                            } else {
                                Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.storage")
                    .task(id: inspecting) {
                        showInspectionHint = false
                        guard inspecting else { return }
                        do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
                        showInspectionHint = true
                    }
                    .task(id: inspecting) {
                        guard inspecting else { return }
                        defer { if !Task.isCancelled { inspecting = false } }
                        do {
                            let usage = try await book.store.storageUsage()
                            guard !Task.isCancelled, !lock.covered else { return }
                            showStorage(usage)
                        } catch {
                            if !Task.isCancelled { book.notice = error.localizedDescription }
                        }
                    }
                    .onChange(of: lock.covered) { _, covered in if covered { inspecting = false } }
                    .onDisappear { inspecting = false }
                } footer: {
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(verbatim: "\(DiaryApp.displayName)　\(version)")
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("settings.version")
                    }
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task(priority: .utility) {
            if !measuring { await JournalFace.prepare([.kai, .song]) }
        }
    }
}

private struct StoragePanel: View {
    let usage: LibraryUsage
    let store: JournalStore
    @Environment(PrivacyLock.self) private var lock
    @State private var memory = DiaryImages.cachedBytes
    @State private var progress = Progress(totalUnitCount: -1)
    @State private var operation: Task<Void, Never>?
    @State private var showProgress = false
    @State private var message: String?
    @State private var check: LibraryCheck?

    var body: some View {
        Form {
            Section {
                LabeledContent("正文和索引", value: LibraryUsage.label(usage.journal))
                LabeledContent("照片", value: LibraryUsage.label(usage.photos))
                LabeledContent("录音", value: LibraryUsage.label(usage.recordings))
                LabeledContent("手绘", value: LibraryUsage.label(usage.drawings))
                if usage.other > 0 { LabeledContent("其他附件", value: LibraryUsage.label(usage.other)) }
                LabeledContent("合计", value: LibraryUsage.label(usage.total))
                    .accessibilityIdentifier("storage.total")
            } footer: {
                Text("按本机文件大小统计，包含加密开销。多处引用的同一份原件只计算一次。")
                if usage.incomplete { Text("部分内容无法统计。可检查完整性，原件会保留在本机。") }
                if usage.missing > 0 { Text("有 \(usage.missing) 份附件在本机找不到，未计入合计。") }
            }
            Section {
                LabeledContent("阅读图片缓存", value: LibraryUsage.label(UInt64(memory)))
                if memory > 0 {
                    Button("清除图片缓存") {
                        DiaryImages.purgeAll()
                        memory = DiaryImages.cachedBytes
                    }
                }
            } footer: {
                Text("图片缓存仅占用运行内存，离开阅读页后会逐步释放。原件保留在本机，离线也能查看。")
            }
            Section {
                Button {
                    if operation != nil { cancel() } else { inspect() }
                } label: {
                    HStack {
                        Text(showProgress ? "取消检查" : "检查完整性")
                        Spacer()
                        if showProgress {
                            ProgressView(progress).progressViewStyle(.circular).controlSize(.small)
                        }
                    }
                }
                .accessibilityIdentifier("storage.check")
                if (check?.missing ?? usage.missing) > 0 {
                    NavigationLink("补回缺失附件", value: Destination.repair)
                        .accessibilityIdentifier("storage.repair")
                        .disabled(operation != nil)
                }
            } footer: {
                Text("检查日记库和原件是否可读，核对已有的文件长度和摘要。加密附件会逐块校验。")
            }
        }
        .navigationTitle("本机储存空间")
        .navigationBarTitleDisplayMode(.inline)
        .alert("完整性检查", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        } message: { Text(message ?? "") }
        .task(id: operation != nil) {
            guard operation != nil else { showProgress = false; return }
            do { try await Task.sleep(for: FilePickerTiming.progressDelay) } catch { return }
            showProgress = true
        }
        .onChange(of: usage) { check = nil }
        .onChange(of: lock.revision) { cancel(); message = nil }
        .onDisappear { cancel() }
    }

    private func inspect() {
        progress = Progress(totalUnitCount: -1)
        operation = Task {
            defer { operation = nil }
            do {
                let result = try await store.checkLibrary(progress: progress)
                guard !Task.isCancelled else { return }
                check = result
                message = result.message
            } catch is CancellationError {}
            catch {
                guard !Task.isCancelled else { return }
                switch error {
                case JournalFailure.invalid:
                    message = "日记库或原件目录未通过检查。原件已保留，请保管好已有备份。"
                case JournalFailure.busy:
                    message = "日记库正在更新，请稍后重新检查。"
                default:
                    message = "检查未完成。请在日记库可用时重试，原件已保留。"
                }
            }
        }
    }

    private func cancel() {
        operation?.cancel()
        progress.cancel()
    }
}

private struct FontPanel: View {
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17

    var body: some View {
        Form {
            ForEach(JournalFace.allCases, id: \.self) { option in
                Button {
                    face = option
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(option.title).font(.caption).foregroundStyle(face == option ? Color(uiColor: .diaryAccent) : .secondary)
                            Text("到家时雨停了，窗子还开着。")
                                .font(Font(option.font(size))).foregroundStyle(Color(uiColor: InkTone.ivory.color))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.tint)
                            .opacity(face == option ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(face == option ? .isSelected : [])
                .accessibilityIdentifier("font." + option.rawValue)
            }
        }
        .navigationTitle("正文字体")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SearchPanel: View {
    let store: JournalStore
    // After a suspension, check the library itself even before SwiftUI replaces this view.
    let revision: () -> Int
    let size: CGSize
    let days: [Day]
    let pastYears: [Day]
    let returningTo: Day?
    let dismiss: () -> Void
    let cancelOpen: () -> Void
    let open: (Match) -> Void
    let revisit: (Day) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 72
    @ScaledMetric(relativeTo: .body) private var inputHeight: CGFloat = 44
    @State private var query = ""
    @State private var filter = MediaFilter.all
    @State private var dates: ClosedRange<Day>?
    @State private var picker: SearchDatePicker.Options?
    @State private var composing = false
    @State private var firstQuery = true
    @State private var shortReveal = false
    @State private var resolved: SearchRequest?
    @State private var searching: SearchRequest?
    @State private var matches: [Match] = []
    @State private var error: String?

    private var selection: SearchRequest? {
        SearchRequest(term: query, filter: filter, dates: dates, revision: revision(), access: store.media.session.openID)
    }
    private var request: SearchRequest? {
        phase == .active && !lock.covered && !composing ? selection : nil
    }
    private var current: Bool { resolved != nil && resolved == request }
    private var notice: String? {
        guard current else { return searching != nil && searching == request ? "正在检索…" : nil }
        return error ?? (matches.isEmpty ? "没有找到" : nil)
    }

    private func toggleDates() {
        cancelOpen()
        picker = picker == nil ? .init(days: days, selection: dates) : nil
    }

    private var calendar: some View {
        Button(action: toggleDates) {
            Image(systemName: "calendar").font(.system(size: 19, weight: .regular))
                .foregroundStyle(dates != nil || picker != nil ? WritingInk.gold : WritingInk.moon)
        }
        .buttonStyle(JournalButtonStyle(resting: dates == nil && picker == nil ? 0.68 : 1, disc: false))
        .accessibilityLabel(picker == nil ? "按日期筛选" : "收起日期选择")
        .accessibilityValue(dates.map(SearchDatePicker.title) ?? "全部日期")
        .accessibilityIdentifier("search.dates")
    }

    @ViewBuilder private var actions: some View {
        if !days.isEmpty || dates != nil || picker != nil { calendar }
        Button(action: dismiss) { JournalGlyph.close }
            .buttonStyle(JournalButtonStyle(resting: 0.75, disc: !SkyPlatform.largeScreen))
            .accessibilityLabel("关闭检索")
            .accessibilityIdentifier("search.close")
    }

    // Keep the field mounted when the keyboard, rotation or split view
    // changes the available width. Results grow down from a stable top edge.
    @ViewBuilder private func surface<Content: View>(height: CGFloat, @ViewBuilder content: @escaping () -> Content) -> some View {
        if SkyPlatform.largeScreen {
            let top = min(132, max(4, (size.height - 320) * 0.24))
            let gap = min(32, max(0, (size.width - 420) / 4))
            let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
            VStack(spacing: 0) { content() }
                .padding(.vertical, 10)
                .frame(maxWidth: 804)
                .frame(height: min(height + 20, max(0, size.height - top - 6)), alignment: .top)
                .clipShape(shape)
                .background {
                    if !opaque { shape.fill(.ultraThinMaterial) }
                    shape.fill(WritingInk.paper.opacity(opaque ? 1 : 0.37))
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: height)
                .padding(.horizontal, gap)
                .padding(.top, top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, dismiss)
        } else {
            BottomDrawer(size: size, preferredHeight: height + handleHeight, compactLimit: 490, handleTarget: 24,
                         shortReveal: shortReveal, dismiss: dismiss, escape: dismiss, content: content)
        }
    }

    var body: some View {
        let wide = SkyPlatform.largeScreen && size.width >= 760 && typeSize <= .xLarge
        let horizontal = SkyPlatform.largeScreen && size.width >= 650 && typeSize <= .xxLarge
        let bar = max(44, inputHeight)
        let showing = selection?.empty == false
        let dateHeight: CGFloat = picker == nil ? (dates == nil ? 0 : 44) : SearchDatePicker.height
        // Retain the last resolved height across edits, including an empty
        // search. Shrinking to the field and opening again hides the first hit.
        let rows = !showing || (resolved == nil && notice == nil) ? 0 : max(1, matches.count)
        let first = request?.empty == true && picker == nil ? pastYears.first : nil
        let lines = SkyPlatform.largeScreen ? (size.width < 620 ? 3 : 2) : 1
        let height = rowHeight * (horizontal ? 1 : 1 + 0.30 * CGFloat(lines - 1))
        let extra = first != nil ? max(48, bar) : height * CGFloat(rows)
        let controlGap: CGFloat = 6
        let natural = bar + (wide ? 10 : 60) + dateHeight + extra
        let controls = wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: controlGap))
        let row = horizontal ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 21))
                             : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
        surface(height: natural) {
            VStack(spacing: 0) {
                // The drawer owns one continuous surface. An opaque backing on
                // either row cuts the neighbouring glass shadow in a straight line.
                controls {
                    HStack(spacing: 6) {
                        SearchInput(text: $query, composing: $composing)
                            .frame(height: bar)
                            .overlay(alignment: .bottom) { if SkyPlatform.largeScreen { SearchRule() } }
                            .accessibilityHint("空格分隔多个词，减号排除，双引号查原词")
                        if !wide { actions }
                    }
                    .frame(height: bar)
                    GlassSegments(name: "按媒体筛选", options: MediaFilter.allCases,
                                  selected: filter, underline: SkyPlatform.largeScreen, title: \.title) { filter = $0 }
                        .frame(maxWidth: wide ? 262 : (SkyPlatform.largeScreen ? 408 : .infinity))
                    if wide { HStack(spacing: 6) { actions } }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 8 - controlGap)
                .zIndex(1)
                // Reveal each row as it fits. Never crossfade the date summary
                // and the pickers through each other on the same baseline.
                ScenePosition(position: dateHeight) { visible in
                    VStack(spacing: 0) {
                        if let picker {
                            SearchDatePicker(picker, selection: dates, visible: visible) { range in
                                dates = range
                                self.picker = nil
                            }
                            .transition(.identity)
                        } else if let dates {
                            SearchDateSummary(dates: dates, edit: toggleDates) { self.dates = nil }
                                .transition(.identity)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity)
                .frame(height: dateHeight, alignment: .top)
                .clipped()
                // Newly inserted labels travel with this moving viewport,
                // even when a first result also resizes the entire drawer.
                .geometryGroup()
            }
            // Keep a permanent, clipped viewport below the fixed header, even
            // at zero height. A new row can never animate through the field.
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let first {
                        HStack(spacing: 12) {
                            Button { revisit(first) } label: {
                                Text("那年今日")
                                    .font(Font(JournalFace.kai.font(18))).tracking(2)
                                    .fixedSize().frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search.revisit")
                            RevisitYears(days: pastYears, returningTo: returningTo, select: revisit)
                        }
                        .frame(height: extra)
                    } else if let notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: rowHeight)
                    } else if showing {
                        ForEach(matches) { match in
                            Button { if current, matches.contains(match) { open(match) } } label: {
                                row {
                                    Text(match.id.description)
                                        .font(.custom("Georgia", size: 13, relativeTo: .footnote))
                                        .tracking(1.4).foregroundStyle(WritingInk.gold.opacity(0.87))
                                        .fixedSize(horizontal: horizontal, vertical: false)
                                        .frame(minWidth: horizontal ? 108 : nil, alignment: .leading)
                                    Text(match.markedExcerpt).font(.body).lineLimit(lines).foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search." + match.id.description)
                            .overlay(alignment: .top) { Divider().opacity(0.54) }
                        }
                    }
                }
                .padding(.horizontal, 22)
                // Let visible rows recede with an empty drawer. A replacement
                // list or the anniversary row must never overlap old text.
                .transaction { transaction in
                    if showing || first != nil || lock.covered { transaction.animation = nil }
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .allowsHitTesting(current || first != nil)
            .accessibilityHidden(!current && first == nil && notice == nil)
        }
        // Long lists already fill the drawer, so its outer height alone
        // cannot animate the results moving underneath the date controls.
        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: dateHeight)
        .onChange(of: request) { cancelOpen() }
        .onChange(of: lock.covered) { if lock.covered { picker = nil } }
        .task(id: request) {
            guard !Task.isCancelled else { return }
            if (resolved != nil && resolved?.access != store.media.session.openID) || request?.empty == true {
                matches = []
                error = nil
                resolved = nil
                firstQuery = true
                shortReveal = false
            }
            guard let target = request, !target.empty else { return }
            // Keep the previous rows in place during typing, but never open stale results.
            do {
                // An IME or paste can commit a whole word in one edit. Only
                // the first such edit bypasses coalescing. A continued burst
                // still cancels stale work and waits for the user to pause.
                let immediate = (firstQuery && !target.term.dropFirst().isEmpty)
                    || target.filter != (resolved?.filter ?? .all) || target.dates != resolved?.dates
                firstQuery = false
                if !immediate { try await Task.sleep(for: .milliseconds(45)) }
                // Ordinary edits swap results in place. If a long scan outlives
                // that transition, retire the old rows without claiming a miss.
                let progress = Task { @MainActor in
                    try await Task.sleep(for: .milliseconds(180))
                    if !Task.isCancelled, request == target, !current { searching = target }
                }
                defer {
                    progress.cancel()
                    if searching == target { searching = nil }
                }
                for try await found in store.searchResults(target.term, media: target.filter, dates: target.dates) {
                    guard !Task.isCancelled, target == request else { return }
                    error = nil
                    shortReveal = resolved == nil && found.count <= 1
                    matches = found
                    resolved = target
                }
            } catch {
                guard !Task.isCancelled, target == request, !(error is CancellationError) else { return }
                self.error = error.localizedDescription
                shortReveal = resolved == nil
                matches = []
                resolved = target
            }
        }
    }
}

private extension Match {
    // Construct attributed text only for rows requested by LazyVStack.
    var markedExcerpt: AttributedString {
        var text = AttributedString(excerpt)
        for span in highlighted.rangeView {
            guard let lower = text.characters.index(text.startIndex, offsetBy: span.lowerBound, limitedBy: text.endIndex),
                  let upper = text.characters.index(lower, offsetBy: span.count, limitedBy: text.endIndex) else { continue }
            text[lower..<upper].foregroundColor = WritingInk.gold
            text[lower..<upper].font = .body.weight(.medium)
        }
        return text
    }
}

/// A standalone system search field avoids a second navigation bar inside the drawer.
private struct SearchInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool

    func makeUIView(context: Context) -> Field {
        let field = Field(frame: .zero)
        if SkyPlatform.largeScreen {
            field.focusEffect = nil
            field.borderStyle = .none
            field.backgroundColor = .clear
        }
        field.placeholder = "搜索正文、图注或地点"
        field.accessibilityLabel = "搜索正文、图注或地点"
        field.accessibilityIdentifier = "search.field"
        field.accessibilityTraits.insert(.searchField)
        field.font = UIFont.preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.returnKeyType = .search
        field.clearButtonMode = .whileEditing
        field.delegate = field
        field.addTarget(field, action: #selector(Field.changed), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        // The sky can still be fading to its new theme when the panel changes.
        // Follow the panel directly, keeping the current input session intact.
        let keyboard: UIKeyboardAppearance = context.environment.colorScheme == .dark ? .dark : .light
        if field.keyboardAppearance != keyboard { field.keyboardAppearance = keyboard }
        field.query = $text
        field.composing = $composing
        if field.markedTextRange == nil, field.text != text { field.text = text }
    }

    final class Field: UISearchTextField, UITextFieldDelegate {
        var query: Binding<String>?
        var composing: Binding<Bool>?
        private var requested = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !requested else { return }
            requested = true
            Task { @MainActor [weak self] in
                guard let self, window != nil else { return }
                becomeFirstResponder()
            }
        }

        @objc func changed() {
            let pending = markedTextRange != nil
            if composing?.wrappedValue != pending { composing?.wrappedValue = pending }
            if !pending { query?.wrappedValue = text ?? "" }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}
