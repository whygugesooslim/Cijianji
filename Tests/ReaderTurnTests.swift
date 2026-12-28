import CryptoKit
import DiaryDomain
import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import Diary

@MainActor
final class ReaderTurnTests: XCTestCase {
    func testReleaseUsesSpeedWithoutOvershootAndCanReverse() {
        let delayed = PageGlide.frameStep(0.080)
        XCTAssertGreaterThan(PageGlide.remainingGap(at: delayed), 0.75)
        XCTAssertEqual(PageGlide.remainingGap(at: 0), 1)
        XCTAssertEqual(PageGlide.remainingGap(at: 0.11), 0)
        for hz: Double in [30, 60, 120] {
            let frame = PageGlide.frameStep(1 / hz)
            XCTAssertEqual(frame, 1 / hz, accuracy: 0.00001)
            var remaining: CGFloat = 1
            for i in 1...Int(hz) {
                let next = PageGlide.remainingGap(at: Double(i) * frame)
                XCTAssertLessThanOrEqual(next, remaining)
                remaining = next
            }
        }
        for sign: CGFloat in [-1, 1] {
            for held: CGFloat in [0, 17, 30, 164, 400] {
                let offset = PageGlide.resisted(held * sign, limit: 30, from: held * sign)
                XCTAssertLessThanOrEqual(abs(offset), 30)
                if held <= 30 { XCTAssertEqual(offset, held * sign) }
            }
            XCTAssertFalse(PageGlide.advances(40 * sign, velocity: 1800 * sign, width: 400))
            XCTAssertFalse(PageGlide.advances(80 * sign, velocity: 0, width: 400))
            XCTAssertTrue(PageGlide.advances(80 * sign, velocity: 800 * sign, width: 400))
            XCTAssertFalse(PageGlide.advances(160 * sign, velocity: -900 * sign, width: 400))
            XCTAssertTrue(PageGlide.advances(160 * sign, velocity: 0, width: 400))
            for speed: CGFloat in [0, 650, 10_000] {
                let path = PageGlide(from: sign * 170, to: sign * 400, velocity: speed * sign, width: 400)
                var last: CGFloat = 170
                for i in 0...60 {
                    let x = sign * path.position(at: path.duration * Double(i) / 60)
                    XCTAssertGreaterThanOrEqual(x, last)
                    XCTAssertLessThanOrEqual(x, 400)
                    last = x
                }
                XCTAssertEqual(last, 400, accuracy: 0.01)
                if speed == 650 {
                    XCTAssertEqual((sign * path.position(at: 0.0001) - 170) / 0.0001, speed, accuracy: 2)
                }
            }
        }
    }

