import CryptoKit
import UIKit
import XCTest
@testable import Diary

private actor SampleFaceKeys: FaceKeyStore {
    private var keys: [UUID: SymmetricKey] = [:]
    private var onRemove: (@MainActor @Sendable () async -> Void)?
    private(set) var requests = 0
    func add(_ key: SymmetricKey, for id: UUID) { keys[id] = key }
    func read(_ id: UUID) throws -> SymmetricKey {
        requests += 1
        guard let key = keys[id] else { throw LockIssue.faceChanged }
        return key
    }
    func duringRemoval(_ action: @escaping @MainActor @Sendable () async -> Void) { onRemove = action }
    func remove(_ id: UUID) async {
        let action = onRemove
        onRemove = nil
        await action?()
        keys[id] = nil
    }
    func changeEnrollment() { keys.removeAll() }
}

final class WritingTests: XCTestCase {
    @MainActor func testWindowReleasesPlacesOutsideASwiftTask() async {
        // UIKit can drop the last window reference on a run-loop callback.
        await withCheckedContinuation { finished in
            DispatchQueue.main.async {
                weak var released: Places?
                autoreleasepool {
                    let places = Places()
                    released = places
                    places.forget()
                }
                XCTAssertNil(released)
                finished.resume()
            }
        }
    }

    @MainActor func testReadingPositionKeepsTheSameLineWhenTheWindowNarrows() throws {
        let scroll = UIScrollView()
        let ink = InkTextView()
        ink.isScrollEnabled = false
        ink.font = .systemFont(ofSize: 17)
        ink.text = String(repeating: "雨落在屋檐上，街角的小树轻轻地摇。", count: 240)
        scroll.addSubview(ink)
        func resize(_ width: CGFloat) {
            scroll.frame = CGRect(x: 0, y: 0, width: width, height: 430)
            let size = ink.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            ink.frame = CGRect(x: 0, y: 190, width: width, height: size.height)
            scroll.contentSize = CGSize(width: width, height: ink.frame.maxY + 1200)
            scroll.layoutIfNeeded()
            ink.layoutIfNeeded()
        }
        resize(544)
        scroll.contentOffset.y = 680
        let point = CGPoint(x: scroll.bounds.midX, y: scroll.bounds.minY + 64)
        let location = try XCTUnwrap(ink.closestPosition(to: scroll.convert(point, to: ink)))
        let index = ink.offset(from: ink.beginningOfDocument, to: location)
        let height = ink.convert(ink.caretRect(for: location), to: scroll).midY - scroll.contentOffset.y
        let selected = NSRange(location: index, length: 3)
        ink.selectedRange = selected
        let anchor = PaperPosition()
        anchor.remember(scroll)
        resize(336)
        anchor.restore(scroll)
        let newLocation = try XCTUnwrap(ink.position(from: ink.beginningOfDocument, offset: index))
        let current = ink.convert(ink.caretRect(for: newLocation), to: scroll).midY - scroll.contentOffset.y
        XCTAssertEqual(current, height, accuracy: 1)
        XCTAssertEqual(ink.selectedRange, selected)
    }

