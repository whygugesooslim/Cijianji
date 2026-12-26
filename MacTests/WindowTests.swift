import SwiftUI
import XCTest
@testable import DiaryMac

private actor ClosedKeychain: CredentialStorage {
    func load() -> LockCredential? { nil }
    func set(_ credential: LockCredential?) throws { throw LockIssue.unavailable }
}

@MainActor
final class WindowTests: XCTestCase {
    #if DIARY_MAC_TRIAL
    func testTrialLockCredentialSurvivesReopen() async throws {
        guard Bundle.main.bundleIdentifier == "com.example.Cijianji.checks.mac" else {
            return XCTFail("需要隔离测试标识")
        }
        let device = DeviceCredentials()
        guard try await device.load() == nil else { return XCTFail("测试凭据应为空") }
        let code = RecoveryCode()
        let record = try LockCredential(password: "654321", kind: .sixDigits, recovery: code)
        try await device.set(record)
        do {
            let saved = try await DeviceCredentials().load()
            let restored = try XCTUnwrap(saved)
            XCTAssertNotNil(try restored.master(recovery: code.compact))
        } catch {
            try? await device.set(nil)
            throw error
        }
        try await device.set(nil)
    }
    #endif

    func testReopenFolderFromBookmarkAndDeviceKey() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let choice = try await FolderVault.inspect(root)
        let cipher = SyncCipher(folderID: choice.folderID)
        let link = try await FolderVault.connect(choice, cipher: cipher)
        let bookmark = try JSONEncoder().encode(link)
        let reopened = try await FolderVault.open(JSONDecoder().decode(FolderLink.self, from: bookmark))
        let device = SyncKeychain()
        try await device.save(cipher)
        do {
            let saved = try await SyncKeychain().load(choice.folderID)
            try await reopened.verify(XCTUnwrap(saved))
        } catch {
            try? await device.remove(choice.folderID)
            throw error
        }
        try await device.remove(choice.folderID)
        let removed = try await device.load(choice.folderID)
        XCTAssertNil(removed)
    }

    private func text(in view: NSView) -> DesktopTextView? {
        if let ink = view as? DesktopTextView { return ink }
        for child in view.subviews {
            if let ink = text(in: child) { return ink }
        }
        return nil
    }

    func testReflowAndSelectionAcrossSpread() async throws {
        let book = DesktopBook()
        let part = UUID()
        let original = "从外套口袋里摸出一块扁扁的石头。才想起昨晚拍的照片还没看。🌊走到岸边，站了一会儿。"
        let field = DiaryBlock(text: original)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 680, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: AnyView(Color.clear))
        window.contentView = view
        defer { window.contentView = nil }
        let selection = (original as NSString).range(of: "🌊走到岸边")
        weak var first: DesktopTextView?
        var initial: CGFloat?
        for width: CGFloat in [640, 290, 426, 640] {
            view.rootView = AnyView(ScrollView {
                VStack(spacing: 0) {
                    DesktopInk(book: book, passage: part, block: field, editing: true)
                        .frame(width: width)
                    Color.clear.frame(width: width, height: 40)
                }
            }.frame(width: width, height: 500))
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            let ink = try XCTUnwrap(text(in: view))
            if initial == nil {
                first = ink
                initial = ink.frame.height
                ink.setSelectedRange(selection)
            }
            XCTAssertTrue(first === ink)
            XCTAssertEqual(ink.focusRingType, .none)
            XCTAssertEqual(ink.selectedRange(), selection)
            let storage = try XCTUnwrap(ink.textStorage)
            XCTAssertEqual((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 20)
            XCTAssertNil(JournalTypography.styles(storage))
            let layout = try XCTUnwrap(ink.layoutManager), container = try XCTUnwrap(ink.textContainer)
            layout.ensureLayout(for: container)
            XCTAssertEqual(container.size.width, width, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(ink.frame.height, layout.usedRect(for: container).maxY)
            if width == 290 { XCTAssertGreaterThan(ink.frame.height, try XCTUnwrap(initial)) }
        }
        let ink = try XCTUnwrap(first)
        XCTAssertTrue(window.makeFirstResponder(ink))
        ink.setSelectedRange(selection)
        ink.pageActive = false
        ink.changePageFocus()
        XCTAssertFalse(window.firstResponder === ink)
        XCTAssertFalse(ink.shouldChangeText(in: selection, replacementString: "隐藏页"))
        ink.pageActive = true
        ink.changePageFocus()
        XCTAssertTrue(window.firstResponder === ink)
        XCTAssertEqual(ink.selectedRange(), selection)
        let text = try XCTUnwrap(ink.textStorage)
        _ = JournalTypography.format(.bold, in: text, selection: selection, style: JournalTypography())
        let styles = try XCTUnwrap(JournalTypography.styles(text))
        XCTAssertEqual(styles, [TextRun(start: selection.location, length: selection.length, bold: true)])
        let phone = JournalTypography.render(DiaryBlock(text: original, styles: styles))
        XCTAssertEqual((phone.attribute(.font, at: selection.location, effectiveRange: nil) as? NSFont)?.pointSize, 16.5)
    }

    private func start(_ book: DesktopBook, in library: DesktopLibrary, day: Day) async throws -> UUID {
        book.compose(in: library, day: day)
        let limit = ContinuousClock.now + .seconds(2)
        while book.busy && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        return try XCTUnwrap(book.passages.last?.id, book.notice ?? "落笔失败")
    }

    func testReadingLineSurvivesNarrowingAndReopeningTheSpread() async throws {
        let book = DesktopBook(), part = UUID()
        let block = DiaryBlock(text: String(repeating: "海风越过很长的防波堤。自行车铃响了一声。", count: 115))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 720, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: AnyView(Color.clear))
        window.contentView = view
        defer { window.contentView = nil }
        var line: Int?
        for width: CGFloat in [620, 292, 620] {
            view.rootView = AnyView(ScrollView {
                DesktopInk(book: book, passage: part, block: block, editing: false).frame(width: width)
            }.frame(width: width, height: 480))
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            let ink = try XCTUnwrap(text(in: view))
            let scroll = try XCTUnwrap(ink.enclosingScrollView)
            let container = try XCTUnwrap(ink.textContainer)
            let layout = try XCTUnwrap(ink.layoutManager)
            if line == nil {
                scroll.contentView.scroll(to: .init(x: 0, y: 810))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let point = CGPoint(x: ink.bounds.midX, y: ink.visibleRect.minY + 64)
            let current = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if let line { XCTAssertLessThan(abs(current - line), 35) }
            else { XCTAssertGreaterThan(current, 200); line = current }
        }
    }

    func testWindowClaimAndImmediateCloseBeforeDebounce() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let writer = DesktopBook(), reader = DesktopBook()
        library.attach(reader)
        library.attach(writer)
        await library.open()
        let day = WritingWindow().today
        let id = try await start(writer, in: library, day: day)
        reader.compose(in: library, day: day)
        XCTAssertTrue(library.writer === writer)
        XCTAssertFalse(reader.editing)
        XCTAssertFalse(library.claim(reader, writing: false))
        writer.edit(id) { $0.blocks[0].text = "窗沿有一点雨。" }
        let closed = await writer.saveForClose()
        XCTAssertTrue(closed)
        library.detach(writer)
        XCTAssertNil(library.writer)
        let second = try await start(reader, in: library, day: day)
        XCTAssertEqual(reader.passages.first?.plainText, "窗沿有一点雨。")
        reader.edit(second) { $0.blocks[0].text = "天放晴了。" }
        try await reader.finish()
        let fresh = try JournalStore(folder: root)
        let persisted = try await fresh.entry(day)
        XCTAssertEqual(persisted?.passages.map(\.plainText), ["窗沿有一点雨。", "天放晴了。"])
    }

    func testRefreshPreservesVisibleSideAndValidatesHeldPreview() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), other = DesktopBook()
        library.attach(book)
        library.attach(other)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let window = WritingWindow(), day = window.today, pinned = window.yesterday
        func append(_ line: String, to day: Day) async throws {
            let edit = try await store.begin(day)
            let parts = edit.entry.passages + [Passage(blocks: [DiaryBlock(text: line)])]
            _ = try await store.save(parts, in: edit, revision: 1, mode: .finish)
        }
        func waitForPage(_ ready: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(2)
            while !ready() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(ready())
        }
        try await append("昨天收起的伞。", to: pinned)
        try await append("又下雨了。", to: day)
        book.pin(pinned, in: store)
        book.read(day, in: store)
        other.preview(day, in: store)
        try await waitForPage { book.comparing && other.peek?.day == day }
        book.showingReference = true
        try await append("下午放晴了。", to: day)
        await library.refresh()
        XCTAssertEqual(book.page?.passages.count, 2)
        XCTAssertTrue(book.showingReference)
        XCTAssertEqual(book.reference?.day, pinned)
        XCTAssertEqual(other.peek?.passages.count, 2)

        // Return can arrive before the next library notification.
        try await append("晚霞落在窗台。", to: day)
        other.read(day, in: store)
        try await waitForPage { other.page?.day == day }
        XCTAssertEqual(other.page?.passages.count, 3)
        let deletion = try await store.begin(day)
        try await store.remove(deletion)
        await library.refresh()
        XCTAssertEqual(book.page?.day, pinned)
        XCTAssertNil(other.page)
    }

    func testCloseCannotOverwriteANewerSavedPage() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let day = WritingWindow().today
        let id = try await start(book, in: library, day: day)
        let other = try JournalStore(folder: root)
        let ticket = try await other.begin(day)
        let remote = Passage(beganAt: .now, blocks: [DiaryBlock(text: "稍后落下的新稿")])
        _ = try await other.save([remote], in: ticket, revision: 1, mode: .finish)
        book.edit(id) { $0.blocks[0].text = "旧窗未存的那一行" }
        let approved = await book.saveForClose()
        XCTAssertFalse(approved)
        XCTAssertTrue(book.conflicted)
        XCTAssertTrue(book.editing)
        XCTAssertEqual(book.passages.last?.plainText, "旧窗未存的那一行")
        try await book.remove(discard: true)
        let kept = try await other.entry(day)
        XCTAssertEqual(kept?.passages.map(\.plainText), ["稍后落下的新稿"])
        XCTAssertNil(library.writer)
    }

    func testSearchPreviewRejectsStaleDraftAfterFirstHitMoves() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let day = try XCTUnwrap(Day("2026-12-26"))
        let at = day.date(in: .gmt).addingTimeInterval(43200)
        let edit = try await store.begin(day, at: at, zone: .gmt)
        var first = Passage(blocks: [DiaryBlock(text: "雨停了。")])
        let last = Passage(blocks: [DiaryBlock(text: "公园门口那张长椅。")])
        _ = try await store.save([first, last], in: edit, revision: 1, mode: .draft, at: at, zone: .gmt)
        let oldResults = try await store.matches("长椅")
        let hit = try XCTUnwrap(oldResults.first)
        let preview = try await store.previewEntry(for: hit, term: "长椅", filter: .all)
        XCTAssertEqual(hit.passage(in: try XCTUnwrap(preview))?.id, last.id)
        // The old index is still in range, and the old passage still matches.
        first.blocks = [DiaryBlock(text: "先在长椅边等雨停。")]
        _ = try await store.save([first, last], in: edit, revision: 2, mode: .finish, at: at, zone: .gmt)
        let stale = try await store.previewEntry(for: hit, term: "长椅", filter: .all)
        XCTAssertNil(stale)
        let results = try await store.matches("长椅")
        let current = try XCTUnwrap(results.first)
        let page = try await store.previewEntry(for: current, term: "长椅", filter: .all)
        XCTAssertEqual(current.passage(in: try XCTUnwrap(page))?.id, first.id)
    }

    func testAnniversaryFollowsOnlyMatchingYearsAndReturnsToItsSource() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let today = Day(.now)
        let days = (1...12).compactMap {
            Day(String(format: "%04d-%02d-%02d", today.year - $0, today.month, today.number))
        }
        let first = try XCTUnwrap(days.first), prior = try XCTUnwrap(days.dropFirst().first)
        let between = Day(first.date(in: .gmt).addingTimeInterval(-86400), zone: .gmt)
        for day in [prior, between, first] {
            let at = day.date(in: .gmt).addingTimeInterval(43200)
            let edit = try await store.begin(day, at: at, zone: .gmt)
            let part = Passage(beganAt: at, blocks: [DiaryBlock(text: "又到了这一天。")])
            _ = try await store.save([part], in: edit, revision: 1, mode: .finish, at: at, zone: .gmt)
        }
        await library.refresh()
        func expect(_ day: Day) async throws {
            let end = ContinuousClock.now + .seconds(2)
            while book.page?.day != day && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(book.page?.day, day)
        }
        book.read(first, in: store, anniversary: today)
        try await expect(first)
        XCTAssertEqual(library.history.visited, today)
        book.step(1)
        try await expect(prior)
        book.home()
        XCTAssertTrue(book.menu)
        XCTAssertNil(book.focus)
        book.searchHistory()
        book.read(first, in: store, anniversary: today)
        try await expect(first)
        book.home()
        XCTAssertTrue(book.searching)
        XCTAssertFalse(book.menu)
        library.detach(book)
        XCTAssertNil(library.history.visited)
        let marks = try await store.skyHistory(today: today)
        XCTAssertEqual(marks.1, today)
    }
}
