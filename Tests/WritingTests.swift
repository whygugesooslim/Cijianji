import CryptoKit
import DiaryDomain
import UIKit
import XCTest
@testable import Diary

private actor SampleFaceKeys: FaceKeyStore {
    let accessIssue: LockIssue? = nil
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
    func testHostKeepsTestingSeparateFromTheDefaultLibrary() {
        XCTAssertEqual(DiaryMain.launch, .unitTests)
        #if targetEnvironment(simulator)
        let id = UUID()
        let ui = ["-DiaryUI", "-DiaryLibrary", id.uuidString]
        XCTAssertEqual(DiaryMain.destination(arguments: ui, environment: [:], xctestLoaded: false), .interface(id))
        for invalid in [["-DiaryUI"], ["-DiaryUI", "-DiaryLibrary", "Notebook"]] {
            XCTAssertEqual(DiaryMain.destination(arguments: invalid, environment: [:], xctestLoaded: true), .unitTests)
        }
        XCTAssertEqual(DiaryMain.destination(arguments: ["-DiaryLibrary", id.uuidString], environment: [:],
                                             xctestLoaded: false), .application)
        #endif
    }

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
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let book = Notebook(store: try JournalStore(folder: root), locate: false)
        let day = Day(.now)
        let prior = day.date(in: .gmt) - 3 * 86400
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800), format: format).pngData { _ in }
        let file = try await DiaryImages.store(png, in: book.store.media)
        var sketch = Sample.note("昨天的画", at: prior)
        sketch.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let old = try await Sample.write(book.store, [sketch], at: prior, mode: .seal)
        book.pausePredictions(true)
        try await book.load()
        let wide = CGSize(width: 1194, height: 834)
        book.updateViewport(size: wide, scale: 2)
        XCTAssertEqual(book.viewport, wide)
        try await book.read(old.day)
        book.keepReference()
        XCTAssertTrue(book.returning)
        book.close()
        DiaryImages.purgeAll()
        // Same window size on a different screen. The old bitmap must not be handed to the spread.
        book.updateViewport(size: wide, scale: 1)
        try await DiaryImages.$beforeDecode.withValue({ _ in
            await MainActor.run { book.updateViewport(size: wide, scale: 2) }
        }) { try await book.start(day) }
        let size = PaperMeasure.contentViewport(wide, paired: true, late: false, reference: true)
        let row = try XCTUnwrap(DiaryComposer.mediaTargets(in: old.passages, width: size.width,
                                                            viewportHeight: size.height, scale: 2).first)
        XCTAssertNotNil(book.referenceImages?.image(file, in: book.store.media, pixels: row.pixels))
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
        DiaryImages.purgeAll()
        try await DiaryImages.$beforeDecode.withValue({ _ in throw JournalFailure.unavailableMedia }) {
            do { try await book.read(old.day); XCTFail() } catch JournalFailure.unavailableMedia {}
        }
        XCTAssertNil(book.page)
        XCTAssertEqual(book.reference?.day, old.day)
        XCTAssertEqual(book.viewport.width, wide.width / 2)
        try await book.read(old.day)
        XCTAssertNil(book.reference)
        XCTAssertEqual(book.viewport, wide)
        XCTAssertEqual(book.page, old)

        // In a narrow window the visible reference survives deletion of the
        // hidden main page by the other writer.
        book.keepReference()
        book.close()
        book.updateViewport(size: CGSize(width: 419, height: 810), scale: 2)
        try await book.read(day)
        book.showingReference = true
        let deletion = try await book.store.begin(day)
        try await book.store.remove(deletion)
        try await book.refresh()
        XCTAssertEqual(book.page, old)
        XCTAssertNil(book.reference)
        XCTAssertFalse(book.showingReference)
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
        func content(_ width: CGFloat, _ height: CGFloat, paired: Bool = true, late: Bool = false) -> CGSize {
            PaperMeasure.contentViewport(CGSize(width: width, height: height), paired: paired, late: late, pad: true)
        }
        XCTAssertEqual(content(853, 810).width, 853)
        XCTAssertEqual(content(854, 810).width, 427)
        XCTAssertEqual(content(854, 328).width, 427)
        XCTAssertEqual(content(520, 810, paired: false).height - content(520, 810).height, 48)
        XCTAssertLessThan(content(1080, 810, paired: false, late: true).height, content(1080, 810, paired: false).height)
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
        defer { windows.updateResources(ResourceLimits.current) }
        windows.updateResources(.init(lowPower: true, thermal: .fair))
        writer.setWindowActivity(active: true)
        XCTAssertTrue(writer.watchesSharedFolder && reader.sync.limited)
        reader.setWindowActivity(active: true)
        windows.updateResources(.init(lowPower: false, thermal: .serious))
        XCTAssertTrue(reader.sync.limited)
        windows.updateResources(.init(lowPower: false, thermal: .fair, memoryPressure: true))
        XCTAssertTrue(writer.sync.limited && DiaryImages.constrained)
        windows.updateResources(.init(lowPower: false, thermal: .fair))
        XCTAssertFalse(reader.sync.limited || DiaryImages.constrained)
        XCTAssertTrue(writer.watchesSharedFolder)
        XCTAssertFalse(reader.watchesSharedFolder)
        // Focus changes between the resource notification and the queued pass.
        writer.setWindowActivity(active: false)
        XCTAssertTrue(reader.watchesSharedFolder && reader.sync.needsCheck)
        for _ in 0..<100 where reader.sync.needsCheck || reader.sync.running {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(reader.sync.needsCheck || reader.sync.running)
        writer.setWindowActivity(active: true)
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
        writer.setWindowActivity(active: false)
        XCTAssertFalse(windows.lock.concealed || windows.lock.inBackground)
        XCTAssertTrue(reader.watchesSharedFolder && reader.sync.active && !reader.sync.limited)
        // In low power mode a resumed pass reads the local bookmark only.
        windows.updateResources(.init(lowPower: true, thermal: .nominal))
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
        let local = WritingWindow(), today = local.today, yesterday = local.yesterday
        func years(before day: Day) -> [Day] {
            (1...16).compactMap { Day(String(day.year - $0) + day.description.suffix(6)) }
        }
        let dates = years(before: today)
        let prior = dates[0].date(in: .gmt), earlier = dates[1].date(in: .gmt)
        let past = try XCTUnwrap(years(before: yesterday).last).date(in: .gmt)
        try await Sample.write(left.store, [Sample.note("昨天的往事", at: past)], at: past, mode: .seal)
        let year = try await Sample.write(left.store, [Sample.note("更早", at: earlier)], at: earlier, mode: .seal)
        let old = try await Sample.write(left.store, [Sample.note("原文", at: prior)], at: prior, mode: .seal)
        try await left.load()
        try await right.load()
        try await left.read(old.day, revisit: .init(source: .home, today: today, bookmark: nil))
        XCTAssertEqual(right.skyHistory.visited, today)
        XCTAssertNil(right.page)
        XCTAssertNil(right.revisit)
        try await right.read(year.day, revisit: .init(source: .search, today: today, bookmark: nil))
        XCTAssertEqual(right.page, year)
        XCTAssertEqual(left.page, old)
        XCTAssertEqual(left.revisit?.source, .home)
        XCTAssertEqual(right.revisit?.source, .search)

        // Replay the mark from a window left open overnight. Its original
        // month and day still have an entry, so the store could accept it.
        left.skyHistory.visit(yesterday)
        XCTAssertEqual(right.skyHistory.visited, today)
        left.skyHistory.retain(in: left.days, pastYears: yesterday.pastYears(in: left.days), today: yesterday)
        XCTAssertEqual(right.skyHistory.visited, today)
        // The previous window's date can also be ahead after a time-zone change.
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        left.skyHistory.visit(Day(today.date(in: .gmt), zone: east))
        XCTAssertEqual(right.skyHistory.visited, today)
        await Task.yield()
        let retained = try await left.store.skyHistory(today: today)
        XCTAssertEqual(retained.1, today)
        gate.lockNow()
        XCTAssertTrue(gate.covered)
        XCTAssertNil(left.skyHistory.visited)
        XCTAssertNil(right.skyHistory.visited)
        XCTAssertNil(left.skyHistory.access)
        XCTAssertNil(right.skyHistory.access)
        let key = try XCTUnwrap(gate.writingKey)
        do { _ = try await windows.desk(a, root: url, key: key, locate: false); XCTFail() } catch is CancellationError {}
        async let first = windows.desk(b, root: url, key: key, locate: false)
        async let second = windows.desk(b, root: url, key: key, locate: false)
        let (visit, duplicate) = try await (first, second)
        XCTAssertTrue(visit === duplicate)
        XCTAssertFalse(visit.skyHistory === left.skyHistory)
        XCTAssertTrue(visit.pastYears.isEmpty)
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
        XCTAssertEqual(left.skyHistory.visited, today)
        XCTAssertEqual(right.skyHistory.visited, today)
        XCTAssertNil(visit.skyHistory.visited)
        await visit.store.retireWriting()

        // Simulate incoming tombstones without editing the sealed originals.
        func erase(_ day: Day, in store: isolated JournalStore) throws {
            try store.db.put(JournalEntry(day: day))
        }
        for removed in [year.day, old.day] {
            try await erase(removed, in: left.store)
            try await left.refresh(afterLibraryChange: true)
            let persisted = try await left.store.skyHistory(today: today)
            let expected = removed == year.day ? today : nil
            XCTAssertEqual(right.skyHistory.visited, expected)
            XCTAssertEqual(persisted.1, expected)
        }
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
        let blocked = try await blockFinalWrite(book, text: "还没存下的最后几个字")
        gate.requestReview(.entry(day))
        do { try await gate.unlock(password: "123456"); XCTFail() } catch {}
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.access.locked)
        XCTAssertEqual(gate.lockCycle, cycle)
        XCTAssertTrue(book.writing)
        XCTAssertEqual(book.passages.first?.plainText, blocked.latest.plainText)
        gate.cancelReview()
        try blocked.restore()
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
        XCTAssertEqual(entry?.passages.map(\.plainText), [blocked.latest.plainText])
    }

    // Keep a real encrypted snapshot. A directory in its place prevents the
    // atomic replacement until the test explicitly allows another attempt.
    @MainActor private func blockFinalWrite(_ book: Notebook, text: String) async throws
        -> (latest: Passage, restore: () throws -> Void) {
        let fm = FileManager.default
        var note = Sample.note("第一版", at: .now)
        book.replace([note])
        await book.flush()
        let folder = try XCTUnwrap(book.store.writing?.folder)
        let file = folder.appending(path: "Passages")
        let save = folder.appending(path: "Prior")
        try fm.moveItem(at: file, to: save)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        note.blocks[0].text = text
        book.replace([note])
        return (note, {
            try fm.removeItem(at: file)
            try fm.moveItem(at: save, to: file)
        })
    }

    @MainActor func testDisconnectedAndRelockedDesksKeepFailedWritesHiddenUntilRetry() async throws {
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
        let reader = try await windows.notebook(a, root: url, locate: false)
        _ = try await windows.notebook(b, root: url, locate: false)
        gate.lockNow()
        let key = try XCTUnwrap(gate.writingKey), day = WritingWindow().today
        func openingMustWait() async {
            XCTAssertEqual(windows.gate, a)
            do {
                _ = try await windows.desk(a, root: url, key: key, locate: false)
                XCTFail("旧稿未交付时不能重新显示或替换它")
            } catch {}
            XCTAssertTrue(gate.access.locked)
        }

        weak var pending: Notebook?
        let first: (latest: Passage, restore: () throws -> Void)
        do {
            let book = try await windows.desk(b, root: url, key: key, locate: false)
            try await book.start(day)
            first = try await blockFinalWrite(book, text: "关窗前的最后一句")
            let cycle = gate.lockCycle
            windows.changePhase(a, to: .inactive, protectedData: true)
            windows.changePhase(b, to: .inactive, protectedData: true)
            XCTAssertTrue(gate.concealed)
            windows.changePhase(b, to: .active, protectedData: true)
            let resumed = try await windows.desk(b, root: url, key: key, locate: false)
            XCTAssertTrue(resumed === book)
            XCTAssertEqual(gate.lockCycle, cycle)
            XCTAssertEqual(resumed.passages.first?.plainText, first.latest.plainText)
            windows.changePhase(a, to: .active, protectedData: true)
            pending = book
            windows.disconnect(b)
        }
        await openingMustWait()
        let old = try XCTUnwrap(pending)
        XCTAssertNil(windows.retireDesk(old))
        try first.restore()
        let next = try await windows.desk(a, root: url, key: key, locate: false)
        XCTAssertTrue(old.store.media.session.locked)
        XCTAssertFalse(next === old)
        XCTAssertNil(next.page)
        windows.retireDesk(old) // The old view can disappear after the handoff.
        let current = try await windows.desk(a, root: url, key: key, locate: false)
        XCTAssertTrue(current === next)
        try await next.start(day)
        XCTAssertTrue(next.passages.allSatisfy(\.isEmpty))

        let second = try await blockFinalWrite(next, text: "再次上锁前的最后一句")
        gate.lockNow()
        do { try await windows.claim(next); XCTFail("旧周期的暂存页不能再接收书写") }
        catch is CancellationError {}
        windows.retireDesk(next)
        await openingMustWait()
        // An invisible, failed draft must not pin the gate to a background scene.
        windows.changePhase(a, to: .background, protectedData: true)
        windows.changePhase(b, to: .active, protectedData: true)
        XCTAssertEqual(windows.gate, b)
        windows.changePhase(b, to: .background, protectedData: true)
        windows.changePhase(a, to: .active, protectedData: true)
        XCTAssertEqual(windows.gate, a)
        gate.requestReview(.latest)
        do { try await gate.unlock(password: "123456"); XCTFail() } catch {}
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.access.locked)
        try second.restore()
        try await gate.unlock(password: "123456")
        XCTAssertEqual(gate.status, .open)
        XCTAssertTrue(next.store.media.session.locked)
        let entry = try XCTUnwrap(reader.page)
        XCTAssertEqual(entry.day, day)
        XCTAssertEqual(entry.passages.count, 2)
        for note in [first.latest, second.latest] {
            XCTAssertEqual(entry.passages.first { $0.id == note.id }?.plainText, note.plainText)
        }
        XCTAssertTrue(try WritingInbox.pending(url).isEmpty)
        let message = try await reader.store.receiveWriting()
        let again = try await reader.store.entry(day)
        XCTAssertNil(message)
        XCTAssertEqual(again, entry)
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
        let sound: MediaFile
        let original = Data(repeating: 78, count: 4800)
        do {
            let draft = try RecordingDraft(store: writer, day: day)
            sound = draft.file(duration: 2)
            try original.write(to: draft.input)
            try await draft.commit(sound, to: writer.media)
            try FileManager.default.removeItem(at: draft.folder.appending(path: sound.id.uuidString + ".info"))
        }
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
        enum Empty: CaseIterable { case missing, input, staged, published }
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = Day(Sample.midday, zone: .gmt)
        for (locked, visit) in [(false, false), (true, false), (true, true)] {
            let url = root.appending(path: UUID().uuidString)
            let master = SymmetricKey(size: .bits256)
            let main = try JournalStore(folder: url, access: VaultSession(locked ? master : nil))
            let writer = try visit ? WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(master)) : main
            let note = Sample.note("随录音写下的字")
            try await Sample.write(writer, [note])
            var clips = [MediaFile]()
            for empty in Empty.allCases {
                let record = try RecordingDraft(store: writer, day: day)
                let clip = record.file(duration: 1.75)
                clips.append(clip)
                if empty == .input { try Data().write(to: record.input) }
                do { try await record.commit(clip, to: writer.media); XCTFail() }
                catch JournalFailure.invalid { XCTAssertEqual(empty, .input) }
                catch CocoaError.fileReadNoSuchFile { XCTAssertNotEqual(empty, .input) }
                if empty == .staged || empty == .published {
                    let target = empty == .staged ? record.folder.appending(path: clip.fileName) : writer.media.url(for: clip)
                    // Exercise both an authenticated empty recording and a
                    // physically empty file left in an encrypted library.
                    try writer.media.write(target, size: 0) { _ in Data() }
                    if locked && !visit { try Data().write(to: target) }
                }
            }
            if visit { await writer.retireWriting() }
            let notice = try await main.receiveWriting()
            XCTAssertEqual(notice, JournalStore.interruptedNotice)
            let again = try await main.receiveWriting()
            XCTAssertNil(again)
            let saved = try await main.entry(day)
            XCTAssertEqual(saved?.passages, [note])
            try await main.requireMergedWriting()
            // ComposerTests backs up the plain library and a merged locked visit with a photo.
            if locked && !visit { try await main.backup(password: "样本").discard() }
            if locked { try await main.removeProtection {} }
            for clip in clips {
                XCTAssertTrue(try main.media.isMissing(clip.fileName))
                let file = main.media.directory.appending(path: "Interrupted-" + clip.id.uuidString + ".info")
                let receipt = try JSONDecoder().decode(RecordingDraft.Receipt.self, from: Data(contentsOf: file))
                XCTAssertEqual(receipt.file, clip)
            }
            if !locked { try await main.protect(with: master) {} }
        }
    }

    func testEmptyRecordingRecoversFromAnotherCopy() async throws {
        let root = Sample.root(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let day = Day(Sample.midday, zone: .gmt)
        for encrypted in [false, true] {
            let folder = root.appending(path: UUID().uuidString)
            let main = try JournalStore(folder: folder, access: VaultSession(encrypted ? .init(size: .bits256) : nil))
            var originals = [UUID: Data]()
            for published in [false, true] {
                let record = try RecordingDraft(store: main, day: day)
                let clip = record.file(duration: 2)
                let sound = Data(repeating: published ? 12 : 34, count: 4096)
                originals[clip.id] = sound
                try sound.write(to: record.input)
                try await record.commit(clip, to: main.media)
                let staged = record.folder.appending(path: clip.fileName)
                let target = main.media.url(for: clip)
                if published {
                    try fm.moveItem(at: target, to: staged)
                    try main.media.write(target, size: 0) { _ in Data() }
                } else {
                    try fm.removeItem(at: target)
                    try sound.write(to: record.input)
                    try main.media.write(staged, size: 0) { _ in Data() }
                }
            }
            let notice = try await main.receiveWriting()
            XCTAssertNil(notice)
            let saved = try await main.entry(day)
            let clips = try XCTUnwrap(saved?.media)
            XCTAssertEqual(Set(clips.map(\.id)), Set(originals.keys))
            for clip in clips { XCTAssertEqual(try main.media.load(clip), originals[clip.id]) }
            try await main.requireMergedWriting()
        }
    }

    func testEmptySavedOriginalRequiresMatchingRecording() async throws {
        let root = Sample.root(), day = Day(Sample.midday, zone: .gmt)
        defer { try? FileManager.default.removeItem(at: root) }
        let sound = Data(repeating: 12, count: 4096)
        let other = Data(repeating: 34, count: sound.count)
        for missing in [false, true] {
            let folder = root.appending(path: missing ? "缺件" : "空件")
            let key = SymmetricKey(size: .bits256)
            let main = try JournalStore(folder: folder, access: VaultSession(key))
            let clip: MediaFile, saved: JournalEntry, staging: URL
            do {
                let draft = try RecordingDraft(store: main, day: day)
                clip = draft.file(duration: 2)
                staging = draft.folder
                try sound.write(to: draft.input)
                try await draft.commit(clip, to: main.media)
                var note = Sample.note("原位置")
                note.blocks.append(DiaryBlock(kind: .audio, assets: [clip]))
                saved = try await Sample.write(main, [note], mode: .seal)
            }
            let proof = try JournalDatabase(folder: folder, key: key).originalProof(clip.fileName)
            XCTAssertEqual(proof, try main.media.proof(clip.fileName), "原件摘要应已随日记保存")
            let target = main.media.url(for: clip)
            if missing { try FileManager.default.removeItem(at: target) }
            else { try Data().write(to: target) }
            let source = MediaVault(directory: staging, session: main.media.session)
            try source.write(source.url(for: clip), size: UInt64(other.count)) { _ in other }
            let rejected = try await main.receiveWriting()
            XCTAssertEqual(rejected, JournalStore.pendingNotice)
            XCTAssertEqual(try main.media.isMissing(clip.fileName), missing)
            if !missing { XCTAssertEqual(try Data(contentsOf: target), Data()) }
            XCTAssertEqual(try source.load(clip), other)

            try source.write(source.url(for: clip), size: UInt64(sound.count), replacing: true) { _ in sound }
            let restored = try await main.receiveWriting()
            XCTAssertNil(restored)
            XCTAssertEqual(try main.media.load(clip), sound)
            let current = try await main.entry(day)
            XCTAssertEqual(current, saved)
            try await main.requireMergedWriting()
        }
    }

    func testDamagedRecordingIsNotTreatedAsEmpty() async throws {
        let root = Sample.root(), day = Day(Sample.midday, zone: .gmt)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = try JournalStore(folder: root, access: VaultSession(.init(size: .bits256)))
        let clip: MediaFile
        do {
            let draft = try RecordingDraft(store: main, day: day)
            clip = draft.file(duration: 1)
            try Data(repeating: 42, count: 1024).write(to: draft.input)
            try await draft.commit(clip, to: main.media)
        }
        let target = main.media.url(for: clip)
        let bytes = try Data(contentsOf: target)
        for count in [bytes.count, FileFrames.headerLength] {
            var damaged = bytes.prefix(count)
            damaged[damaged.count - 1] ^= 1
            try damaged.write(to: target)
            let notice = try await main.receiveWriting()
            XCTAssertEqual(notice, JournalStore.pendingNotice)
            XCTAssertEqual(try RecordingDraft.pending(in: root).count, 1)
            XCTAssertEqual(try Data(contentsOf: target), damaged)
        }
        let saved = try await main.entry(day)
        XCTAssertNil(saved)
    }

    func testRecordingOnlyVisitReturnsAfterRelaunchWithoutRewritingSeal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Notebook")
        let master = SymmetricKey(size: .bits256)
        let main = try JournalStore(folder: url, access: VaultSession(master))
        let original = try await Sample.write(main, [Sample.note("原页")], mode: .seal)
        let writer = try WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(master))
        let file: MediaFile
        let bytes = Data(repeating: 93, count: 12_345)
        do {
            let pending = try RecordingDraft(store: writer, day: original.day, began: Sample.midday + 3, zone: .gmt)
            file = pending.file(duration: 5)
            try bytes.write(to: pending.input)
            await writer.retireWriting()
            do { try await pending.commit(file, to: writer.media); XCTFail("不能重开已锁定的落笔") } catch {}
        }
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
