import DiaryDomain
import SwiftUI

struct DesktopPanels: ViewModifier {
    @Bindable var book: DesktopBook
    let library: DesktopLibrary
    let active: Bool

    func body(content: Content) -> some View {
        let selection = book.photoSelection
        let removal = book.removal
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
                          allowsMultipleSelection: true, onCompletion: { result in
                book.finishSelection(selection, with: result)
            }, onCancellation: { book.finishSelection(selection, with: nil) })
            .alert(book.notice ?? "", isPresented: Binding(get: {
                active && book.notice != nil && book.sheet == nil
            }, set: { if !$0 { book.notice = nil } })) {
                if let read = book.textOption {
                    Button("只读文字", action: read)
                    Button(book.textDismissTitle, role: .cancel) {}
                } else if book.conflicted {
                    Button("留在本页", role: .cancel) {}
                    Button("放弃本窗口的改动…", role: .destructive) { book.requestRemoval(discard: true) }
                } else if let other = book.conflictingDay, book.editing {
                    Button("查看另一版") {
                        book.conflictingDay = nil
                        book.run { try await book.changeDay() }
                    }.disabled(WritingWindow().other(than: book.session?.day ?? other) != other)
                    Button("留在本页", role: .cancel) { book.conflictingDay = nil }
                } else { Button("好") {} }
            }
            .confirmationDialog(removal?.discard == true ? "放弃本窗口尚未保存的内容？其他窗口已存的版本会保留。" : "删除这一天的整篇日记？",
                                isPresented: Binding(get: { active && book.removal != nil }, set: { shown in
                if !shown, let removal { book.finishRemoval(removal, confirmed: false) }
            }), titleVisibility: .visible, presenting: removal) { request in
                Button(request.discard ? "放弃改动" : "删除整篇", role: .destructive) {
                    book.finishRemoval(request, confirmed: true)
                }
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
                DesktopAudio(store: store, day: day, active: active,
                             began: book.markStart, ended: book.discardMark) { file, receipt in
                    try await book.insert(DiaryBlock(kind: .audio, assets: [file]), began: receipt.began, recording: receipt)
                }
            }
        case .drawing:
            DesktopDrawing(media: store.media, active: active,
                           began: { book.markStart(at: $0) }, ended: book.discardMark) { file, began in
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
                Text("设置").font(.system(size: 19, weight: .medium, design: .serif))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            let current = themes.current ?? .whiteNebula
            if current.isRiver {
                Toggle("琉璃水面", isOn: Binding(get: { current == .glass },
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
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text(verbatim: "\(DiaryApp.displayName)　\(version)")
                    .font(.footnote).foregroundStyle(WritingInk.mist)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("settings.version")
            }
        }
        .toggleStyle(.switch).buttonStyle(.plain).foregroundStyle(WritingInk.moon)
        .frame(width: 334).padding(32).background(WritingInk.paper)
    }
}
