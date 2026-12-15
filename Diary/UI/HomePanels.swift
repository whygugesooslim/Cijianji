import SwiftUI

enum HomePanel { case themes, search }

private enum Destination: Hashable {
    case settings, fonts, lock, backup, export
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
    @State private var busy = false
    @State private var closing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { box in
            let entry: AnyTransition = reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
            ZStack(alignment: .bottom) {
                if let panel {
                    Color.black.opacity(0.32)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    switch panel {
                    case .themes:
                        ThemePanel(fingerGlow: $fingerGlow, book: book, busy: $busy,
                                   size: box.size, dismiss: dismiss)
                            .transition(entry)
                    case .search:
                        SearchPanel(store: book.store, size: box.size, dismiss: dismiss) { result in
                            dismiss()
                            book.perform { try await book.read(result.id, late: result.late) }
                        }
                        .transition(entry)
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
    }

    private var slide: Animation { reduceMotion ? .easeOut(duration: 0.14) : .smooth(duration: 0.36) }

    private func dismiss() {
        guard !busy, !closing, panel != nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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
    var busy = false
    let dismiss: () -> Void
    let escape: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var expanded = false
    @State private var unobscuredHeight: CGFloat = 0
    @GestureState private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let natural = min(size.height, preferredHeight)
        let fitted = typeSize.isAccessibilitySize ? natural : min(natural, compactLimit ?? natural)
        let height = expanded ? natural : fitted
        let stretch = reduceMotion ? 0 : min(12, max(0, -drag * 0.09))
        let ceiling = min(size.height, natural + stretch)
        let rim = UnevenRoundedRectangle(topLeadingRadius: 34, topTrailingRadius: 34)
        VStack(spacing: 0) {
            DrawerHandle()
            content()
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
        .allowsHitTesting(!busy)
        .offset(y: max(0, drag - (height - fitted)))
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: height)
        .animation(reduceMotion || drag != 0 ? nil : .smooth(duration: 0.23), value: drag == 0)
        .onChange(of: size.height, initial: true) { _, available in
            if available > unobscuredHeight { unobscuredHeight = available }
        }
        .onChange(of: natural > fitted) { _, canExpand in
            if !canExpand { expanded = false }
        }
        .accessibilityAction(.escape) { if !busy { escape() } }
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

private struct ThemePanel: View {
    @Environment(ThemePreferences.self) private var preferences
    @Binding var fingerGlow: Bool
    let book: Notebook
    @Binding var busy: Bool
    let size: CGSize
    let dismiss: () -> Void

    @State private var inSettings = false
    @State private var returning = false
    @State private var path = [Destination]()
    @State private var sizes: [Destination: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let settingsHeight = min(size.height, (sizes[.settings] ?? 0) + handleHeight)
        let limit = path.last == .export ? max(560, settingsHeight) : nil
        BottomDrawer(size: size, preferredHeight: contentHeight, compactLimit: limit,
                     busy: busy, dismiss: dismiss, escape: back) {
            // Keep the dial mounted while the form is measured.
            Color.clear.overlay(alignment: .top) {
                themes
                    .frame(height: max(0, themesHeight - handleHeight))
                    .animation(fade(entering: !inSettings)) { $0.opacity(inSettings ? 0 : 1) }
                    .disabled(inSettings)
                    .allowsHitTesting(!inSettings)
                    .accessibilityHidden(inSettings)
            }
            .overlay(alignment: .top) {
                if inSettings || returning {
                    SettingsHost(content: settings)
                        // The navigation transition captures its entire viewport.
                        // Keep the returning rows laid out behind shorter pages.
                        .frame(minHeight: max(0, settingsHeight - handleHeight), alignment: .top)
                        .animation(fade(entering: inSettings)) { $0.opacity(inSettings ? 1 : 0) }
                        .allowsHitTesting(inSettings)
                        .accessibilityHidden(!inSettings)
                        .transition(.asymmetric(insertion: .opacity.animation(fade(entering: true)), removal: .identity))
                }
            }
            .clipped()
        }
        .onChange(of: path) { _, current in
            sizes = sizes.filter { $0.key == .settings || current.contains($0.key) }
        }
    }

    private func fade(entering: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.14) }
        return entering ? .easeOut(duration: 0.21).delay(0.10) : .easeIn(duration: 0.13)
    }

    private var settings: some View {
        NavigationStack(path: $path) {
            page(.settings)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: back) { Image(systemName: "chevron.backward") }
                            .accessibilityLabel("返回主题")
                            .accessibilityIdentifier("settings.back")
                    }
                }
                .navigationDestination(for: Destination.self) { screen in page(screen) }
        }
    }

    private func back() {
        if !path.isEmpty { path.removeLast() }
        else if inSettings {
            // An outgoing NavigationStack freezes its old frame on removal.
            // Keep it attached to the handle until the fade is complete.
            withAnimation(fade(entering: false), completionCriteria: .removed) {
                returning = true
                inSettings = false
            } completion: { returning = false }
        }
        else { dismiss() }
    }

    private var themesHeight: CGFloat { min(size.height, 620, size.width + 163) }

    private var contentHeight: CGFloat {
        guard inSettings else { return themesHeight }
        // Preserve the previous height until the incoming form has measured its rows.
        if let measured = sizes[path.last ?? .settings] ?? sizes[.settings] { return measured + handleHeight }
        return themesHeight
    }

