import PDFKit
import SQLCipher
import XCTest
@testable import Diary

@MainActor
final class TransferTests: XCTestCase {
    func testSecureFieldHandoffKeepsDrawerAboveThePasswordBar() {
        let current = CGSize(width: 402, height: 477)
        let taller = CGSize(width: 402, height: 504)
        let full = CGRect(x: 0, y: 539, width: 402, height: 335)
        let transient = CGRect(x: 0, y: 566, width: 402, height: 308)
        var keyboard = CredentialKeyboard()
        keyboard.change(from: full, to: transient, duration: 0, available: current)
        keyboard.change(from: transient, to: transient, duration: 0, available: taller)
        XCTAssertEqual(keyboard.fit(taller), current)
        XCTAssertEqual(keyboard.fit(current), current)
        let wider = CGSize(width: 440, height: taller.height)
        XCTAssertEqual(keyboard.fit(wider), wider)
        keyboard.change(from: transient, to: full, duration: 0, available: taller)
        XCTAssertEqual(keyboard.fit(taller), taller)
        keyboard.change(from: full, to: transient, duration: 0.25, available: current)
        XCTAssertEqual(keyboard.fit(taller), taller)
        keyboard.change(from: full, to: full.offsetBy(dx: 0, dy: 27), duration: 0, available: current)
        XCTAssertEqual(keyboard.fit(taller), taller)
        keyboard.change(from: full, to: transient.offsetBy(dx: 22, dy: 0), duration: 0, available: current)
        XCTAssertEqual(keyboard.fit(taller), taller)
        let accessory = CGRect(x: 0, y: 816, width: 402, height: 58)
        let hardware = CGSize(width: 402, height: 754)
        keyboard.change(from: full, to: accessory, duration: 0, available: current)
        XCTAssertEqual(keyboard.fit(hardware), hardware)
    }

    func testFilePickerPreparationIsBoundedAndShorterOnRetry() {
        let start = ContinuousClock.now
        var timing = FilePickerTiming()
        func budget(_ elapsed: Duration) -> Duration {
            timing.preparation(started: start, now: start + elapsed)
        }
        XCTAssertEqual(budget(.milliseconds(200)), .zero)
        XCTAssertLessThan(budget(.milliseconds(600)), .milliseconds(280))
        let cold = budget(.milliseconds(1500))
        XCTAssertGreaterThan(cold, .milliseconds(280))
        XCTAssertEqual(budget(.seconds(10)), .milliseconds(950))
        let connected = start + .milliseconds(1500)
        XCTAssertEqual(timing.preparation(started: start, now: connected, reduced: true), cold + .milliseconds(50))
        XCTAssertEqual(timing.preparation(started: start, now: connected, loadedAt: start - .seconds(1)), .zero)
        XCTAssertEqual(timing.preparation(started: start, now: connected, loadedAt: start - .milliseconds(80)),
                       cold - .milliseconds(80))
        timing.lastDismissal = start - .seconds(2)
        XCTAssertEqual(budget(.milliseconds(1500)), .milliseconds(230))
        XCTAssertGreaterThan(budget(.seconds(3)), .milliseconds(280))
        timing.lastDismissal = start - .seconds(45)
        XCTAssertEqual(budget(.milliseconds(1500)), cold)
    }