    private func waitUntil(_ ready: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ready(), line: line)
    }

    func testLeftReadsEarlierRightReadsLaterAndCanRetakeBothGlides() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        for n in [11, 14, 15] {
            let date = Sample.time("2026-06-\(n)T12:00:00Z")
            try await Sample.write(store, [Sample.note("第 \(n) 日", at: date)], at: date, mode: .seal)
        }
        let book = Notebook(store: store, locate: false)
        try await book.load()
        let middle = try XCTUnwrap(Day("2026-06-14"))
        try await book.read(middle)
        weak var released: ReaderTurn?
        do {
            let leaving = ReaderTurn()
            leaving.begin(book, day: middle, width: 400)
            leaving.move(-55)
            leaving.end(velocity: 0, cancelled: true)
            released = leaving
        }
        XCTAssertNil(released, "离开页面后回弹计时器不应持有阅读页")
        let turn = ReaderTurn()
        defer { turn.reset(); book.close() }
        func begin() {
            guard let day = book.page?.day else { XCTFail("翻篇中途不应关页"); return }
            turn.begin(book, day: day, width: 400)
        }

        begin()
        turn.move(-160)
        try await waitUntil { turn.offset == -160 }
        XCTAssertEqual(book.page?.day, middle)
        XCTAssertEqual(turn.incoming?.entry.day.number, 11)
        turn.move(164)
        try await waitUntil { turn.offset == 164 }
        XCTAssertEqual(turn.incoming?.entry.day.number, 15)
        turn.end(velocity: 0, cancelled: true)
        begin()
        turn.move(12)
        XCTAssertEqual(turn.offset, 176, accuracy: 0.01)
        // Reverse twice during this contact, before either read can finish.
        turn.move(-211)
        XCTAssertLessThan(turn.offset, 0)
        turn.move(12)
        XCTAssertNil(turn.incoming)
        XCTAssertGreaterThan(turn.offset, 0)
        XCTAssertLessThanOrEqual(turn.offset, 30)
        try await waitUntil { turn.offset == 176 }
        turn.end(velocity: 350)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day.number, 15)
        begin()
        turn.move(280)
        XCTAssertNil(turn.incoming)
        XCTAssertGreaterThan(turn.offset, 0)
        XCTAssertLessThanOrEqual(turn.offset, 24)
        let edge = turn.offset
        turn.end(velocity: 900)
        begin()
        turn.move(0)
        XCTAssertEqual(turn.offset, edge, accuracy: 0.01)
        turn.move(-6)
        XCTAssertEqual(turn.offset, edge - 6, accuracy: 0.01)
        turn.end(velocity: 0)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day.number, 15)
        begin()
        turn.move(-170)
        try await waitUntil { turn.offset == -170 }
        turn.end(velocity: -320)
        begin()
        turn.move(148)
        XCTAssertEqual(turn.offset, -22, accuracy: 0.01)
        turn.end(velocity: 0)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day.number, 15)
        begin()
        turn.move(-180)
        turn.end(velocity: -490)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day, middle)

        let pending = try await book.prepareReading(book.days.last!)
        try await book.refresh()
        XCTAssertThrowsError(try book.completeTurn(pending, from: middle))
        XCTAssertEqual(book.page?.day, middle)
        XCTAssertEqual(book.visible.first?.blocks.first?.text, "第 14 日")

        // The two sheets still measure 512 points each, but the compact
        // date switch no longer takes up the top of the page.
        book.keepReference()
        book.close()
        book.updateViewport(size: CGSize(width: 512, height: 750), scale: 2)
        let newest = try XCTUnwrap(book.days.first)
        try await book.read(newest)
        turn.begin(book, day: newest, width: 512)
        turn.move(-180)
        try await waitUntil { turn.incoming != nil }
        let compact = try XCTUnwrap(turn.incoming)
        book.updateViewport(size: CGSize(width: 1024, height: 750), scale: 2)
        XCTAssertEqual(book.viewport.width, 512)
        XCTAssertFalse(turn.engaged)
        XCTAssertNil(turn.incoming)
        XCTAssertFalse(book.accepts(compact))
        let split = try await book.prepareReading(compact.entry.day)
        XCTAssertEqual(split.layout.viewport.height - compact.layout.viewport.height, 48)
    }

    private struct MountedReader: View {
        let book: Notebook
        let turn: ReaderTurn
        let displayed: (Day, Int) -> Void

        var body: some View {
            if let day = book.page?.day {
                JournalPage(book: book, day: day, reading: book.visible, years: [], turn: turn)
                    .background(WritingInk.paper)
                    .onChange(of: book.libraryRevision, initial: true) { _, revision in displayed(day, revision) }
                    .onChange(of: day) { _, current in displayed(current, book.libraryRevision) }
            }
        }
    }

    func testMountedSwipeSurvivesOtherWindowSavesDuringDragAndAfterRelease() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = LibraryWindows(lock: PrivacyLock(storage: TestCredentials()))
        await windows.lock.start()
        let a = UUID(), b = UUID()
        windows.changePhase(a, to: .active, protectedData: true)
        windows.changePhase(b, to: .active, protectedData: true)
        let reader = try await windows.notebook(a, root: root, locate: false)
        let writer = try await windows.notebook(b, root: root, locate: false)
        let today = Day(.now), date = today.date(in: .gmt)
        let first = date - 2 * 86400, second = date - 4 * 86400
        let older = try await Sample.write(reader.store, [Sample.note("清晨出门，桥下的水还很静。", at: second)],
                                           at: second, mode: .seal)
        let recent = try await Sample.write(reader.store, [Sample.note("午后下了雨，沿河的树叶又绿了一层。", at: first)],
                                            at: first, mode: .seal)
        try await reader.load()
        try await writer.start(today)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let turn = ReaderTurn()
        defer { window.isHidden = true; turn.reset(); reader.close() }
        reader.updateViewport(size: window.bounds.size, scale: window.traitCollection.displayScale)
        try await reader.read(recent.day)
        var displayed = -1, displayedDay: Day?
        let page = MountedReader(book: reader, turn: turn) { displayedDay = $0; displayed = $1 }
        let host = UIHostingController(rootView: page.environment(\.scenePhase, .active))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await waitUntil { displayed == reader.libraryRevision }
        let width = window.bounds.width
        for reduced in [false, true] {
            let origin = reduced ? older : recent, target = reduced ? recent : older
            let drag = width * (reduced ? 0.45 : -0.45)
            turn.begin(reader, day: origin.day, width: width, reduceMotion: reduced)
            turn.move(drag)
            if !reduced { try await waitUntil { turn.offset == drag } }
            writer.replace([Sample.note("第一笔", at: .now)])
            await writer.flush()
            try await waitUntil { displayed == reader.libraryRevision }
            XCTAssertTrue(reader.days.contains(today))
            XCTAssertTrue(turn.engaged)
            XCTAssertEqual(turn.incoming?.entry, reduced ? nil : target)
            XCTAssertEqual(turn.offset, reduced ? 0 : drag)
            turn.end(velocity: drag)
            if reduced { XCTAssertTrue(turn.waiting) }
            let revision = displayed
            writer.replace([Sample.note("又写了一行", at: .now)])
            await writer.flush()
            XCTAssertGreaterThan(reader.libraryRevision, revision)
            try await waitUntil { !turn.engaged && displayedDay == target.day && displayed == reader.libraryRevision }
            XCTAssertEqual(displayedDay, target.day)
            XCTAssertEqual(displayed, reader.libraryRevision)
            XCTAssertEqual(reader.page, target)

            // Swipe back. The new target changes before lift, or another
            // day appears in between while the committed swipe is waiting.
            for changed in [origin.day, Day(date - 3 * 86400, zone: .gmt)] {
                turn.begin(reader, day: target.day, width: width, reduceMotion: reduced)
                turn.move(-drag)
                if !reduced { try await waitUntil { turn.incoming != nil } }
                if changed != origin.day { turn.end(velocity: -drag) }
                reader.receiveChange(JournalEntry(day: changed, passages: [Sample.note("更新")]))
                XCTAssertFalse(turn.engaged)
                turn.move(-drag)
                turn.end(velocity: -drag)
                XCTAssertNil(turn.incoming)
                XCTAssertEqual(reader.page, target)
                if changed != origin.day { reader.receiveChange(JournalEntry(day: changed)) }
            }
        }
        try await writer.finish()
    }

    func testPreparedTurnCannotCrossAReadLockOrLibraryBoundary() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let access = VaultSession(key)
        let recent = Day(.now).date(in: .gmt)
        func open(_ name: String, _ session: VaultSession) async throws -> Notebook {
            let store = try JournalStore(folder: root.appendingPathComponent(name), access: session)
            for day in [recent - 86400, recent] {
                try await Sample.write(store, [Sample.note(name, at: day)], at: day, mode: day == recent ? .finish : .seal)
            }
            let book = Notebook(store: store, locate: false)
            try await book.load()
            try await book.read(book.days[0])
            return book
        }
        let book = try await open("原库", access)
        let other = try await open("新库", VaultSession(key))
        defer { book.close(); other.close() }
        let current = book.days[0], older = book.days[1]
        let prepared = try await book.prepareReading(older)
        XCTAssertThrowsError(try other.completeTurn(prepared, from: current))
        XCTAssertEqual(other.visible.first?.blocks.first?.text, "新库")
        access.lock()
        access.activate(key)
        XCTAssertThrowsError(try book.completeTurn(prepared, from: current))
        try await Sample.write(book.store, [Sample.note("重新打开", at: recent)], at: recent)
        try await book.read(current)
        XCTAssertEqual(book.visible.first?.blocks.first?.text, "重新打开")
        let waiting = try await book.prepareReading(older)
        let third = Day(recent - 172_800, zone: .gmt)
        book.receiveChange(JournalEntry(day: third, passages: [Sample.note("第三天")]))
        XCTAssertTrue(book.accepts(waiting))
        book.receiveChange(JournalEntry(day: third))
        XCTAssertEqual(book.days, [current, older])
        book.receiveChange(JournalEntry(day: older, passages: [Sample.note("同日的新稿")]))
        XCTAssertFalse(book.accepts(waiting))
        let replaced = try await book.prepareReading(older)
        let latest = try await book.prepareReading(older)
        XCTAssertThrowsError(try book.completeTurn(replaced, from: current))
        book.updateViewport(size: CGSize(width: 375, height: 700), scale: 2)
        XCTAssertThrowsError(try book.completeTurn(latest, from: current))

        let turn = ReaderTurn()
        defer { turn.reset() }
        for action in 0..<4 {
            turn.begin(book, day: current, width: 400)
            turn.move(-180)
            try await waitUntil { turn.incoming != nil }
            switch action {
            case 0: try await book.refresh()
            case 1: book.cancelRead()
            case 2: book.updateViewport(size: CGSize(width: 400, height: 770), scale: 2)
            default:
                access.lock()
                book.pausePredictions(true)
            }
            XCTAssertFalse(turn.engaged)
            XCTAssertNil(turn.incoming)
            XCTAssertEqual(turn.offset, 0)
            turn.end(velocity: -600)
            XCTAssertEqual(book.page?.day, current)
            turn.reset()
        }
        turn.begin(book, day: current, width: 400)
        XCTAssertFalse(turn.engaged)
        access.activate(key)
        XCTAssertNil(book.notice)

        turn.begin(book, day: current, width: 400, reduceMotion: true)
        turn.move(-180)
        access.lock()
        access.activate(key)
        turn.end(velocity: -600)
        XCTAssertFalse(turn.engaged)
        XCTAssertEqual(book.page?.day, current)

        turn.begin(book, day: current, width: 400)
        turn.move(-180)
        try await waitUntil { turn.incoming != nil }
        let ticket = try await book.store.begin(current, at: recent, zone: .gmt)
        try await book.store.remove(ticket, at: recent, zone: .gmt)
        try await book.refresh()
        XCTAssertNil(book.page)
        XCTAssertFalse(turn.engaged)
        XCTAssertNil(turn.incoming)
        XCTAssertFalse(book.days.contains(current))
    }

    func testReopenedMediaDirectoryRejectsOldPixelsAndPendingDecodes() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let vault = MediaVault(directory: root, session: VaultSession(key))
        let size = CGSize(width: 32, height: 32)
        func picture(_ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: size).pngData { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }
        let file = try await DiaryImages.store(picture(.red), in: vault)
        let first = try await FirstScreenImages.prepare([(file, 32, 0, 32)], in: vault, priority: 3)
        let old = try XCTUnwrap(first?.image(file, in: vault, pixels: 32))
        vault.session.lock()
        vault.session.activate(key)
        try vault.save(picture(.blue), as: file)
        XCTAssertNil(first?.image(file, in: vault, pixels: 32))
        XCTAssertNil(DiaryImages.cached(file, in: vault, pixels: 32))
        let fresh = try await DiaryImages.load(file, in: vault, pixels: 32)
        XCTAssertNotEqual(UIImage(cgImage: old).pngData(), UIImage(cgImage: fresh).pngData())
        let reopen: @Sendable (MediaFile) async throws -> Void = { _ in
            vault.session.lock()
            vault.session.activate(key)
        }
        do {
            _ = try await DiaryImages.$beforeDecode.withValue(reopen) {
                try await DiaryImages.load(file, in: vault, pixels: 24)
            }
            XCTFail("上一次开库请求的解码不能留给重新打开的目录")
        } catch is CancellationError {}
        XCTAssertNil(DiaryImages.cached(file, in: vault, pixels: 24))

        // Finish the prediction after the reader's miss but before it queues.
        let predicted = Mutex<CGImage?>(nil)
        let finishPrediction: @Sendable (MediaFile) async throws -> Void = { file in
            let image = try await DiaryImages.$beforeDecode.withValue(nil) {
                try await DiaryImages.load(file, in: vault, pixels: 24, priority: 1)
            }
            predicted.withLock { $0 = image }
        }
        let result = try await DiaryImages.$beforeDecode.withValue(finishPrediction) {
            try await DiaryImages.load(file, in: vault, pixels: 24, priority: 3)
        }
        XCTAssertTrue(predicted.withLock { $0 === result })
    }

    func testPredictionAndDragShareOnlyTheFirstRowsAtTheFinalSize() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let size = CGSize(width: 150, height: 100)
        let png = UIGraphicsImageRenderer(size: size).pngData {
            UIColor.systemBrown.setFill()
            $0.fill(CGRect(origin: .zero, size: size))
        }
        var files: [MediaFile] = []
        for _ in 0..<36 { files.append(try await DiaryImages.store(png, in: store.media)) }
        let picture = DiaryBlock(kind: .photo, assets: files)
        let opening = Sample.note("回到桥边。")
        var album = Sample.note("")
        album.blocks = [picture]
        let tail = Sample.note(String(repeating: "河边的风吹过来。", count: 2400))
        let earlier = try await Sample.write(store, [opening, album, tail], mode: .seal)
        let today = try await Sample.write(store, [Sample.note("灯火")], at: Sample.midday + 86400, mode: .seal)
        let book = Notebook(store: store, locate: false)
        let turn = ReaderTurn()
        defer { turn.reset(); book.close() }
        book.updateViewport(size: CGSize(width: 390, height: 780), scale: 2)
        try await book.load()
        try await book.read(today.day)
        try await waitUntil { book.readingLayouts[earlier.day] != nil }
        let layout = try XCTUnwrap(book.readingLayouts[earlier.day])
        XCTAssertEqual(layout.heights.measurements, 1)
        XCTAssertNil(layout.blockCounts[tail.id])
        let rows = try XCTUnwrap(layout.photoRows[picture.id])
        let full = DiaryImages.rows(files, width: 390 * (1 - 2 * 0.107))
        XCTAssertLessThan(rows.count, full.count)
        XCTAssertEqual(rows.map(\.height), full.prefix(rows.count).map(\.height))
        XCTAssertEqual(rows.flatMap(\.photos), layout.targets.map(\.file))
        turn.begin(book, day: today.day, width: 390)
        turn.move(-175)
        try await waitUntil { turn.incoming != nil }
        XCTAssertTrue(turn.incoming?.layout === layout)
        let first = try XCTUnwrap(turn.incoming?.images)
        book.pausePredictions(true)
        XCTAssertTrue(book.readingLayouts.isEmpty)
        DiaryImages.trim(keeping: [], aggressive: true)
        for row in layout.targets {
            XCTAssertNotNil(first.image(row.file, in: store.media, pixels: row.pixels))
        }
        turn.end(velocity: -250)
        try await waitUntil { !turn.engaged }
        XCTAssertTrue(book.firstScreen === first)
        XCTAssertEqual(book.visible.last, tail)
        XCTAssertTrue(book.readingLayouts.isEmpty)
        let lookahead = ScrollLookahead()
        defer { lookahead.cancelAll() }
        lookahead.update(offsetY: 0, previousY: 0, viewportHeight: 600, width: 390, scale: 2,
                         passages: book.visible, editing: false, vault: store.media, active: true,
                         initial: layout.heights)
        XCTAssertEqual(lookahead.heights.measurements, 0)
        XCTAssertEqual(layout.heights.measurements, 1)
    }

    func testChoosingAnotherYearDoesNotReplaceAPartlyVisiblePage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let today = Day(.now)
        let dates = (1...16).compactMap { Day(String(today.year - $0) + today.description.suffix(6)) }.prefix(3)
        for day in dates {
            let date = day.date(in: .gmt)
            try await Sample.write(store, [Sample.note("故地", at: date)], at: date, mode: .seal)
        }
        let book = Notebook(store: store, locate: false)
        try await book.load()
        let visit = Notebook.Revisit(source: .home, today: today, bookmark: nil)
        try await book.read(dates[1], revisit: visit)
        let turn = ReaderTurn()
        defer { turn.reset(); book.close() }
        // A change of mind must discard even the year queued behind a bounce.
        turn.begin(book, day: dates[1], width: 400)
        turn.move(-135)
        try await waitUntil { turn.offset == -135 }
        turn.select(dates[0], in: book, from: dates[1], width: 400)
        try await book.read(dates[1], revisit: visit)
        XCTAssertFalse(turn.engaged)
        XCTAssertNil(turn.incoming)
        XCTAssertEqual(book.page?.day, dates[1])
        turn.begin(book, day: dates[1], width: 400)
        turn.move(-135)
        try await waitUntil { turn.offset == -135 }
        turn.select(dates[0], in: book, from: dates[1], width: 400)
        XCTAssertEqual(turn.incoming?.entry.day, dates[2])
        XCTAssertEqual(turn.offset, -135)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day, dates[0])
        XCTAssertEqual(book.revisit?.today, today)
    }

    func testReversingDuringColdPhotoPreparationDiscardsOnlyThePreview() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let date = Sample.midday
        let old = try await Sample.write(store, [Sample.note("桥下")], at: date, mode: .seal)
        let current = try await Sample.write(store, [Sample.note("桥上")], at: date.addingTimeInterval(86400), mode: .seal)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160)).pngData {
            UIColor.systemBlue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        }
        let file = try await DiaryImages.store(image, in: store.media)
        var picture = Sample.note("")
        picture.blocks = [DiaryBlock(kind: .photo, assets: [file])]
        let next = try await Sample.write(store, [picture], at: date.addingTimeInterval(172800), mode: .seal)
        let book = Notebook(store: store, locate: false)
        let turn = ReaderTurn()
        defer { turn.reset(); book.close() }
        book.pausePredictions(true)
        try await book.load()
        try await book.read(current.day)
        DiaryImages.purgeAll()
        let reverse: @Sendable (MediaFile) async throws -> Void = { _ in
            await MainActor.run {
                XCTAssertNil(turn.incoming)
                XCTAssertEqual(book.page?.day, current.day)
                XCTAssertTrue(turn.waiting)
                let held = turn.offset
                turn.begin(book, day: current.day, width: 400)
                turn.move(0)
                XCTAssertEqual(turn.offset, held, accuracy: 0.01)
                turn.move(-6)
                XCTAssertEqual(turn.offset, held - 6, accuracy: 0.01)
                turn.move(-160)
                turn.end(velocity: -340)
            }
        }
        try await DiaryImages.$beforeDecode.withValue(reverse) {
            turn.begin(book, day: current.day, width: 400)
            turn.move(150)
            turn.end(velocity: 320)
            try await waitUntil { !turn.engaged }
        }
        XCTAssertEqual(book.page?.day, old.day)
        XCTAssertNil(book.notice)
        try await book.read(current.day)
        let relock: @Sendable (MediaFile) async throws -> Void = { _ in
            store.media.session.lock()
            store.media.session.activate(nil)
        }
        let early: @Sendable (MediaFile) async throws -> Void = { _ in
            XCTFail("减少动态效果时不应在松手前准备图片")
        }
        for reduced in [false, true] {
            DiaryImages.purgeAll()
            let access = store.media.session.openID
            DiaryImages.$beforeDecode.withValue(reduced ? early : relock) {
                turn.begin(book, day: current.day, width: 400, reduceMotion: reduced)
                turn.move(180)
            }
            try await DiaryImages.$beforeDecode.withValue(relock) {
                turn.end(velocity: 320)
                try await waitUntil { !turn.engaged }
            }
            XCTAssertNotEqual(store.media.session.openID, access)
            XCTAssertEqual(book.page?.day, current.day)
            XCTAssertNil(turn.incoming)
            XCTAssertNil(book.notice)
        }
        DiaryImages.purgeAll()
        try await DiaryImages.$beforeDecode.withValue({ _ in throw JournalFailure.unavailableMedia }) {
            turn.begin(book, day: current.day, width: 400)
            turn.move(180)
            turn.end(velocity: 320)
            try await waitUntil { !turn.engaged }
        }
        XCTAssertEqual(book.page?.day, current.day)
        XCTAssertNil(turn.incoming)
        XCTAssertTrue(book.notice?.contains(next.day.description) == true)
        let text = try XCTUnwrap(book.noticeAction)
        XCTAssertEqual(text.title, "只读文字")
        book.notice = nil
        text.run(book)
        try await waitUntil { book.page?.day == next.day && book.textReading != nil }
        try await book.read(current.day)
        XCTAssertNil(book.noticeAction)

        turn.begin(book, day: current.day, width: 400)
        turn.move(180)
        try await waitUntil { turn.offset == 180 }
        let ready = try XCTUnwrap(turn.incoming?.images)
        XCTAssertEqual(book.page?.day, current.day)
        book.pausePredictions(true)
        XCTAssertTrue(turn.engaged)
        turn.end(velocity: 320)
        try await waitUntil { !turn.engaged }
        XCTAssertEqual(book.page?.day, next.day)
        XCTAssertTrue(book.firstScreen === ready)
    }

    func testUnavailablePicturesKeepTheOriginalRowAndOnlyPreventExplicitSeal() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let png = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80)).pngData { _ in }
        let good = try await DiaryImages.store(png, in: store.media)
        let missing = MediaFile(name: "未补回.png", width: 80, height: 80)
        let broken = MediaFile(name: "损坏.png", width: 80, height: 80)
        try store.media.save(png, as: broken)
        let picture = DiaryBlock(kind: .photo, text: "合影", assets: [missing, good, broken])
        var note = Sample.note("海边", at: .now)
        note.blocks.append(picture)
        let ticket = try await store.begin(Day(.now))
        let original = try await store.save([note], in: ticket, revision: 1, mode: .finish)
        // Simulate damage after the genuine original's proof has been recorded.
        let damaged = Data("损坏".utf8)
        try store.media.write(store.media.url(for: broken), size: UInt64(damaged.count), replacing: true) { _ in damaged }
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        try await book.load()
        try await book.read(original.day)
        let images = try XCTUnwrap(book.firstScreen)
        XCTAssertEqual(images.unavailable, [missing.id, broken.id])
        XCTAssertEqual(book.visible.first?.blocks.last, picture)
        XCTAssertEqual(book.noticeAction?.dismissTitle, "继续阅读")
        let targets = DiaryComposer.mediaTargets(in: book.visible, width: book.viewport.width,
                                                  viewportHeight: book.viewport.height, scale: book.displayScale)
        let target = try XCTUnwrap(targets.first { $0.file == good })
        XCTAssertNotNil(images.image(good, in: store.media, pixels: target.pixels))
        let absent = try XCTUnwrap(targets.first { $0.file == missing })
        do {
            _ = try await FirstScreenImages.prepare([absent], in: store.media, priority: 3)
            XCTFail("新附件不能用占位替代")
        } catch JournalFailure.unavailableMedia {}
        book.notice = nil
        try await book.start(original.day)
        try await book.switchTo(WritingWindow().yesterday)
        try await book.switchTo(original.day)
        XCTAssertEqual(book.firstScreen?.unavailable, [missing.id, broken.id])
        var changed = book.passages
        changed[0].blocks[0].text = "雨停了"
        book.replace(changed)
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        XCTAssertTrue(book.writing)
        try await book.finish()
        let saved = try await store.entry(original.day)
        XCTAssertNil(saved?.sealedAt)
        XCTAssertEqual(saved?.passages.first?.blocks.last, picture)
        XCTAssertEqual(saved?.passages.first?.plainText, "雨停了\n合影")
        try store.media.save(png, as: missing)
        try store.media.save(png, as: broken)
        try await book.read(original.day)
        XCTAssertEqual(book.firstScreen?.unavailable, [])
        try await book.start(original.day)
        // All three thumbnails are warm. Deleting a file must still veto the seal.
        try store.media.removeOriginal(at: store.media.url(for: good))
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        try store.media.save(png, as: good)
        let added = try await DiaryImages.store(png, in: store.media)
        var draft = book.passages
        draft[0].blocks[1].assets.insert(added, at: 0)
        book.replace(draft)
        await book.flush()
        XCTAssertNil(book.notice)
        let recorded = await store.session?.entry.media
        XCTAssertEqual(recorded, [added] + picture.assets)
        try store.media.removeOriginal(at: store.media.url(for: added))
        try await book.finish()
        XCTAssertEqual(book.page?.media, [added] + picture.assets)
        try store.media.save(png, as: added)
        try await book.start(original.day)
        try await book.finish(sealing: true)
        XCTAssertNotNil(book.page?.sealedAt)
        XCTAssertEqual(book.page?.media, [added] + picture.assets)
    }

    func testSealRechecksDamagedImageOutsideTheReadingFirstScreen() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData { _ in }
        let file = try await DiaryImages.store(png, in: store.media)
        let middle = try await DiaryImages.store(png, in: store.media)
        var part = Sample.note(String(repeating: "夜里下过一场雨。\n", count: 100), at: .now)
        part.blocks.append(DiaryBlock(kind: .photo, assets: [middle]))
        part.blocks.append(DiaryBlock(text: part.blocks[0].text))
        part.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let ticket = try await store.begin(Day(.now))
        _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        try Data([1, 2, 3]).write(to: store.media.url(for: file))
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        book.updateViewport(size: CGSize(width: 390, height: 700), scale: 2)
        try await DiaryImages.$beforeDecode.withValue({ item in
            XCTAssertEqual(item.id, file.id, "续写只需准备末段，不能解码长文中间的照片")
        }) { try await book.start(ticket.day) }
        XCTAssertEqual(book.firstScreen?.unavailable, [file.id])
        book.firstScreen?.clear()
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        XCTAssertTrue(book.writing)
        try png.write(to: store.media.url(for: file))
        // Now the end is repaired. Mount only the row brought into view by scrolling.
        try Data([4, 5, 6]).write(to: store.media.url(for: middle))
        DiaryImages.purgeAll()
        let failures = try XCTUnwrap(book.session?.imageFailures)
        let row = ScrollView {
            DiaryThumbnail(file: middle, vault: store.media, size: CGSize(width: 100, height: 100),
                           drawing: false, preview: false)
        }
        .environment(\.writingImageFailures, failures)
        .environment(\.scenePhase, .active)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: row)
        let previous = scene.keyWindow
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true; previous?.makeKey() }
        try await waitUntil { failures.snapshot.contains(middle.id) }
        window.isHidden = true
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        try png.write(to: store.media.url(for: middle))
        try await book.finish(sealing: true)
        XCTAssertNotNil(book.page?.manualSeal)
    }

    func testTextReadingProtectsBothPagesAndLeavesRetryAndEditorIndependent() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let store = try JournalStore(folder: root, access: VaultSession(key))
        let now = Date(), day = Day(now)
        let file = MediaFile(name: "原图.png", width: 120, height: 90)
        let picture = DiaryBlock(kind: .photo, text: "图注还在", assets: [file])
        var note = Sample.note("看得到的正文", at: now)
        note.blocks[0].styles = [TextRun(start: 0, length: 1, bold: true)]
        note.blocks.append(picture)
        let ticket = try await store.begin(day)
        let original = try await store.save([note], in: ticket, revision: 1, mode: .finish)
        let other = Day(now - 4 * 86400)
        var first = note
        first.blocks = [DiaryBlock(text: "原页")]
        var additional = JournalEntry(day: other, passages: [first])
        additional.seal(at: now - 5)
        additional.late = [note]
        try JournalDatabase(folder: root, key: key).put(additional)
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        try await book.load()
        try await book.read(other)
        func choice(_ target: Day, late: Bool = false) async throws -> Notebook.NoticeAction {
            book.requestRead(target, late: late)
            try await waitUntil { book.noticeAction != nil }
            return try XCTUnwrap(book.noticeAction)
        }
        let oldPage = try await choice(other, late: true)
        book.notice = nil
        try await book.read(other)
        oldPage.run(book)
        await Task.yield()
        XCTAssertEqual(book.visible, [first])
        XCTAssertFalse(book.showingLate)
        XCTAssertNil(book.textReading)
        let stale = try await choice(day)
        store.media.session.lock()
        book.pausePredictions(true)
        XCTAssertNil(book.notice)
        XCTAssertNil(book.noticeAction)
        store.media.session.activate(key)
        stale.run(book)
        await Task.yield()
        XCTAssertNil(book.textReading)
        let oldGeneration = try await choice(day)
        try await book.refresh()
        XCTAssertNil(book.notice)
        XCTAssertNil(book.noticeAction)
        oldGeneration.run(book)
        await Task.yield()
        XCTAssertNil(book.textReading)
        for target in [day, other] {
            let action = try await choice(target, late: target == other)
            book.receiveChange(target == day ? additional : original)
            XCTAssertNotNil(book.noticeAction)
            book.notice = nil
            action.run(book)
            try await waitUntil { book.page?.day == target && book.textReading != nil }
            XCTAssertEqual(book.showingLate, target == other)
            XCTAssertFalse(book.editable)
            XCTAssertFalse(book.writing)
            XCTAssertNil(book.firstScreen)
            XCTAssertNil(book.readingLayouts[target])
            XCTAssertEqual(book.visible.first?.blocks.first, note.blocks.first)
            XCTAssertEqual(book.visible.first?.blocks.last?.text, "〔照片〕\n图注还在")
            XCTAssertEqual(book.visible.first?.media, [])
            XCTAssertEqual(book.page, target == day ? original : additional)
            let stored = try await store.entry(target)
            XCTAssertEqual(stored, book.page)
        }
        // A failed explicit retry must not dismiss the text the reader chose.
        let retry = try await choice(other, late: true)
        XCTAssertEqual(retry.dismissTitle, "取消")
        XCTAssertNotNil(book.textReading)
        book.notice = nil
        let png = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90)).pngData { _ in }
        try store.media.save(png, as: file)
        try await book.read(other, late: true)
        XCTAssertNil(book.textReading)
        XCTAssertNotNil(book.firstScreen)
        XCTAssertEqual(book.visible, additional.late)
        try await book.read(day)
        XCTAssertTrue(book.editable)
        try await book.start(day)
        XCTAssertEqual(book.passages.first?.media, [file])
        try await book.finish()
        XCTAssertEqual(book.page, original)
    }
}