    private func page(_ screen: Destination) -> some View {
        Group {
            switch screen {
            case .settings: SettingsPanel(book: book, fingerGlow: $fingerGlow)
            case .fonts: FontPanel()
            case .lock: LockSettingsView()
            case .backup: BackupPanel(book: book, busy: $busy)
            case .export: ExportPanel(book: book, busy: $busy)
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
            if measured > 0 { sizes[screen] = measured }
        }
    }

    private var themes: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { JournalGlyph.close }
                    .accessibilityLabel("关闭").accessibilityIdentifier("theme.close")
                Spacer()
                Text("主题").font(.headline)
                Spacer()
                Button { inSettings = true } label: { JournalGlyph.gear }
                    .accessibilityLabel("设置").accessibilityIdentifier("theme.settings")
            }
            .buttonStyle(JournalButtonStyle(resting: 0.92))
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
            ThemeSelector(initial: preferences.current ?? .nebula, first: false, apply: preferences.choose)
                .id(preferences.automaticChange)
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
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ host: Controller, context: Context) {
        host.rootView = AnyView(content.environment(\.self, context.environment))
    }
}

private struct SettingsPanel: View {
    let book: Notebook
    @Binding var fingerGlow: Bool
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
                Text(!themes.follows ? "保持当前主题，可随时转动轮盘更换。" :
                     themes.shuffle ? "系统切换深浅色时，从对应的三款主题中随机选一款。" :
                     "深浅色分别记住上次手选的主题，未选过时随机选择。")
            }
            Section {
                NavigationLink(value: Destination.lock) {
                    LabeledContent("应用锁", value: lock.enabled ? "开启" : "关闭")
                }
                .accessibilityIdentifier("settings.lock")
                Toggle("光尘汇聚", isOn: $fingerGlow)
                    .accessibilityIdentifier("settings.fingerGlow")
                NavigationLink(value: Destination.fonts) {
                    LabeledContent("正文字体", value: face.title)
                }
                .accessibilityIdentifier("settings.fonts")
            }
            Section {
                Toggle("iCloud 加密同步", isOn: Binding(get: { book.sync.enabled }, set: { state in
                    guard let id = book.sync.account else { return }
                    Task {
                        await book.sync.choose(state, for: id)
                        if state { await book.updateCloud() }
                    }
                }))
                .disabled(book.sync.account == nil || book.sync.running || book.sync.invitation != nil)
                if book.sync.enabled {
                    Button { Task { await book.updateCloud() } } label: {
                        HStack {
                            Text("现在同步")
                            Spacer()
                            if book.sync.running { ProgressView() }
                        }
                    }
                    .disabled(book.sync.running)
                }
            } footer: {
                if book.sync.invitation != nil { Text("请先回到首页确认当前 iCloud 账号。") }
                else if let message = book.sync.message { Text(message) }
            }
            Section {
                NavigationLink("加密备份与恢复", value: Destination.backup)
                    .accessibilityIdentifier("settings.backup")
                NavigationLink("导出日记", value: Destination.export)
                    .accessibilityIdentifier("settings.export")
            } footer: {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(verbatim: "\(DiaryApp.displayName)　\(version)")
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("settings.version")
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task(priority: .utility) { await JournalFace.prepare([.kai, .song]) }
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
    let size: CGSize
    let dismiss: () -> Void
    let open: (Match) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 72
    @ScaledMetric(relativeTo: .body) private var inputHeight: CGFloat = 44
    @State private var query = ""
    @State private var composing = false
    @State private var resolved: String?
    @State private var matches: [Match] = []
    @State private var error: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var activeTerm: String? { phase == .active && !lock.covered && !composing ? term : nil }
    private var notice: String? {
        guard resolved != nil, !term.isEmpty else { return nil }
        return error ?? (matches.isEmpty ? "没有找到" : nil)
    }

    var body: some View {
        let bar = max(44, inputHeight)
        let rows = term.isEmpty ? 0 : notice == nil ? matches.count : 1
        let natural = handleHeight + bar + 16 + rowHeight * CGFloat(rows)
        BottomDrawer(size: size, preferredHeight: natural, compactLimit: 490, handleTarget: 24,
                     dismiss: dismiss, escape: dismiss) {
            HStack(spacing: 12) {
                SearchInput(text: $query, composing: $composing)
                    .frame(height: bar)
                Button(action: dismiss) { JournalGlyph.close }
                    .buttonStyle(JournalButtonStyle(resting: 0.75))
                    .accessibilityLabel("关闭检索")
                    .accessibilityIdentifier("search.close")
            }
            .frame(height: bar)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(panelSurface)
            .zIndex(1)
            // Keep a permanent, clipped viewport below the fixed header, even
            // at zero height. A new row can never animate through the field.
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: rowHeight)
                    } else if !term.isEmpty {
                        ForEach(matches) { match in
                            Button { open(match) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(match.id.description)
                                        .font(.custom("Georgia", size: 13, relativeTo: .footnote))
                                        .tracking(1.4).foregroundStyle(WritingInk.gold.opacity(0.87))
                                    Text(match.excerpt).font(.body).lineLimit(1).foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search." + match.id.description)
                            .overlay(alignment: .top) { Divider().opacity(0.54) }
                        }
                    }
                }
                .padding(.horizontal, 22)
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .disabled(composing || resolved != term)
            .accessibilityHidden(composing || resolved != term)
        }
        .task(id: activeTerm) {
            guard let text = activeTerm else { return }
            guard !text.isEmpty else {
                matches = []
                error = nil
                resolved = nil
                return
            }
            // Keep the previous rows in place during typing, but never open stale results.
            do {
                try await Task.sleep(for: .milliseconds(160))
                let found = try await store.matches(text)
                try Task.checkCancellation()
                error = nil
                matches = found
                resolved = text
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                matches = []
                resolved = text
            }
        }
    }
}

/// A standalone system search field avoids a second navigation bar inside the drawer.
private struct SearchInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool

    func makeUIView(context: Context) -> Field {
        let field = Field(frame: .zero)
        field.placeholder = "搜索正文"
        field.accessibilityLabel = "搜索正文"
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
