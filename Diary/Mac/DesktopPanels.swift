import SwiftUI

struct DesktopPanels: ViewModifier {
    @Bindable var book: DesktopBook
    let library: DesktopLibrary
    let active: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $book.sheet, onDismiss: {
                if library.settings === book && book.sheet == nil { library.release(book) }
            }) { target in
                if let store = book.store {
                    panel(target, store: store)
                        .environment(library.lock)
                        .environment(\.locale, Locale(identifier: "zh-Hans"))
                        .tint(WritingInk.gold)
                        .focusEffectDisabled()
                        .opacity(active ? 1 : 0)
                        .accessibilityHidden(!active)
                        .allowsHitTesting(active)
                }
            }
            .fileImporter(isPresented: $book.choosingPhoto, allowedContentTypes: [.image],
                          allowsMultipleSelection: true) { result in
                guard active, book.editing else { return }
                do { book.importPhotos(try result.get()) }
                catch { book.notice = error.localizedDescription }
            }
            .confirmationDialog("删除这一天的整篇日记？", isPresented: $book.confirmRemove, titleVisibility: .visible) {
                Button("删除整篇", role: .destructive) { book.run { try await book.remove(discard: false) } }
                Button("取消", role: .cancel) {}
            }
            .alert(book.notice ?? "", isPresented: Binding(get: {
                active && book.notice != nil && book.sheet == nil
            }, set: { if !$0 { book.notice = nil } })) {
                if let read = book.textOption {
                    Button("只读文字", action: read)
                    Button("取消", role: .cancel) {}
                } else if book.conflicted {
                    Button("留在本页", role: .cancel) {}
                    Button("放弃本窗口的改动…", role: .destructive) { book.confirmDiscard = true }
                } else if let other = book.conflictingDay, book.editing {
                    Button("查看另一版") {
                        book.conflictingDay = nil
                        book.run { try await book.changeDay() }
                    }.disabled(WritingWindow().other(than: book.session?.day ?? other) != other)
                    Button("留在本页", role: .cancel) { book.conflictingDay = nil }
                } else { Button("好") {} }
            }
            .confirmationDialog("放弃本窗口尚未保存的内容？其他窗口已存的版本会保留。",
                                isPresented: $book.confirmDiscard, titleVisibility: .visible) {
                Button("放弃改动", role: .destructive) { book.run { try await book.remove(discard: true) } }
                Button("取消", role: .cancel) {}
            }
    }

    @ViewBuilder private func panel(_ target: DesktopBook.Sheet, store: JournalStore) -> some View {
        switch target {
        case .library:
            if let sync = library.sync {
                DesktopLibraryPanel(store: store, sync: sync, privacy: library.lock, refresh: { await library.refresh() })
            }
        case .privacy:
            VStack {
                Button("完成") { book.sheet = nil }.frame(maxWidth: .infinity, alignment: .trailing)
                    .buttonStyle(.plain).padding(.horizontal, 24).padding(.top, 20).disabled(library.lock.busy)
                LockSettingsView()
            }
            .frame(width: 430, height: 540)
            .interactiveDismissDisabled(library.lock.busy)
        case .audio:
            if let day = book.session?.day {
                DesktopAudio(store: store, day: day, active: active) { file, receipt in
                    try await book.insert(DiaryBlock(kind: .audio, assets: [file]), began: receipt.began, recording: receipt)
                }
            }
        case .drawing:
            DesktopDrawing(media: store.media, active: active) { file, began in
                try await book.insert(DiaryBlock(kind: .drawing, assets: [file]), began: began)
            }
        case .settings:
            DesktopPreferences(book: book, library: library, themes: library.themes)
        }
    }
}

private struct DesktopPreferences: View {
    let book: DesktopBook
    @Bindable var library: DesktopLibrary
    @Bindable var themes: ThemePreferences
    @AppStorage("fingerGlow") private var fingerGlow = true
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("主题与设置").font(.system(size: 19, weight: .medium, design: .serif))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            let current = themes.current ?? .whiteNebula
            LazyVGrid(columns: Array(repeating: GridItem(), count: 3), spacing: 14) {
                ForEach(ThemePreferences.themes) { item in
                    let selected = item == current || item.isRiver && current.isRiver
                    Button {
                        themes.choose(item.isRiver && UserDefaults.standard.bool(forKey: "riverGlass") ? .glass : item)
                    } label: {
                        Text(item.title).frame(maxWidth: .infinity).padding(.vertical, 9)
                            .foregroundStyle(selected ? WritingInk.gold : WritingInk.moon.opacity(0.78))
                            .background(WritingInk.gold.opacity(selected ? 0.08 : 0), in: Capsule())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if current.isRiver {
                Toggle("水面透光", isOn: Binding(get: { current == .glass },
                                              set: { themes.choose($0 ? .glass : .mist) }))
            }
            if current.collectsDust { Toggle("光尘汇聚", isOn: $fingerGlow) }
            Toggle("跟随系统外观", isOn: $themes.follows)
            if themes.follows { Toggle("切换外观时随机选景", isOn: $themes.shuffle) }
            Picker("正文字体", selection: $face) {
                ForEach(JournalFace.allCases, id: \.self) { item in Text(item.title).tag(item.rawValue) }
            }
            Toggle("落笔时记录所在城市", isOn: $library.captureCity)
            HStack {
                Button(library.sync?.hasConflicts == true ? "资料与同步 · 有异稿" : "资料与同步") { book.present(.library) }
                Spacer()
                Button("应用锁") { book.present(.privacy) }
            }.foregroundStyle(WritingInk.gold).padding(.top, 6)
        }
        .toggleStyle(.switch).buttonStyle(.plain).foregroundStyle(WritingInk.moon)
        .frame(width: 334).padding(32).background(WritingInk.paper)
    }
}