    @MainActor func testReferenceSurvivesResizeAndOnlyTheRightPageCanWrite() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Notebook(store: try JournalStore(folder: root), locate: false)
        let day = Day(.now)
        let prior = day.date(in: .gmt) - 3 * 86400
        let old = try await Sample.write(book.store, [Sample.note("昨天的画", at: prior)], at: prior, mode: .seal)
        try await book.load()
        let wide = CGSize(width: 1194, height: 834)
        book.updateViewport(size: wide, scale: 2)
        XCTAssertEqual(book.viewport, wide)
        try await book.read(old.day)
        book.keepReference()
        XCTAssertTrue(book.returning)
        book.close()
        try await book.start(day)
        let ticket = try XCTUnwrap(book.session)
        let draft = Sample.note("今天又见到它", at: .now)
        book.replace([draft])
        XCTAssertEqual(book.viewport.width, wide.width / 2)
        XCTAssertEqual(book.reference?.passages, old.passages)
        book.keepReference()
        book.updateViewport(size: CGSize(width: 419, height: 810), scale: 2)
        XCTAssertEqual(book.viewport.width, 419)
        XCTAssertEqual(book.session?.id, ticket.id)
        XCTAssertEqual(book.visible.first?.id, draft.id)
        XCTAssertEqual(book.reference?.day, old.day)
        book.updateViewport(size: wide, scale: 2)
        try await book.finish()
        XCTAssertNil(book.neighbor(of: day, older: true))
        let saved = try await book.store.entry(old.day)
        XCTAssertEqual(saved, old)
        book.close()
        try await book.read(old.day)
        XCTAssertNil(book.reference)
        XCTAssertEqual(book.viewport, wide)
        XCTAssertEqual(book.page, old)
    }

    @MainActor func testPageMeasureFitsPhotographsInsideTheTextAndKeepsPhoneMargins() throws {
        let wide = PaperMeasure(width: 1194, room: 0, pad: true)
        XCTAssertTrue(PaperMeasure.toolsFit(in: CGSize(width: 1194, height: 299)))
        XCTAssertFalse(PaperMeasure.toolsFit(in: CGSize(width: 605, height: 780)))
        XCTAssertFalse(PaperMeasure.toolsFit(in: CGSize(width: 1194, height: 212)))
        XCTAssertGreaterThanOrEqual(wide.inset - PaperMeasure.paletteWidth, 24)
        let landscape = MediaFile(name: "海.jpg", width: 1500, height: 1000)
        let portrait = MediaFile(name: "树.jpg", width: 900, height: 1600)
        let photo = DiaryBlock(kind: .photo, assets: [landscape])
        let row = try XCTUnwrap(wide.rows(for: photo).first)
        XCTAssertEqual(wide.inset * 2 + wide.text, 1194, accuracy: 0.01)
        for width: CGFloat in [390, 605, 683, 834, 984] {
            XCTAssertEqual(PaperMeasure.headerOverlap(width: width, late: false, room: 1), 0)
        }
        XCTAssertEqual(PaperMeasure.headerOverlap(width: 1080, late: true, room: 1), 0)
        XCTAssertGreaterThan(PaperMeasure.headerOverlap(width: 1194, late: true, room: 1), 70)
        XCTAssertEqual((wide.text - row.height * 1.5) / 2, 40, accuracy: 0.01)
        let tall = DiaryBlock(kind: .photo, assets: [portrait])
        XCTAssertEqual(try XCTUnwrap(wide.rows(for: tall).first).height, 360, accuracy: 0.01)
        let group = DiaryBlock(kind: .photo, assets: [landscape, portrait, landscape, portrait])
        let rows = wide.rows(for: group)
        XCTAssertEqual(rows.flatMap(\.photos), group.assets)
        for row in rows {
            let width = row.photos.reduce(CGFloat(0)) { $0 + row.height * DiaryImages.ratio($1) }
            XCTAssertLessThanOrEqual(width + CGFloat(row.photos.count - 1) * DiaryImages.gap, wide.text + 0.01)
        }
        for width: CGFloat in [320, 390, 440] {
            let phone = PaperMeasure(width: width, room: 0, pad: false)
            let narrow = PaperMeasure(width: width, room: 0, pad: true)
            XCTAssertEqual(phone.inset, width * 0.107, accuracy: 0.01)
            XCTAssertEqual(phone.text, narrow.text)
            XCTAssertEqual(try XCTUnwrap(phone.rows(for: photo).first).height, phone.text / 1.5, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(phone.rows(for: tall).first).height, phone.text * 1.55, accuracy: 0.01)
            XCTAssertLessThanOrEqual(try XCTUnwrap(narrow.rows(for: photo).first).height * 1.5, narrow.text + 0.01)
        }
    }

    @MainActor func testNeighborChangeDoesNotStrandAnOpenPageDuringRefresh() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Notebook(store: try JournalStore(folder: root), locate: false)
        let t = Day(.now).date(in: .gmt)
        let other = try await Sample.write(book.store, [Sample.note("桥下", at: t - 86400)], at: t - 86400)
        let first = try await Sample.write(book.store, [Sample.note("天阴", at: t)], at: t)
        try await book.load()
        try await book.read(first.day)
        let latest = try await Sample.write(book.store, [Sample.note("见到夕阳", at: t + 2)], at: t + 2)
        // The other window commits a second date at the first suspension.
        let change = Task { @MainActor in book.receiveChange(other) }
        try await book.refresh()
        await change.value
        for _ in 0..<100 where book.page != latest { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(book.page, latest)
        XCTAssertEqual(book.visible.first?.plainText, "见到夕阳")
        XCTAssertEqual(book.days, [first.day, other.day])
    }

    @MainActor func testWindowsShareOneWriterAndObserverButKeepIndependentReaders() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = LibraryWindows(lock: PrivacyLock(storage: TestCredentials()))
        await windows.lock.start()
        let a = UUID(), b = UUID()
        windows.changePhase(a, to: .active, protectedData: true)
        windows.changePhase(b, to: .active, protectedData: true)
        async let first = windows.notebook(a, root: root, locate: false)
        async let second = windows.notebook(b, root: root, locate: false)
        let (writer, reader) = try await (first, second)
        XCTAssertFalse(writer === reader)
        XCTAssertTrue(writer.store === reader.store && writer.sync === reader.sync)
        XCTAssertTrue(windows.lock.store === writer.store)
        XCTAssertTrue(writer.claimSettings())
        windows.lock.settingUp = true
        XCTAssertFalse(reader.claimSettings())
        reader.releaseSettings()
        XCTAssertTrue(writer.ownsSettings && windows.lock.settingUp)
        writer.releaseSettings()
        XCTAssertTrue(reader.claimSettings())
        do { try await writer.start(); XCTFail() } catch JournalFailure.busy {}
        if writer.writing { try await writer.finish() }
        reader.releaseSettings()
        XCTAssertFalse(windows.lock.settingUp)
        writer.setWindowActivity(active: true, limited: true)
        XCTAssertTrue(writer.watchesSharedFolder && reader.sync.limited)
        writer.setWindowActivity(active: true, limited: false)
        reader.setWindowActivity(active: true, limited: false)
        XCTAssertTrue(writer.watchesSharedFolder)
        XCTAssertFalse(reader.watchesSharedFolder)
        let day = WritingWindow().today
        try await writer.start(day)
        XCTAssertFalse(reader.claimSettings())
        reader.releaseSettings()
        do { try await reader.start(day); XCTFail() } catch JournalFailure.busy {}
        XCTAssertTrue(writer.writing)
        XCTAssertFalse(reader.writing)
        let note = Sample.note("窗外的雨", at: .now)
        writer.replace([note])
        await writer.flush()
        for _ in 0..<100 where !reader.days.contains(day) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(reader.days, [day])
        try await reader.read(day)
        writer.replace([Sample.note("雨停了", at: .now)])
        XCTAssertEqual(reader.visible.first?.plainText, "窗外的雨")
        try await writer.finish()
        for _ in 0..<100 where reader.visible.first?.plainText != "雨停了" { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(reader.visible.first?.plainText, "雨停了")
        let link = FolderLink(bookmark: Data([1]), name: "隔离目录")
        try await writer.store.chooseSync(folderID: UUID().uuidString, link: link)
        try await writer.start(day)
        writer.replace([Sample.note("关窗前的一行", at: .now)])
        windows.changePhase(a, to: .background, protectedData: true)
        writer.setWindowActivity(active: false, limited: true)
        XCTAssertFalse(windows.lock.concealed || windows.lock.inBackground)
        XCTAssertTrue(reader.watchesSharedFolder && reader.sync.active && !reader.sync.limited)
        // In low power mode a resumed pass reads the local bookmark only.
        reader.setWindowActivity(active: true, limited: true)
        guard reader.sync.limited else { return XCTFail("应仅从本地读取书签") }
        XCTAssertNil(reader.sync.link)
        windows.disconnect(a)
        for _ in 0..<100 where reader.sync.link == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(reader.sync.link, link)
        try await reader.start(day)
        XCTAssertTrue(reader.writing && reader.sync.active)
        XCTAssertEqual(reader.visible.first?.plainText, "关窗前的一行")
        windows.changePhase(b, to: .background, protectedData: true)
        XCTAssertTrue(windows.lock.inBackground)
    }

    @MainActor func testLockedVisitAndReviewBelongToOneWindow() async throws {
        let root = Sample.root(), url = root.appending(path: "Notebook")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = PrivacyLock(storage: TestCredentials())
        let windows = LibraryWindows(lock: gate)
        await gate.start()
        let a = UUID(), b = UUID()
        windows.changePhase(a, to: .active, protectedData: true)
        windows.changePhase(b, to: .active, protectedData: true)
        let card = try await gate.prepare(.firstSetup, password: "123456", kind: .sixDigits,
                                          settings: .init(method: .password))
        let setup = try XCTUnwrap(card)
        try await gate.confirm(setup.groups[setup.challenge])
        let left = try await windows.notebook(a, root: url, locate: false)
        let right = try await windows.notebook(b, root: url, locate: false)
        let prior = Date.now - 3 * 86400
        let old = try await Sample.write(left.store, [Sample.note("原文", at: prior)], at: prior, mode: .seal)
        try await left.load()
        try await right.load()
        try await left.read(old.day)
        gate.lockNow()
        XCTAssertTrue(gate.covered)
        XCTAssertNil(left.skyHistory.access)
        XCTAssertNil(right.skyHistory.access)
        let key = try XCTUnwrap(gate.writingKey)
        do { _ = try await windows.desk(a, root: url, key: key, locate: false); XCTFail() } catch is CancellationError {}
        async let first = windows.desk(b, root: url, key: key, locate: false)
        async let second = windows.desk(b, root: url, key: key, locate: false)
        let (visit, duplicate) = try await (first, second)
        XCTAssertTrue(visit === duplicate)
        try await visit.start()
        let day = try XCTUnwrap(visit.session?.day)
        let fresh = try XCTUnwrap(visit.passages.first)
        let cursor = InkCursor(), view = UITextView()
        visit.bodyCursor = cursor
        let editor = InkEditor(block: fresh.blocks[0], passageID: fresh.id, editing: true,
                               requested: false, cursor: cursor) { previous, updated in
            var parts = visit.passages
            parts[0].replaceText(updated, replacing: previous, at: .now)
            visit.replace(parts)
        }
        let delegate = editor.makeCoordinator()
        defer { withExtendedLifetime(delegate) {} }
        delegate.update(editor, view: view)
        delegate.textViewDidBeginEditing(view)
        view.setMarkedText("风", selectedRange: NSRange(location: 1, length: 0))
        delegate.textViewDidChange(view)
        XCTAssertTrue(visit.passages[0].isEmpty)
        gate.requestReview(visit.reviewTarget(day))
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(gate.review, .entry(day, passage: fresh.id))
        // A later marked update must also be captured without a keyboard resignation.
        view.setMarkedText("sheng", selectedRange: NSRange(location: 5, length: 0))
        delegate.textViewDidChange(view)
        XCTAssertEqual(visit.passages[0].plainText, "风")
        try await gate.unlock(password: "123456")
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(right.visible.first?.plainText, "风sheng")
        XCTAssertEqual(gate.status, .open)
        XCTAssertNil(gate.takeReview())
        XCTAssertEqual(left.page, old)
        XCTAssertEqual(right.visible.first?.id, fresh.id)
        XCTAssertTrue(left.days.contains(day))
        await visit.store.retireWriting()
    }

    @MainActor func testConflictRetainsVisibleInputUntilExplicitDismissal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = LibraryWindows(lock: PrivacyLock(storage: TestCredentials()))
        await windows.lock.start()
        let a = UUID(), b = UUID()
        windows.changePhase(a, to: .active, protectedData: true)
        windows.changePhase(b, to: .active, protectedData: true)
        let old = try await windows.notebook(a, root: root, locate: false)
        let book = try await windows.notebook(b, root: root, locate: false)
        let day = WritingWindow().today
        try await old.start(day)
        let original = try XCTUnwrap(old.session)
        let other = try JournalStore(folder: root)
        let ticket = try await other.begin(day)
        let saved = try await other.save([Sample.note("已存的一版", at: .now)], in: ticket, revision: 1, mode: .finish)
        let unsaved = Sample.note("还可以复制的文字", at: .now)
        old.replace([unsaved])
        await old.flush()
        XCTAssertTrue(old.writing && old.noticeAction != nil)
        XCTAssertEqual(old.visible.first?.id, unsaved.id)
        windows.disconnect(a)
        do { try await book.start(day); XCTFail() } catch is CancellationError {}
        XCTAssertFalse(old.writing)
        XCTAssertEqual(book.session?.id, original.id)
        XCTAssertEqual(book.visible.first?.id, unsaved.id)
        let action = try XCTUnwrap(book.noticeAction)
        book.notice = nil
        action.run(book)
        for _ in 0..<100 where book.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(book.writing)
        XCTAssertEqual(book.page, saved)
        try await book.start(day)
        XCTAssertEqual(book.session?.entry, saved)
    }

    @MainActor func testReviewOfNewWritingOnASealedDayOpensTheNewPassage() async throws {
        let root = Sample.root(), url = root.appending(path: "Notebook")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = PrivacyLock(storage: TestCredentials())
        await gate.start()
        let card = try await gate.prepare(.firstSetup, password: "123456", kind: .sixDigits,
                                          settings: .init(method: .password))
        let setup = try XCTUnwrap(card)
        try await gate.confirm(setup.groups[setup.challenge])
        let main = try JournalStore(folder: url, access: gate.access)
        let original = try await Sample.write(main, [Sample.note("封存原文")], mode: .seal)
        let book = Notebook(store: main, locate: false)
        gate.store = main
        gate.notebook = book
        try await main.remember(lights: [original.day], access: XCTUnwrap(gate.access.openID))
        try await book.load()
        XCTAssertEqual(book.skyHistory.lights, [original.day])
        try await book.read(original.day)
        gate.lockNow()
        XCTAssertTrue(book.skyHistory.lights.isEmpty)
        try await gate.unlock(password: "123456")
        XCTAssertEqual(book.skyHistory.lights, [original.day])
        XCTAssertEqual(book.page?.day, original.day)
        gate.lockNow()
        let visit = try WritingInbox.begin(beside: url, publicKey: XCTUnwrap(gate.writingKey))
        let note = Sample.note("刚刚写下的另存段")
        _ = try await Sample.write(visit, [note])
        await visit.retireWriting()
        gate.requestReview(.entry(original.day, passage: note.id))
        try await gate.unlock(password: "123456")
        XCTAssertEqual(book.skyHistory.lights, [original.day])
        XCTAssertNil(gate.takeReview())
        XCTAssertEqual(book.visible.map(\.id), [note.id])
        XCTAssertEqual(book.page?.passages, original.passages)
        XCTAssertEqual(book.page?.sealedAt, original.sealedAt)
    }

    @MainActor func testFailedFinalWriteKeepsLiveEditorAndSingleSuccessfulRetry() async throws {
        let fm = FileManager.default
        let root = Sample.root(), url = root.appending(path: "Notebook")
        defer { try? fm.removeItem(at: root) }
        let storage = TestCredentials()
        let gate = PrivacyLock(storage: storage)
        await gate.start()
        let card = try await gate.prepare(.firstSetup, password: "123456", kind: .sixDigits,
                                          settings: .init(method: .password))
        let setup = try XCTUnwrap(card)
        try await gate.confirm(setup.groups[setup.challenge])
        gate.lockNow()
        let cycle = gate.lockCycle
        let desk = try WritingInbox.begin(beside: url, publicKey: XCTUnwrap(gate.writingKey))
        let book = Notebook(store: desk, locate: false)
        gate.capture = book
        try await book.start()
        let day = try XCTUnwrap(book.page?.day)
        let note = Sample.note("第一版", at: .now)
        book.replace([note])
        await book.flush()
        let folder = try XCTUnwrap(WritingInbox.pending(url).first)
        let file = folder.appending(path: "Passages")
        let save = folder.appending(path: "Prior")
        // A failed atomic publish must not rotate the editor or expose old pages.
        try fm.moveItem(at: file, to: save)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        var latest = note
        latest.blocks[0].text = "还没存下的最后几个字"
        book.replace([latest])
        gate.requestReview(.entry(day))
        do { try await gate.unlock(password: "123456"); XCTFail() } catch {}
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.access.locked)
        XCTAssertEqual(gate.lockCycle, cycle)
        XCTAssertTrue(book.writing)
        XCTAssertEqual(book.passages.first?.plainText, latest.plainText)
        gate.cancelReview()
        try fm.removeItem(at: file)
        try fm.moveItem(at: save, to: file)
        book.preserveDraft()
        await book.flush()
        gate.requestReview(.entry(day))
        try await gate.unlock(password: "123456")
        XCTAssertEqual(gate.takeReview(), .entry(day))
        XCTAssertNil(gate.takeReview())
        await desk.retireWriting()
        let main = try JournalStore(folder: url, access: gate.access)
        let merged = try await main.receiveWriting() == nil
        XCTAssertTrue(merged)
        let entry = try await main.entry(day)
        XCTAssertEqual(entry?.passages.map(\.plainText), [latest.plainText])
    }

    func testLockedVisitCannotMoveRemoveOrOverwriteAnEarlierDay() async throws {
        let root = Sample.root(), url = root.appending(path: "Notebook")
        defer { try? FileManager.default.removeItem(at: root) }
        let master = SymmetricKey(size: .bits256)
        let desk = try WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(master))
        let time = Sample.midday
        let first = try await desk.begin(at: time, zone: .gmt)
        let text = Sample.note("同一页")
        _ = try await desk.save([text], in: first, revision: 1, mode: .draft, at: time, zone: .gmt)
        do { try await desk.remove(first, at: time, zone: .gmt); XCTFail() } catch JournalFailure.busy {}
        do { _ = try await desk.move(text.id, in: first, at: time, zone: .gmt); XCTFail() } catch JournalFailure.busy {}
        do {
            _ = try await desk.save([text], in: first, revision: 2, mode: .seal, at: time, zone: .gmt)
            XCTFail()
        } catch JournalFailure.busy {}
        let next = time + 86_400
        do {
            _ = try await desk.changeDay(to: JournalEntry(day: Day(next, zone: .gmt)), from: first, parts: [text],
                                          revision: 2, at: next, zone: .gmt)
            XCTFail()
        } catch JournalFailure.busy {}
        _ = try await desk.save([text], in: first, revision: 2, mode: .finish, at: next, zone: .gmt)
        let current = try await desk.entry(first.day)
        XCTAssertEqual(current?.passages.first?.plainText, text.plainText)
        do { _ = try await desk.begin(at: next, zone: .gmt); XCTFail() } catch JournalFailure.busy {}
        await desk.retireWriting()
        let main = try JournalStore(folder: url, access: VaultSession(master))
        let ok = try await main.receiveWriting() == nil
        XCTAssertTrue(ok)
        let days = try await main.days()
        XCTAssertEqual(days, [first.day])
    }

    @MainActor
    func testOwnerAndOriginalKeyRecoverWithoutFaceAndWithoutPasswordReset() async throws {
        let storage = TestCredentials()
        let code = RecoveryCode()
        let item = try LockCredential(password: "123456", kind: .sixDigits, recovery: code)
        await storage.set(item)
        final class Owner { var allowed = false }
        let owner = Owner()
        let gate = PrivacyLock(storage: storage, verifyFace: { throw LockIssue.faceUnavailable },
                               verifyOwner: { owner.allowed })
        await gate.start()
        XCTAssertEqual(gate.options, LockOptions())
        do { try await gate.unlock(password: "123456"); XCTFail() } catch LockIssue.faceUnavailable {}
        do { try await gate.unlock(recovery: code.compact); XCTFail() } catch LockIssue.ownerFailed {}
        owner.allowed = true
        do { try await gate.unlock(recovery: RecoveryCode().compact); XCTFail() } catch LockIssue.invalidKey {}
        XCTAssertEqual(gate.status, .locked)
        try await gate.unlock(recovery: code.compact)
        let original = try item.master(password: "123456")
        XCTAssertEqual(try gate.access.read(), original)
        gate.lockNow()
        XCTAssertNotNil(gate.writingKey)
        do { try await gate.unlock(password: "123456"); XCTFail() } catch LockIssue.faceUnavailable {}
        _ = try await gate.prepare(.recovery(code.compact), password: "110011", kind: .sixDigits)
        XCTAssertEqual(try gate.access.read(), original)
        let updated = try await storage.load()
        XCTAssertEqual(try updated?.master(recovery: code.compact), original)
        XCTAssertEqual(try updated?.master(password: "110011"), original)
        try await gate.configure(.init(method: .password, minutes: 5), password: "110011")
        gate.lockNow()
        try await gate.unlock(password: "110011")
        XCTAssertEqual(try gate.access.read(), original)
    }

    @MainActor
    func testDisableDuringFaceKeyCleanupNeverAsksForDeletedCredential() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestCredentials()
        let keys = SampleFaceKeys()
        let gate = PrivacyLock(storage: storage, faceKeys: keys, verifyFace: { true })
        await gate.start()
        let store = try JournalStore(folder: root, access: gate.access)
        gate.store = store
        let page = try await Sample.write(store, [Sample.note("仍在原处")], mode: .seal)
        let result = try await gate.prepare(.firstSetup, password: "123456", kind: .sixDigits,
                                            settings: .init(method: .face, minutes: 0))
        let card = try XCTUnwrap(result)
        try await gate.confirm(card.groups[card.challenge])
        await keys.duringRemoval {
            let saved = await storage.stored
            XCTAssertNil(saved)
            XCTAssertFalse(gate.enabled)
            gate.leave(protectedData: false)
            XCTAssertNotEqual(gate.status, .locked)
            XCTAssertFalse(gate.access.locked)
            // Model an unavailable store while file protection is in force.
            gate.access.lock()
            await store.closeIfLocked()
        }
        do {
            try await gate.disable(password: "123456")
            XCTFail("文件不可访问时不能展示日记")
        } catch JournalFailure.storage {}
        XCTAssertFalse(gate.enabled)
        XCTAssertEqual(gate.status, .unavailable)
        XCTAssertTrue(gate.covered)
        await gate.start()
        XCTAssertEqual(gate.status, .unavailable)
        gate.access.activate(nil)
        gate.protectedDataReturned(active: true)
        await gate.start()
        XCTAssertEqual(gate.status, .open)
        XCTAssertFalse(gate.covered)
        let restored = try await store.entry(page.day)
        XCTAssertEqual(restored, page)
    }

    @MainActor
    func testQuickFaceAndPasswordFallbackAreSeparateFromTwoFactor() async throws {
        let storage = TestCredentials()
        let faceKeys = SampleFaceKeys()
        let gate = PrivacyLock(storage: storage, faceKeys: faceKeys, verifyFace: { true })
        await gate.start()
        let result = try await gate.prepare(.firstSetup, password: "123456", kind: .sixDigits,
                                            settings: .init(method: .face, minutes: 0))
        let card = try XCTUnwrap(result)
        try await gate.confirm(card.groups[card.challenge])
        let master = try gate.access.read()
        let now = ContinuousClock.now
        gate.deactivate()
        gate.activate(at: now, protectedData: true)
        XCTAssertFalse(gate.covered)
        gate.leave(at: now)
        XCTAssertTrue(gate.access.locked)
        gate.activate(at: now, protectedData: true)
        try await gate.unlockWithFace()
        XCTAssertEqual(try gate.access.read(), master)
        let count = await faceKeys.requests
        XCTAssertEqual(count, 1)
        gate.lockNow()
        await faceKeys.changeEnrollment()
        do { try await gate.unlockWithFace(); XCTFail() } catch LockIssue.faceChanged {}
        XCTAssertTrue(gate.covered)
        try await gate.unlock(password: "123456")
        try await gate.configure(gate.options, password: "123456", renew: true)
        gate.lockNow()
        try await gate.unlockWithFace()
        try await gate.configure(.init(method: .both, minutes: 7), password: "123456")
        let next = PrivacyLock(storage: storage, faceKeys: faceKeys, verifyFace: { false })
        await next.start()
        XCTAssertEqual(next.options.minutes, 7)
        do { try await next.unlockWithFace(); XCTFail() } catch LockIssue.faceChanged {}
        do { try await next.unlock(password: "123456"); XCTFail() } catch LockIssue.faceFailed {}
        XCTAssertTrue(next.access.locked)
    }

    @MainActor
    func testBackgroundTimeExcludesSystemPanelsAndDoesNotExtendOnRepeatedLeave() async throws {
        let storage = TestCredentials()
        var item = try LockCredential(password: "123456", kind: .sixDigits, recovery: RecoveryCode())
        item.options = LockOptions(method: .password, minutes: 7)
        await storage.set(item)
        let gate = PrivacyLock(storage: storage, verifyFace: { XCTFail(); return false })
        await gate.start()
        try await gate.unlock(password: "123456")
        let t = ContinuousClock.now
        gate.leave(at: t)
        gate.activate(at: t + .seconds(419), protectedData: true)
        XCTAssertFalse(gate.covered)
        gate.leave(at: t + .seconds(500))
        gate.leave(at: t + .seconds(600))
        gate.activate(at: t + .seconds(920), protectedData: true)
        XCTAssertEqual(gate.status, .locked)
        try await gate.unlock(password: "123456")
        try await gate.configure(.init(method: .password, minutes: nil), password: "123456")
        gate.leave(at: t + .seconds(999))
        gate.activate(at: t + .seconds(100000), protectedData: true)
        XCTAssertFalse(gate.covered)
        gate.protectedDataReturned(active: true)
        XCTAssertTrue(gate.covered)
    }

    func testMissingRecordingReceiptInLockedVisitKeepsAuthenticatedSoundAndText() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "主库")
        let key = SymmetricKey(size: .bits256)
        let day = Day(Sample.midday, zone: .gmt)
        let main = try JournalStore(folder: folder, access: VaultSession(key))
        let writer = try WritingInbox.begin(beside: folder, publicKey: WritingEnvelope.publicKey(key))
        let note = Sample.note("旁边的文字")
        try await Sample.write(writer, [note])
        let draft = try RecordingDraft(store: writer, day: day)
        let sound = draft.file(duration: 2)
        let original = Data(repeating: 78, count: 4800)
        try original.write(to: draft.input)
        try await draft.commit(sound, to: writer.media)
        try FileManager.default.removeItem(at: draft.folder.appending(path: sound.id.uuidString + ".info"))
        await writer.retireWriting()
        let result = try await main.receiveWriting()
        XCTAssertEqual(result, JournalStore.interruptedNotice)
        XCTAssertTrue(try WritingInbox.pending(folder).isEmpty)
        let entry = try await main.entry(day)
        XCTAssertEqual(entry?.passages, [note])
        let file = main.media.directory.appending(path: "Interrupted-" + sound.id.uuidString + ".m4a")
        XCTAssertNotEqual(try Data(contentsOf: file), original)
        try await main.removeProtection {}
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testFinalReceiptWithoutAudioDoesNotHoldOtherWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = Day(Sample.midday, zone: .gmt)
        for locked in [false, true] {
            let url = root.appending(path: UUID().uuidString)
            let master = SymmetricKey(size: .bits256)
            let main = try JournalStore(folder: url, access: VaultSession(locked ? master : nil))
            let writer = try locked ? WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(master)) : main
            let note = Sample.note("随录音写下的字")
            try await Sample.write(writer, [note])
            var clips = [MediaFile]()
            for empty in [true, false] {
                let record = try RecordingDraft(store: writer, day: day)
                let clip = record.file(duration: 1.75)
                clips.append(clip)
                if empty { try Data().write(to: record.input) }
                do { try await record.commit(clip, to: writer.media); XCTFail() }
                catch JournalFailure.invalid { XCTAssertTrue(empty) }
                catch CocoaError.fileReadNoSuchFile { XCTAssertFalse(empty) }
            }
            if locked { await writer.retireWriting() }
            let notice = try await main.receiveWriting()
            XCTAssertEqual(notice, JournalStore.interruptedNotice)
            let again = try await main.receiveWriting()
            XCTAssertNil(again)
            let saved = try await main.entry(day)
            XCTAssertEqual(saved?.passages, [note])
            try await main.requireMergedWriting()
            if locked { try await main.removeProtection {} }
            for clip in clips {
                let file = main.media.directory.appending(path: "Interrupted-" + clip.id.uuidString + ".info")
                let receipt = try JSONDecoder().decode(RecordingDraft.Receipt.self, from: Data(contentsOf: file))
                XCTAssertEqual(receipt.file, clip)
            }
        }
    }

    func testRecordingOnlyVisitReturnsAfterRelaunchWithoutRewritingSeal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Notebook")
        let master = SymmetricKey(size: .bits256)
        let main = try JournalStore(folder: url, access: VaultSession(master))
        let original = try await Sample.write(main, [Sample.note("原页")], mode: .seal)
        let writer = try WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(master))
        let pending = try RecordingDraft(store: writer, day: original.day, began: Sample.midday + 3, zone: .gmt)
        let file = pending.file(duration: 5)
        let bytes = Data(repeating: 93, count: 12_345)
        try bytes.write(to: pending.input)
        await writer.retireWriting()
        do { try await pending.commit(file, to: writer.media); XCTFail("不能重开已锁定的落笔") } catch {}
        XCTAssertEqual(try WritingInbox.pending(url).count, 1)
        let received = try await main.receiveWriting() == nil
        let again = try await main.receiveWriting() == nil
        XCTAssertTrue(received && again)
        let page = try await main.entry(original.day)
        XCTAssertEqual(page?.passages, original.passages)
        XCTAssertEqual(page?.late.flatMap(\.media), [file])
        XCTAssertEqual(page?.unsealedLate, [try XCTUnwrap(page?.late.first?.id)])
        XCTAssertEqual(try main.media.load(file), bytes)
        XCTAssertTrue(try WritingInbox.pending(url).isEmpty)
    }

    func testPublicWriterCannotReadPriorSessionsAndMergesOnceAfterRelaunch() async throws {
        let fm = FileManager.default
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let url = root.appending(path: "Notebook")
        let master = SymmetricKey(size: .bits256)
        let key = try WritingEnvelope.publicKey(master)
        let main = try JournalStore(folder: url, access: VaultSession(master))
        let first = try await Sample.write(main, [Sample.note("以前的日记")])
        main.media.session.lock()
        await main.closeIfLocked()
        let writer = try WritingInbox.begin(beside: url, publicKey: key)
        let old = try await writer.entry(first.day)
        XCTAssertNil(old)
        let file = MediaFile(name: "voice.m4a", duration: 3)
        let bytes = Data(repeating: 0xaa, count: (1 << 20) + 17)
        try writer.media.save(bytes, as: file)
        var part = Sample.note("单独写下的新段落", at: Sample.midday + 20)
        part.blocks.append(DiaryBlock(kind: .audio, assets: [file]))
        let saved = try await Sample.write(writer, [part], at: Sample.midday + 20, mode: .draft)
        let incoming = try XCTUnwrap(WritingInbox.pending(url).first)
        let data = try Data(contentsOf: incoming.appending(path: "Passages"))
        XCTAssertNil(data.range(of: Data("单独写下的新段落".utf8)))
        XCTAssertFalse(fm.fileExists(atPath: incoming.appending(path: "Journal.sqlite").path))
        XCTAssertNotEqual(try Data(contentsOf: writer.media.url(for: file)), bytes)
        await writer.retireWriting()
        XCTAssertThrowsError(try writer.media.load(file))
        let other = try WritingInbox.begin(beside: url, publicKey: key)
        let dates = try await other.days()
        XCTAssertTrue(dates.isEmpty)
        _ = try await Sample.write(other, [Sample.note("另一次", at: Sample.midday + 30)], at: Sample.midday + 30)
        await other.retireWriting()
        let opened = try JournalStore(folder: url, access: VaultSession(master))
        let unreadable = WritingInbox.root(url).appending(path: UUID().uuidString)
        try Data([1]).write(to: unreadable)
        let firstPass = try await opened.receiveWriting() == nil
        XCTAssertFalse(firstPass)
        XCTAssertEqual(try WritingInbox.pending(url).map(\.lastPathComponent), [unreadable.lastPathComponent])
        try fm.removeItem(at: unreadable)
        let secondPass = try await opened.receiveWriting() == nil
        XCTAssertTrue(secondPass)
        XCTAssertTrue(try WritingInbox.pending(url).isEmpty)
        let merged = try await opened.entry(first.day)
        XCTAssertEqual(merged?.passages.map(\.plainText), ["以前的日记", "单独写下的新段落", "另一次"])
        XCTAssertEqual(merged?.passages[1].id, saved.passages.first?.id)
        XCTAssertEqual(try opened.media.load(file), bytes)
    }

    func testPendingIsBoundToOneLibraryAndVisitAndCannotChangeASeal() async throws {
        let fm = FileManager.default
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let url = root.appending(path: "Notebook")
        let master = SymmetricKey(size: .bits256)
        let key = try WritingEnvelope.publicKey(master)
        let main = try JournalStore(folder: url, access: VaultSession(master))
        let old = try await Sample.write(main, [Sample.note("原文")], mode: .seal)
        let draft = try WritingInbox.begin(beside: url, publicKey: key)
        let file = MediaFile(name: "image.jpg")
        var note = Sample.note("另存", at: Sample.midday + 1)
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        try draft.media.save(Data([1, 2, 3]), as: file)
        _ = try await Sample.write(draft, [note])
        await draft.retireWriting()
        let folder = try XCTUnwrap(WritingInbox.pending(url).first)
        let changed = folder.deletingLastPathComponent().appending(path: UUID().uuidString)
        try fm.moveItem(at: folder, to: changed)
        let rejected = try await main.receiveWriting() == nil
        XCTAssertFalse(rejected)
        try fm.moveItem(at: changed, to: folder)
        let header = folder.appending(path: "Envelope")
        let wrapped = try JSONDecoder().decode(WritingEnvelope.self, from: Data(contentsOf: header))
        let id = try XCTUnwrap(UUID(uuidString: folder.lastPathComponent))
        XCTAssertThrowsError(try wrapped.open(with: SymmetricKey(size: .bits256), id: id))
        let photo = draft.media.url(for: file)
        let ciphertext = try Data(contentsOf: photo)
        try Data(ciphertext.dropLast()).write(to: photo)
        let failed = try await main.receiveWriting() == nil
        XCTAssertFalse(failed)
        let stillSealed = try await main.entry(old.day)
        XCTAssertEqual(stillSealed, old)
        do { _ = try await main.backup(password: "sample"); XCTFail() } catch {}
        try ciphertext.write(to: photo)
        // Simulate interruption after the complete file was published, before COMMIT.
        try main.media.save(Data([1, 2, 3]), as: file)
        let complete = try await main.receiveWriting() == nil
        XCTAssertTrue(complete)
        let after = try await main.entry(old.day)
        XCTAssertEqual(after?.sealedAt, old.sealedAt)
        XCTAssertEqual(after?.passages, old.passages)
        XCTAssertEqual(after?.fixedIDs, old.fixedIDs)
        XCTAssertEqual(after?.late.map(\.plainText), ["另存"])
        XCTAssertEqual(after?.unsealedLate, [note.id])
    }
}
