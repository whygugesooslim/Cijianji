import SwiftUI

extension FocusedValues {
    @Entry var desktopBook: DesktopBook?
    @Entry var audioFocused: Bool?
}

struct DesktopCommands: Commands {
    @FocusedValue(\.desktopBook) private var book
    @FocusedValue(\.audioFocused) private var audioFocused
    @Environment(\.openWindow) private var openWindow

    private var available: Bool { book?.sheet == nil && book?.busy == false && book?.choosingPhoto == false }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("写下此刻") {
                if let book, let library = book.library { book.compose(in: library) }
            }
            .keyboardShortcut("n")
            .disabled(!available || book?.editing != false || book?.desk != nil || book?.choosingTheme == true)
            Button("新建窗口") { openWindow(id: "diary") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            if let book, book.editing {
                Button("完成书写") { book.run { try await book.finish() } }
                    .keyboardShortcut(.return).disabled(!available || !book.writingVisible)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("选择主题") { book?.showThemes() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!available || book?.desk != nil || book?.page != nil || book?.searching != false ||
                          book?.choosingTheme != false || book?.peek != nil)
            Button("设置…") { book?.present(.settings) }
                .keyboardShortcut(",").disabled(!available || book?.editing != false || book?.desk != nil)
        }
        CommandMenu("此间") {
            if let book, available {
                if book.choosingTheme {
                    Button("回到星空") { book.choosingTheme = false }
                        .keyboardShortcut(.escape, modifiers: [])
                } else if book.editing {
                    Group {
                        Button("加入照片…") { book.choosePhotos() }.keyboardShortcut("i", modifiers: [.command, .shift])
                        Button("录音…") { book.present(.audio) }
                        Button("手绘…") { book.present(.drawing) }
                    }.disabled(!book.canInsertMedia)
                } else if book.desk != nil {
                    if let library = book.library, let day = book.deskPage?.day {
                        Button("继续书写") { book.compose(in: library, day: day, locked: true) }
                            .keyboardShortcut(.return)
                    }
                    Button("结束本次书写") { book.run { try await book.commitForClose() } }
                } else {
                    Button("检索") { book.searchHistory() }.keyboardShortcut("f")
                    Button("时间总览") {
                        book.home()
                        book.searching = false
                        book.level = .month
                    }.keyboardShortcut("y")
                    if let day = book.page?.day {
                        Button("读更早一篇") { book.step(1) }
                            .keyboardShortcut(audioFocused == true ? nil : KeyboardShortcut(.leftArrow, modifiers: []))
                        Button("读更近一篇") { book.step(-1) }
                            .keyboardShortcut(audioFocused == true ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
                        Button("留作参照") {
                            if let store = book.store { book.pin(day, in: store) }
                        }.keyboardShortcut("p", modifiers: [.command, .shift])
                        Button(book.fromSearch ? "回到检索" : "回到星空") { book.home() }
                    } else if book.menu {
                        Button("收起") { book.menu = false }.keyboardShortcut(.escape, modifiers: [])
                    }
                    if book.reference != nil { Button("取消并读") { book.unpin() } }
                    Divider()
                    Button("资料与同步…") { book.present(.library) }
                    Button("应用锁…") { book.present(.privacy) }
                }
                if let library = book.library, library.lock.enabled, book.desk == nil {
                    Button("立即锁定") {
                        Task { await library.lockNow() }
                    }.keyboardShortcut("l", modifiers: [.command, .shift])
                }
            }
        }
    }
}
