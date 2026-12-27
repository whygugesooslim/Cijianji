import SwiftUI
import XCTest
@testable import DiaryMac

private actor ClosedKeychain: CredentialStorage {
    func load() -> LockCredential? { nil }
    func set(_ credential: LockCredential?) throws { throw LockIssue.unavailable }
}

private actor MemoryCredentials: CredentialStorage {
    private var value: LockCredential?
    init(minutes: Int?) throws {
        var record = try LockCredential(password: "654321", kind: .sixDigits, recovery: RecoveryCode())
        record.options = LockOptions(method: .password, minutes: minutes)
        value = record
    }
    func load() -> LockCredential? { value }
    func set(_ credential: LockCredential?) { value = credential }
}

@MainActor
final class WindowTests: XCTestCase {
    #if DIARY_MAC_LOCAL_KEYCHAIN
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

    func testDraggingWindowEdgesLeavesTheOppositeEdgeAndPageInPlace() throws {
        let window = NSWindow(contentRect: CGRect(x: 130, y: 120, width: 720, height: 530),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let book = DesktopBook()
        let root = NSHostingView(rootView: Color.clear.overlay { DesktopHost(book: book).ignoresSafeArea() })
        window.contentView = root
        window.minSize = CGSize(width: 410, height: 460)
        window.setFrame(CGRect(x: 130, y: 120, width: 720, height: 530), display: true)
        root.layoutSubtreeIfNeeded()
        let host = try XCTUnwrap(window.delegate as? DesktopHost.Host)
        let start = window.frame
        let w = start.width, h = start.height
        func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1))
        }
        let parent = try XCTUnwrap(host.superview)
        XCTAssertNil(host.hitTest(parent.convert(CGPoint(x: w/2, y: h/2), from: nil)))
        for x in [6, w/2, w-6] {
            for y in [6, h/2, h-6] where x != w/2 || y != h/2 {
                let p = CGPoint(x: x, y: y)
                root.layoutSubtreeIfNeeded()
                XCTAssertTrue(host.hitTest(parent.convert(p, from: nil)) === host, "\(p), \(host.bounds)")
                host.mouseDown(with: try event(.leftMouseDown, p))
                let target = CGPoint(x: x + (x < w/2 ? 40 : -40), y: y + (y < h/2 ? 25 : -25))
                host.mouseDragged(with: try event(.leftMouseDragged, target))
                host.mouseUp(with: try event(.leftMouseUp, target))
                XCTAssertEqual(window.frame.minX, start.minX + (x < w/2 ? 40 : 0))
                XCTAssertEqual(window.frame.maxX, start.maxX - (x > w/2 ? 40 : 0))
                XCTAssertEqual(window.frame.minY, start.minY + (y < h/2 ? 25 : 0))
                XCTAssertEqual(window.frame.maxY, start.maxY - (y > h/2 ? 25 : 0))
                window.setFrame(start, display: false)
            }
        }
    }

    private func isolatedRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testLockedWritingReviewsOnlyThisVisitAndRetiresItOnCloseOrUnlock() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook(), other = DesktopBook()
        library.attach(book)
        library.attach(other)
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        let main = try XCTUnwrap(library.store)
        let day = WritingWindow().preferred
        let old = try await start(book, in: library, day: day)
        book.edit(old) { $0.blocks[0].text = "以前的文字" }
        try await book.finish()
        book.pin(day, in: main)
        lock.lockNow()
        XCTAssertEqual(lock.status, .locked)
        XCTAssertTrue(main.media.session.locked)

        func write(_ line: String) async throws -> JournalStore {
            book.compose(in: library, locked: true)
            try await waitForPage { !book.busy }
            let desk = try XCTUnwrap(book.desk, book.notice ?? "")
            XCTAssertTrue(book.passages.allSatisfy(\.isEmpty))
            let id = try XCTUnwrap(book.passages.last?.id)
            book.edit(id) { $0.blocks[0].text = line }
            try await book.finish()
            XCTAssertFalse(book.editing || book.comparing)
            XCTAssertTrue(book.desk === desk)
            XCTAssertTrue(library.writer === book)
            XCTAssertEqual(book.deskPage?.passages.map(\.plainText), [line])
            return desk
        }
        let first = try await write("本次草稿")
        book.searchHistory()
        book.pin(day, in: main)
        book.present(.library)
        book.read(day, in: main)
        other.compose(in: library, locked: true)
        XCTAssertFalse(book.searching || other.busy)
        XCTAssertNil(book.sheet)
        XCTAssertNil(other.desk)
        book.compose(in: library, day: day, locked: true)
        try await waitForPage { !book.busy }
        XCTAssertTrue(book.desk === first)
        let own = try XCTUnwrap(book.passages.first)
        XCTAssertEqual(own.plainText, "本次草稿")
        book.edit(own.id) { $0.blocks[0].text = "本次写完" }
        try await book.finish()
        let closed = await book.saveForClose()
        XCTAssertTrue(closed && first.media.session.locked && main.media.session.locked)
        XCTAssertNil(book.deskPage)
        XCTAssertNil(library.writer)
        let second = try await write("下一次")
        XCTAssertFalse(first === second)
        try await lock.unlock(password: "654321")
        XCTAssertNil(book.desk)
        XCTAssertTrue(second.media.session.locked)
        await library.open()
        let restored = try await main.entry(day)
        XCTAssertEqual(restored?.passages.map(\.plainText), ["以前的文字", "本次写完", "下一次"])
        XCTAssertEqual(lock.status, .open)
    }

    func testImmediateLockCannotBeCancelledByFocusReturning() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let library = DesktopLibrary(root: try isolatedRoot(), lock: lock)
        library.attach(DesktopBook())
        await lock.start()
        try await lock.unlock(password: "654321")
        XCTAssertFalse(lock.covered)
        library.deactivate()
        library.activate()
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(lock.access.openID)
        XCTAssertFalse(lock.concealed)
    }

    func testSleepDuringSaveRevokesAccessBeforeReturningAndPreservesDraft() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let root = try isolatedRoot().appending(path: "Notebook")
        let library = DesktopLibrary(root: root, lock: lock)
        let writer = DesktopBook()
        library.attach(writer)
        await lock.start()
        try await lock.unlock(password: "654321")
        let prior = try XCTUnwrap(lock.access.openID)
        library.deactivate()
        library.activate()
        XCTAssertEqual(lock.access.openID, prior)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let borrowed = try store.media.borrowing(prior)
        let day = WritingWindow().today
        let ticket = try await store.begin(day)
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "等雨停。")])
        _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        _ = try await start(writer, in: library, day: day)
        writer.edit(part.id) { $0.blocks[0].text = "雨停了，回家。" }

        // Deliberately do not yield to the pending save between notifications.
        library.deactivate()
        library.deactivate(protected: false)
        library.activate()
        library.deactivate()
        library.activate()
        XCTAssertTrue(lock.covered)
        let limit = ContinuousClock.now + .seconds(2)
        while lock.concealed && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(lock.concealed)
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(lock.access.openID)
        XCTAssertTrue(borrowed.session.locked)
        try await lock.unlock(password: "654321")
        XCTAssertNotEqual(lock.access.openID, prior)
        XCTAssertTrue(borrowed.session.locked)
        let draft = try await store.entry(day)
        XCTAssertEqual(draft?.passages.first?.plainText, "雨停了，回家。")
        try await writer.finish()
        library.detach(writer)
        await store.closeIfLocked()
    }

    func testReopenCleansOnlyAbandonedOwnedTransfers() throws {
        let fm = FileManager.default, base = try isolatedRoot()
        let temporary = base.appending(path: "First")
        let other = base.appending(path: "Other")
        func abandon(in root: URL) throws -> URL {
            try autoreleasepool {
                let item = try TransferFile(name: "原件", directory: true, under: root)
                try Data("模拟".utf8).write(to: item.file.appending(path: "日记.txt"))
                return item.file.deletingLastPathComponent()
            }
        }
        let orphan = try abandon(in: temporary), outside = try abandon(in: other)
        let root = orphan.deletingLastPathComponent()
        let live = try TransferFile(name: "待保存.txt", under: temporary)
        defer { live.discard() }
        try Data("模拟".utf8).write(to: live.file)
        let unknown = root.appending(path: UUID().uuidString)
        let alias = root.appending(path: UUID().uuidString)
        let forged = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: unknown, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        try fm.createDirectory(at: forged, withIntermediateDirectories: false)
        let marker = ".cijian-transfer-v1"
        XCTAssertTrue(fm.fileExists(atPath: outside.appending(path: marker).path))
        try fm.createSymbolicLink(at: forged.appending(path: marker), withDestinationURL: outside.appending(path: marker))
        let linked = base.appending(path: "Linked")
        try fm.createDirectory(at: linked, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: linked.appending(path: root.lastPathComponent),
                                  withDestinationURL: outside.deletingLastPathComponent())
        TransferFile.removeAbandoned(under: linked)
        TransferFile.removeAbandoned(under: temporary)
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
        for url in [outside, alias, unknown, forged, live.file] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: live.file), Data("模拟".utf8))
    }

    func testReopenFolderFromBookmarkAndDeviceKey() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let choice = try await FolderVault.inspect(root, for: .create)
        let cipher = SyncCipher(folderID: choice.folderID)
        let link = try await FolderVault.connect(choice, cipher: cipher)
        // A bookmark saved by an earlier version has no location label.
        let bookmark = try JSONEncoder().encode(FolderLink(bookmark: link.bookmark, name: link.name))
        let legacy = try JSONDecoder().decode(FolderLink.self, from: bookmark)
        let reopened = try await FolderVault.open(legacy)
        XCTAssertNotNil(reopened.link.location)
        let device = SyncKeychain()
        try await device.save(cipher)
        do {
            let saved = try await SyncKeychain().load(choice.folderID)
            try await reopened.verify(XCTUnwrap(saved))
            let local = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: local) }
            let store = try JournalStore(folder: local)
            try await store.chooseSync(folderID: choice.folderID, link: legacy)
            let prior = try await store.agreement()
            let ticket = try await store.begin(WritingWindow().today)
            let sample = Passage(beganAt: .now, blocks: [DiaryBlock(text: "清晨")])
            _ = try await store.save([sample], in: ticket, revision: 1, mode: .finish)
            let sync = FolderSync(store: store, keys: device)
            sync.active = true
            await sync.update(manual: true) {}
            XCTAssertNil(sync.message)
            XCTAssertEqual(sync.lastChange?.changes, SyncChanges(written: 1))
            XCTAssertEqual(sync.destination?.number, String(choice.folderID.prefix(8)))
            let renewed = try await store.agreement()
            XCTAssertNotNil(renewed?.link?.location)
            XCTAssertEqual(renewed?.installation, prior?.installation)
            await sync.select(root, for: .renew)
            let request = try XCTUnwrap(sync.pairing)
            XCTAssertTrue(request.returning)
            XCTAssertFalse(request.changing)
            sync.cancelPairing()
            XCTAssertEqual(sync.link, renewed?.link)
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

    private func waitForPage(_ ready: () -> Bool, line: UInt = #line) async throws {
        let limit = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(ready(), line: line)
    }

    private func start(_ book: DesktopBook, in library: DesktopLibrary, day: Day) async throws -> UUID {
        book.compose(in: library, day: day)
        try await waitForPage { !book.busy }
        return try XCTUnwrap(book.passages.last?.id, book.notice ?? "落笔失败")
    }

    private func samplePNG() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(.orange, atX: 2, y: 3)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testMissingFirstImageKeepsTheOriginalAndTheLiveDraft() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let store = try XCTUnwrap(library.store), day = WritingWindow().today
        let file = MediaFile(name: "长椅.png", width: 7, height: 5)
        let caption = DiaryBlock(kind: .photo, text: "雨后的长椅", assets: [file])
        let part = Passage(beganAt: .now, city: "青岛", blocks: [DiaryBlock(text: "夜里有风。"), caption])
        let ticket = try await store.begin(day)
        let original = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        book.searchHistory()
        book.read(day, in: store)
        try await waitForPage { book.textOption != nil }
        XCTAssertFalse(book.searching)
        XCTAssertEqual(book.page, original)
        XCTAssertFalse(book.textOnly)
        XCTAssertEqual(book.firstScreen?.unavailable, [file.id])
        try XCTUnwrap(book.textOption)()
        book.notice = nil
        try await waitForPage { book.textOnly }
        XCTAssertEqual(book.page, original)
        let displayed = try XCTUnwrap(book.page?.passages.first?.textForReading)
        XCTAssertEqual(displayed.blocks.last?.text, "〔照片〕\n雨后的长椅")
        XCTAssertEqual(displayed.signature, part.signature)
        XCTAssertTrue(displayed.media.isEmpty)
        book.pin(day, in: store)
        XCTAssertTrue(book.textReference)
        // Even a command from the text-only view must re-open the real ticket.
        _ = try await start(book, in: library, day: day)
        XCTAssertFalse(book.textOnly)
        try await book.changeDay()
        try await book.changeDay()
        XCTAssertEqual(book.firstScreen?.unavailable, [file.id])
        XCTAssertEqual(book.passages.first?.blocks.last, caption)
        try await book.finish()
        XCTAssertNil(library.writer)
        XCTAssertEqual(book.page, original)
        book.unpin()
        book.notice = nil

        let bytes = try samplePNG()
        try store.media.save(bytes, as: file)
        _ = try await start(book, in: library, day: day)
        XCTAssertEqual(book.passages.first?.media, [file])
        let handoff = try XCTUnwrap(book.firstScreen)
        let access = try XCTUnwrap(store.media.session.openID)
        XCTAssertNil(handoff.take(file, access: UUID()))
        XCTAssertNotNil(handoff.take(file, access: access))
        XCTAssertNil(handoff.take(file, access: access))
        book.edit(part.id) { $0.blocks[0].text = "风停了。" }
        try store.media.removeOriginal(at: store.media.url(for: file))
        do { try await book.finish(sealing: true); XCTFail() } catch is DiaryImages.IncompleteSeal {}
        XCTAssertTrue(book.editing && !book.busy)
        XCTAssertEqual(book.passages.first?.plainText, "风停了。\n雨后的长椅")
        // No further keystroke should be needed to restart draft saving.
        let end = ContinuousClock.now + .seconds(2)
        var unsealed = try await store.entry(day)
        while unsealed == original && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
            unsealed = try await store.entry(day)
        }
        XCTAssertEqual(unsealed?.passages.first?.blocks.first?.text, "风停了。")
        XCTAssertNil(unsealed?.sealedAt)
        try await book.finish()
        XCTAssertFalse(book.editing)
        XCTAssertEqual(book.page, unsealed)
        try store.media.save(bytes, as: file)
        book.read(day, in: store)
        try await waitForPage { book.firstScreen?.unavailable.isEmpty == true }
        XCTAssertFalse(book.textOnly)
        XCTAssertEqual(book.page?.media, [file])
        XCTAssertEqual(book.page?.passages.first?.blocks.last, caption)
        XCTAssertEqual(try store.media.load(file), bytes)
    }

    func testTypingContinuesBeforeTextAfterMedia() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let id = try await start(book, in: library, day: WritingWindow().today)
        let media = try XCTUnwrap(book.store?.media)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 440, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func field(_ block: DiaryBlock) -> DesktopTextView {
            let ink = DesktopTextView(frame: .init(x: 0, y: 0, width: 410, height: 80))
            ink.book = book
            ink.passage = id
            ink.source = block
            ink.isEditable = true
            ink.textStorage?.setAttributedString(JournalTypography.render(block))
            window.contentView = ink
            ink.requestFocus()
            return ink
        }

        book.edit(id) { $0.blocks[0].text = "甲🌊乙" }
        let first = field(try XCTUnwrap(book.passages.first?.blocks.first))
        first.setSelectedRange(NSRange(location: 1, length: 2))
        book.rememberSelection()
        XCTAssertEqual(book.anchor?.offset, 3)
        let file = try await DiaryImages.store(samplePNG(), in: media, drawing: true)
        try await book.insert(DiaryBlock(kind: .drawing, assets: [file]), began: .now)
        let tail = field(try XCTUnwrap(book.passages.first?.blocks.last))
        XCTAssertEqual(tail.selectedRange(), NSRange(location: 0, length: 0))
        tail.insertText("丙", replacementRange: tail.selectedRange())
        XCTAssertEqual(book.passages.first?.blocks.map(\.text), ["甲🌊", "", "丙乙"])
        let drawing = try XCTUnwrap(book.passages.first?.blocks.first { $0.kind == .drawing })
        book.arrange(id, drawing, .insertText(after: true))
        tail.requestFocus()
        XCTAssertEqual(tail.selectedRange().location, 0)
        try await book.finish()
    }

    func testPhotoBatchKeepsOriginalPassageAndSavedFilesAfterRelock() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), day = WritingWindow().today
        library.attach(book)
        await library.open()
        let other = try await start(book, in: library, day: day)
        book.edit(other) { $0.blocks[0].text = "清晨" }
        try await book.finish()
        let target = try await start(book, in: library, day: day)
        let store = try XCTUnwrap(book.store)
        let startBlock = try XCTUnwrap(book.passages.last?.blocks.first)
        let otherBlock = try XCTUnwrap(book.passages.first?.blocks.first)
        book.anchor = InsertionPoint(passageID: target, blockID: startBlock.id, offset: 0)
        book.focusBlock = nil

        let photo = root.appending(path: "sample.png"), bytes = try samplePNG()
        try bytes.write(to: photo)
        var copied: [MediaFile] = []
        let began = Date()
        let batch = try XCTUnwrap(book.importPhotos([photo, photo, photo]) { url, media, access in
            // Keep typing elsewhere while the first file is still arriving.
            if copied.isEmpty {
                book.edit(other) { $0.blocks[0].text += "有雨" }
                book.anchor = InsertionPoint(passageID: other, blockID: otherBlock.id, offset: 4)
            }
            let draft = try await store.entry(day)
            XCTAssertEqual(draft?.media, copied)
            let file = try await DesktopMedia.importPhoto(url, into: media, access: access)
            copied.append(file)
            if copied.count == 3 {
                media.session.lock()
                media.session.activate(nil)
            }
            return file
        })
        let submitted = Date()
        await batch.value
        let draft = try await store.entry(day)
        let part = try XCTUnwrap(draft?.passages.first { $0.id == target })
        XCTAssertEqual(copied.count, 3)
        XCTAssertEqual(part.media, Array(copied.prefix(2)))
        XCTAssertEqual(part.blocks.filter { $0.kind == .photo }.count, 1)
        XCTAssertTrue((began...submitted).contains(try XCTUnwrap(part.beganAt)))
        XCTAssertEqual(draft?.passages.first { $0.id == other }?.plainText, "清晨有雨")
        XCTAssertEqual(book.anchor?.blockID, otherBlock.id)
        XCTAssertNil(book.focusBlock)
        XCTAssertFalse(store.media.hasActiveWrites)
        for file in part.media { XCTAssertEqual(try store.media.load(file), bytes) }
        let stale = try XCTUnwrap(copied.last)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.media.url(for: stale).path))
        try await book.finish()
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

    private func preview(_ blocks: [DiaryBlock], term: String) throws -> DesktopSearchPreview {
        let passage = Passage(blocks: blocks)
        let entry = JournalEntry(day: Day(.now), passages: [passage])
        var search = SearchDay(key: entry.day.description, query: JournalQuery(term), media: .all,
                               ordinary: 0, additional: 0)
        try search.consider(passage.plainText, part: 0, late: false, simple: false)
        let match = try XCTUnwrap(search.result())
        return try XCTUnwrap(DesktopSearchPreview(match, in: entry))
    }

    func testPreviewMarksOnlySourceCharactersAcrossCaptionsAndGaps() throws {
        let first = DiaryBlock(text: "雨过天晴。\r\n👩‍👧一起走到桥")
        let caption = DiaryBlock(kind: .photo, text: "边的Cafe\u{301}，洗了个脚。", assets: [MediaFile(name: "桥.jpg")])
        let blocks = [first, DiaryBlock(), caption]
        let phrase = try preview(blocks, term: "“桥\n边”")
        XCTAssertEqual(phrase.firstBlock, first.id)
        XCTAssertEqual(phrase.marks[first.id], [(first.text as NSString).range(of: "桥")])
        XCTAssertEqual(phrase.marks[caption.id], [NSRange(location: 0, length: 1)])
        let nearby = try preview(blocks, term: "洗脚")
        XCTAssertEqual(nearby.firstBlock, caption.id)
        XCTAssertNil(nearby.marks[first.id])
        let ns = caption.text as NSString
        XCTAssertEqual(nearby.marks[caption.id], [ns.range(of: "洗"), ns.range(of: "脚")])
        let decorated = try preview(blocks, term: "CAFE")
        XCTAssertEqual(decorated.marks[caption.id], [ns.range(of: "Cafe\u{301}")])
        XCTAssertEqual(decorated.render(caption).string, caption.text)
    }

    func testLongPreviewBringsTheMarkedLineIntoViewWithoutRewritingBlankLines() async throws {
        let original = String(repeating: "街角有一家面包店。\n\n", count: 60) + "只有末班车还亮着灯。\n\n" +
            String(repeating: "一路走回去。\n", count: 40)
        let block = DiaryBlock(text: original)
        let hit = try preview([block], term: "末班车")
        let store = try JournalStore(folder: isolatedRoot())
        let entry = JournalEntry(day: Day(.now), passages: [hit.passage])
        let page = DesktopPage(book: DesktopBook(), store: store, entry: entry,
                               size: CGSize(width: 480, height: 460), role: .preview, active: true, hit: hit)
        let view = NSHostingView(rootView: page.frame(width: 480, height: 460))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 480, height: 460),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        await Task.yield()
        view.layoutSubtreeIfNeeded()
        let ink = try XCTUnwrap(text(in: view))
        let scroll = try XCTUnwrap(ink.enclosingScrollView)
        XCTAssertFalse(scroll.hasVerticalScroller)
        let layout = try XCTUnwrap(ink.layoutManager)
        let index = (original as NSString).range(of: "末班车").location
        let glyph = layout.glyphIndexForCharacter(at: index)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        XCTAssertTrue(ink.visibleRect.contains(CGPoint(x: 1, y: line.midY)), "\(ink.visibleRect) / \(line)")
        XCTAssertEqual(ink.string, original)
        XCTAssertLessThan(line.minY / 60, 54)
        XCTAssertEqual(ink.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, InkTone.gold.color)
        XCTAssertFalse(ink.isEditable)
        let article = JournalTypography.page(block, editing: false)
        XCTAssertNotEqual(article.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, InkTone.gold.color)
        let blank = (original as NSString).range(of: "\n\n").location + 1
        let style = try XCTUnwrap(article.attribute(.paragraphStyle, at: blank, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(style.maximumLineHeight, 0)
        XCTAssertLessThan(style.maximumLineHeight, 18)
    }

    func testReferenceKeepsMatchedVersionAndSkipsItsDayWhenTurning() async throws {
        let root = try isolatedRoot()
        let recent = try XCTUnwrap(Day("2024-06-13"))
        let held = try XCTUnwrap(Day("2024-06-12"))
        let early = try XCTUnwrap(Day("2024-06-11"))
        do {
            let db = try JournalDatabase(folder: root)
            for day in [recent, held, early] {
                let at = day.date(in: .gmt)
                let part = Passage(beganAt: at, blocks: [DiaryBlock(text: "海边的长椅。")])
                var entry = JournalEntry(day: day, passages: [part])
                entry.seal(at: at.addingTimeInterval(60))
                if day == held {
                    entry.late = [Passage(beganAt: at, blocks: [DiaryBlock(text: "木槿开了。")])]
                }
                try db.put(entry)
            }
        }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        book.searchHistory()
        let results = try await store.matches("木槿")
        let hit = try XCTUnwrap(results.first)
        XCTAssertTrue(hit.late)
        book.pin(hit.id, in: store, late: hit.late)
        try await waitForPage { book.reference?.day == held }
        XCTAssertTrue(book.referenceLate)
        book.read(recent, in: store)
        try await waitForPage { book.page?.day == recent }
        book.showingReference = true
        book.step(1)
        try await waitForPage { book.page?.day == early }
        XCTAssertTrue(book.comparing)
        XCTAssertFalse(book.showingReference)
        XCTAssertTrue(book.referenceLate)
        book.unpin()
        XCTAssertFalse(book.referenceLate)

        book.read(held, in: store, late: true)
        try await waitForPage { book.page?.day == held }
        book.pin(held, in: store)
        XCTAssertNil(book.page)
        XCTAssertTrue(book.referenceLate)
        var changed = try XCTUnwrap(book.reference)
        changed.late = []
        book.receive(changed)
        XCTAssertFalse(book.referenceLate)
        XCTAssertEqual(book.reference, changed)
        book.read(held, in: store)
        try await waitForPage { book.page?.day == held }
        XCTAssertNil(book.reference)
        XCTAssertEqual(book.readingDays, [recent, held, early])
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
        book.pin(prior, in: store)
        try await waitForPage { book.reference?.day == prior }
        book.read(first, in: store, anniversary: today)
        try await expect(first)
        XCTAssertEqual(book.readingDays, [first])
        book.home()
        XCTAssertTrue(book.searching)
        XCTAssertFalse(book.menu)
        library.detach(book)
        XCTAssertNil(library.history.visited)
        let marks = try await store.skyHistory(today: today)
        XCTAssertEqual(marks.1, today)
    }
}