    func testDatePrecisionSurvivesRestoreAndExport() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try JournalStore(folder: root.appending(path: "source"))
        let target = try JournalStore(folder: root.appending(path: "target"))
        var imported = Sample.note("纸上")
        imported.dateOnly = true
        let entry = try await Sample.write(source, [imported, Sample.note("正午")])
        let archive = try await source.backup(password: "样例")
        defer { archive.discard() }
        _ = try await target.restore(archive.file, password: "样例")
        let file = try await target.export(.text, days: [entry.day])
        defer { file.discard() }
        let body = try String(contentsOf: file.file, encoding: .utf8)
        XCTAssertEqual(body, "2026-06-16\n\n纸上\n6 月 16 日\n\n正午\n6 月 16 日　12:00")
        let pdf = try await target.export(.pdf, days: [entry.day])
        defer { pdf.discard() }
        let book = try XCTUnwrap(PDFDocument(url: pdf.file))
        let page = try XCTUnwrap(book.page(at: 0))
        // PDFKit can group the right-aligned stamps separately from the prose.
        let dates = book.findString("6 月 16 日", withOptions: []).map { $0.bounds(for: page).midY }
        let times = book.findString("12:00", withOptions: [])
        XCTAssertEqual(dates.count, 2)
        XCTAssertEqual(times.count, 1)
        XCTAssertEqual(try XCTUnwrap(times.first).bounds(for: page).midY, try XCTUnwrap(dates.min()), accuracy: 1)
    }

    func testRestoreAddsOnlyMissingDaysAndNeverOverwritesASeal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try JournalStore(folder: root.appending(path: "a"), access: VaultSession(.init(size: .bits256)))
        let target = try JournalStore(folder: root.appending(path: "b"), access: VaultSession(.init(size: .bits256)))
        let first = Sample.midday
        let second = first + 86_400
        let third = second + 86_400
        let same = Sample.note("经年")
        let payload = Data(repeating: 0x39, count: 1_250_123)
        let image = MediaFile(name: "原图.jpeg", width: 100, height: 30)
        try source.media.save(payload, as: image)
        var withPhoto = Sample.note("新一天", at: third)
        withPhoto.blocks.append(DiaryBlock(kind: .photo, text: "渡口的雾", assets: [image]))
        try await Sample.write(source, [same], mode: .seal)
        try await Sample.write(source, [Sample.note("备份", at: second)], at: second)
        let extra = try await Sample.write(source, [withPhoto], at: third, mode: .seal)
        try await Sample.write(target, [same], mode: .seal)
        let local = try await Sample.write(target, [Sample.note("本机封存", at: second)], at: second, mode: .seal)
        let archive = try await source.backup(password: "另设密码")
        defer { archive.discard() }
        do {
            _ = try await target.restore(archive.file, password: "错误密码")
            XCTFail("密码错误时导入")
        } catch BackupCipher.Failure.invalidData {}
        let existing = try await target.days()
        XCTAssertEqual(existing.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.media.url(for: image).path))
        // All entries and media decode before the damaged terminator is
        // reached. Neither the new day nor its search index may be visible.
        let broken = root.appending(path: "incomplete.diary")
        var damaged = try Data(contentsOf: archive.file)
        damaged[damaged.endIndex - 1] ^= 1
        try damaged.write(to: broken)
        let interrupted = Progress(totalUnitCount: -1)
        do {
            _ = try await target.restore(broken, password: "另设密码", progress: interrupted)
            XCTFail("末尾损坏时导入")
        } catch BackupCipher.Failure.invalidData {}
        XCTAssertGreaterThan(interrupted.fractionCompleted, 0.9)
        XCTAssertFalse(interrupted.isFinished)
        let after = try await target.days()
        let stillSealed = try await target.entry(local.day)
        let results = try await target.matches("渡口")
        XCTAssertEqual(after, existing)
        XCTAssertEqual(stillSealed, local)
        XCTAssertTrue(results.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.media.url(for: image).path))
        let restored = Progress(totalUnitCount: -1)
        let report = try await target.restore(archive.file, password: "另设密码", progress: restored)
        XCTAssertTrue(restored.isFinished)
        XCTAssertEqual(restored.totalUnitCount, Int64(try FileFrames.regularSize(archive.file)) + 1)
        XCTAssertEqual(report, RestoreReport(added: 1, unchanged: 1, conflicts: [local.day]))
        let preserved = try await target.entry(local.day)
        let imported = try await target.entry(extra.day)
        XCTAssertEqual(preserved, local)
        XCTAssertEqual(imported, extra)
        let matches = try await target.matches("渡口")
        XCTAssertEqual(matches.map(\.id), [extra.day])
        XCTAssertEqual(try target.media.load(image), payload)
        let ciphertext = try Data(contentsOf: target.media.url(for: image))
        XCTAssertNil(ciphertext.range(of: payload.prefix(128)))
        XCTAssertNotEqual(ciphertext, try Data(contentsOf: source.media.url(for: image)))
        let again = try await target.restore(archive.file, password: "另设密码")
        XCTAssertEqual(again, RestoreReport(added: 0, unchanged: 2, conflicts: [local.day]))
    }

    func testMediaCollisionRollsBackEntireImport() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"), access: VaultSession(.init(size: .bits256)))
        let items = [MediaFile(name: "一.png"), MediaFile(name: "二.png")]
        for file in items { try a.media.save(Data([1,2]), as: file) }
        try b.media.save(Data([9]), as: items[1])
        let part = Passage(beganAt: Sample.midday, blocks: [DiaryBlock(kind: .photo, assets: items)])
        try await Sample.write(a, [part])
        let package = try await a.backup(password: "2048")
        defer { package.discard() }
        let rolledBack = Progress(totalUnitCount: -1)
        do {
            _ = try await b.restore(package.file, password: "2048", progress: rolledBack)
            XCTFail()
        } catch JournalFailure.invalid {}
        XCTAssertGreaterThan(rolledBack.completedUnitCount, 0)
        XCTAssertFalse(rolledBack.isFinished)
        let visible = try await b.days()
        XCTAssertTrue(visible.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.media.url(for: items[0]).path))
        XCTAssertEqual(try b.media.load(items[1]), Data([9]))
    }

    func testExportSelectionAndOriginalBytes() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let date = Sample.midday
        let file = MediaFile(name: "/../别名.HEIC")
        let bytes = Data([3, 4, 5, 6])
        try store.media.save(bytes, as: file)
        var note = Sample.note("码头卖鱼的人")
        note.city = "开普敦"
        note.place = "长街"
        note.blocks.append(DiaryBlock(kind: .photo, text: "潮落时分", assets: [file]))
        let first = try await Sample.write(store, [note])
        let next = date + 86_400
        let last = next + 86_400
        let skipped = try await Sample.write(store, [Sample.note("不导出", at: next)], at: next)
        let third = try await Sample.write(store, [Sample.note("晚安", at: last)], at: last)
        let days = try await store.days()
        let picked: Set<Day> = [first.day, third.day]
        let low = first.day.date()
        let high = skipped.day.date()
        func choose(_ range: ExportRange) -> Set<Day> {
            range.selection(in: days, chosen: picked, from: low, to: high)
        }
        XCTAssertEqual(choose(.all), Set(days))
        XCTAssertEqual(choose(.single), [first.day])
        XCTAssertEqual(choose(.multiple), picked)
        XCTAssertEqual(choose(.span), [first.day, skipped.day])
        let written = Progress(totalUnitCount: -1)
        let text = try await store.export(.text, days: picked, progress: written)
        XCTAssertEqual(written.completedUnitCount, 3)
        XCTAssertTrue(written.isFinished)
        defer { text.discard() }
        let body = try String(contentsOf: text.file, encoding: .utf8)
        XCTAssertTrue(body.contains("码头卖鱼的人"))
        XCTAssertTrue(body.contains("〔照片 001.heic〕\n潮落时分\n"))
        XCTAssertTrue(body.contains("开普敦　长街"))
        XCTAssertTrue(body.contains("晚安"))
        XCTAssertFalse(body.contains("不导出"))
        let copied = Progress(totalUnitCount: -1)
        let grouped = try await store.export(.originals, days: picked, progress: copied)
        XCTAssertEqual(copied.completedUnitCount, 3)
        XCTAssertTrue(copied.isFinished)
        defer { grouped.discard() }
        let exported = grouped.file.appending(path: first.day.description).appending(path: "001.heic")
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        let single = try await store.export(.originals, days: [first.day])
        defer { single.discard() }
        XCTAssertEqual(try Data(contentsOf: single.file.appending(path: "001.heic")), bytes)
        let copy = try String(contentsOf: single.file.appending(path: "日记.txt"), encoding: .utf8)
        XCTAssertTrue(copy.contains("〔照片 001.heic〕\n潮落时分\n"))
        let lastText = grouped.file.appending(path: third.day.description).appending(path: "日记.txt")
        XCTAssertEqual(body, copy + "\n\n\n" + (try String(contentsOf: lastText, encoding: .utf8)))
        let pdf = try await store.export(.pdf, days: [third.day])
        XCTAssertEqual(try Data(contentsOf: pdf.file).prefix(4), Data("%PDF".utf8))
        pdf.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pdf.file.path))
    }

    func testLegacyReplacePreservesLateMediaAndOriginalRowDuringReindex() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        var entry = try await Sample.write(store, [Sample.note("旧稿")])
        let keep = MediaFile(name: "另存.jpg"), orphan = MediaFile(name: "多余.png")
        try store.media.save(Data([7]), as: keep)
        try store.media.save(Data([8]), as: orphan)
        entry.passages = [Sample.note("定稿")]
        entry.seal(at: Sample.midday)
        entry.late = [Passage(beganAt: Sample.midday + 1,
                              blocks: [DiaryBlock(kind: .photo, text: "在池塘边洗了个脚", assets: [keep])])]

        // Reproduce a five-column write by an older app with no knowledge of the index.
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appending(path: "Journal.sqlite").path, &db) == SQLITE_OK else { return XCTFail() }
        let bytes = try JSONEncoder().encode(entry).map { String(format: "%02x", $0) }.joined()
        let sql = "INSERT OR REPLACE INTO days VALUES('\(entry.day)',X'\(bytes)',1,0,1)"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        try await store.pruneMedia()
        XCTAssertEqual(try store.media.load(keep), Data([7]))
        XCTAssertEqual(try store.media.load(orphan), Data([8]))
        let interrupt = "CREATE TRIGGER stop BEFORE INSERT ON day_info BEGIN SELECT RAISE(ABORT,'full'); END"
        XCTAssertEqual(sqlite3_exec(db, interrupt, nil, nil, nil), SQLITE_OK)
        do {
            try await store.prepareIndex()
            XCTFail("Index write should fail")
        } catch JournalFailure.storage {}
        let fallback = try await store.matches("洗脚")
        XCTAssertEqual(fallback.map(\.excerpt), ["在池塘边洗了个脚"])
        XCTAssertEqual(fallback.first?.late, true)
        try await store.pruneMedia()
        XCTAssertEqual(try store.media.load(orphan), Data([8]))
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER stop", nil, nil, nil), SQLITE_OK)
        let hits = try await store.matches("池塘")
        XCTAssertEqual(hits.map(\.late), [true])

        let reopened = try JournalStore(folder: root)
        try await reopened.prepareIndex()
        try await reopened.pruneMedia()
        XCTAssertEqual(try reopened.media.load(keep), Data([7]))
        XCTAssertThrowsError(try reopened.media.load(orphan))
        let stale = try await reopened.matches("旧稿")
        XCTAssertTrue(stale.isEmpty)
        let fresh = try await reopened.matches("池塘")
        XCTAssertEqual(fresh.map(\.id), [entry.day])
        var row: OpaquePointer?
        defer { sqlite3_finalize(row) }
        let verify = "SELECT 1 FROM days WHERE dirty=0 AND sealed=1 AND entry=X'\(bytes)'"
        XCTAssertEqual(sqlite3_prepare_v2(db, verify, -1, &row, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
    }

    func testTemporaryFileConfinementAndUnusedMediaCleanup() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let other = root.appending(path: "保留")
        try Data([7]).write(to: other)
        let malicious = MediaFile(name: "../../notes.txt/../😀")
        XCTAssertFalse(malicious.fileName.contains("/"))
        XCTAssertThrowsError(try store.media.commitTemporary(other, as: malicious))
        let shortcut = try store.media.temporaryURL(extension: "caf")
        defer { store.media.discardTemporary(shortcut) }
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: other)
        XCTAssertThrowsError(try store.media.commitTemporary(shortcut, as: malicious))
        XCTAssertEqual(try Data(contentsOf: other), Data([7]))
        try store.media.save(Data([4]), as: malicious)
        let keep = MediaFile(name: "保留.png")
        try store.media.save(Data([9]), as: keep)
        let note = Passage(beganAt: Sample.midday, blocks: [DiaryBlock(kind: .drawing, assets: [keep])])
        try await Sample.write(store, [note])
        let folder = store.media.directory
        let partial = folder.appending(path: ".\(UUID().uuidString).partial")
        let unknown = folder.appending(path: ".unrelated.partial")
        let nested = folder.appending(path: MediaFile(name: "folder.png").fileName)
        let link = folder.appending(path: MediaFile(name: "link.png").fileName)
        try Data([1]).write(to: partial)
        try Data([2]).write(to: unknown)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        store.media.beginWriteActivity()
        try await store.pruneMedia()
        store.media.endWriteActivity()
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        try await store.pruneMedia()
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try Data(contentsOf: unknown), Data([2]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
        XCTAssertEqual(try Data(contentsOf: link), Data([7]))
        XCTAssertEqual(try store.media.load(keep), Data([9]))
        XCTAssertThrowsError(try store.media.load(malicious))
    }
}
