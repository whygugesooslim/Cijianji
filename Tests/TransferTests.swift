import PDFKit
import SQLCipher
import XCTest
@testable import Diary

// Present and tear down test windows on real UIKit lifecycle events.
@MainActor
final class PresentationProbe: UIViewController {
    var appeared: XCTestExpectation?
    var closed: XCTestExpectation?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared?.fulfill()
        appeared = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        closed?.fulfill()
        closed = nil
    }
}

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

    func testPickerHostRejectsConflictsAndDismissesOnlyItsOwnController() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = PresentationProbe(), host = PickerHost()
        let ready = expectation(description: "host is onscreen")
        root.appeared = ready
        window.rootViewController = root
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        await fulfillment(of: [ready], timeout: 2)
        let occupied = UIViewController()
        occupied.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { done in
            root.present(occupied, animated: false) { done.resume() }
        }
        let rejected = expectation(description: "release a refused request")
        host.show(UIViewController(), rejected: {
            host.releasePicker(dismissing: true)
            rejected.fulfill()
        }, opened: { XCTFail("已有其他窗口时不能重复呈现") })
        await fulfillment(of: [rejected], timeout: 2)
        XCTAssertNil(host.active)
        XCTAssertTrue(root.presentedViewController === occupied)
        await withCheckedContinuation { done in
            occupied.dismiss(animated: false) { done.resume() }
        }
        let actual = PresentationProbe()
        actual.modalPresentationStyle = .fullScreen
        let opened = expectation(description: "open after refusal")
        host.show(actual, rejected: { XCTFail("冲突解除后可以重试") }, opened: { opened.fulfill() })
        await fulfillment(of: [opened], timeout: 3)
        XCTAssertTrue(root.presentedViewController === actual)
        let closed = expectation(description: "dismiss picker when host is dismantled")
        actual.closed = closed
        host.releasePicker(dismissing: true)
        await fulfillment(of: [closed], timeout: 2)
        XCTAssertNil(host.active)
        XCTAssertNil(root.presentedViewController)
        host.releasePicker(dismissing: true)

        // Tearing down during presentation must also release a picker
        // presented on the root, without calling its normal ready handler.
        let interrupted = PresentationProbe()
        interrupted.modalPresentationStyle = .fullScreen
        let removed = expectation(description: "close an interrupted presentation")
        interrupted.closed = removed
        host.show(interrupted, rejected: { XCTFail() }, opened: { XCTFail() })
        host.releasePicker(dismissing: true)
        await fulfillment(of: [removed], timeout: 3)
        XCTAssertNil(root.presentedViewController)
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

    func testVerifyDoesNotRestoreAndRejectsInvalidSourceBeforeReplacement() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try JournalStore(folder: root.appending(path: "source"))
        let access = VaultSession(.init(size: .bits256))
        let target = try JournalStore(folder: root.appending(path: "target"), access: access)
        let photo = MediaFile(name: "纸.jpg")
        try source.media.save(Data(repeating: 7, count: (1 << 20) + 19), as: photo)
        var p = Sample.note("原文")
        p.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        let entry = try await Sample.write(source, [p])
        let code = RecoveryCode()
        let saved = try await source.backup(password: code.compact)
        defer { saved.discard() }
        let progress = Progress(totalUnitCount: -1)
        let report = try await target.verifyBackup(saved.file, password: code.groups.joined(separator: "-").lowercased(),
                                                   progress: progress)
        XCTAssertEqual(report, BackupSummary(days: 1, attachments: 1, recoveryFingerprint: code.fingerprint))
        XCTAssertTrue(progress.isFinished)
        let days = try await target.days()
        XCTAssertTrue(days.isEmpty)
        XCTAssertTrue(try target.media.storedFiles().isEmpty)
        let original = try Data(contentsOf: saved.file)
        var bad = entry
        bad.passages[0].blocks[0].assets = [photo]
        XCTAssertThrowsError(try DiaryBackup.write(count: 1, media: source.media,
            password: code.compact, to: saved.file) { _ in bad }) { error in
            XCTAssertEqual(error as? BackupSourceIssue, .entry(entry.day))
        }
        XCTAssertEqual(try Data(contentsOf: saved.file), original)
        let cancelled = Progress(totalUnitCount: -1)
        cancelled.cancel()
        XCTAssertThrowsError(try DiaryBackup.verify(from: saved.file, password: code.compact, progress: cancelled))
        access.lock()
        do {
            _ = try await target.verifyBackup(saved.file, password: code.compact)
            XCTFail("上锁后不能继续核验")
        } catch JournalFailure.storage {}
        for broken in [Data(original.dropLast()), original + [0]] {
            try broken.write(to: saved.file)
            XCTAssertThrowsError(try DiaryBackup.verify(from: saved.file, password: code.compact))
        }
    }

    func testCheckAndRepairOnlyMissingMatchingOriginals() async throws {
        let root = Sample.root()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"), access: VaultSession(.init(size: .bits256)))
        let missing = MediaFile(name: "画.png"), kept = MediaFile(name: "照片.jpg")
        let conflict = MediaFile(name: "录音.m4a")
        let payload = Data(repeating: 9, count: (2 << 20) + 7)
        for file in [missing, kept, conflict] {
            try a.media.save(payload, as: file)
            // A matching missing original, a different existing original
            // that must stay untouched, and a different passage.
            try b.media.save(file == missing ? payload : Data([1, 2, 3]), as: file)
        }
        var first = Sample.note("封存")
        first.blocks.append(DiaryBlock(kind: .drawing, assets: [missing]))
        first.blocks.append(DiaryBlock(kind: .photo, assets: [kept]))
        let day2 = Sample.midday + 86_400, day3 = day2 + 86_400
        var second = Sample.note("备份", at: day2)
        second.blocks.append(DiaryBlock(kind: .audio, assets: [conflict]))
        try await Sample.write(a, [first], mode: .seal)
        try await Sample.write(a, [second], at: day2, mode: .seal)
        try await Sample.write(a, [Sample.note("不应新增", at: day3)], at: day3)
        let local = try await Sample.write(b, [first], mode: .seal)
        second.blocks[0].text = "本机"
        let other = try await Sample.write(b, [second], at: day2, mode: .seal)
        for file in [missing, conflict] { try fm.removeItem(at: b.media.url(for: file)) }
        let before = try await b.checkLibrary()
        XCTAssertEqual(before, LibraryCheck(days: 2, originals: 3, missing: 2, firstIssue: local.day))
        let backup = try await a.backup(password: "样本")
        defer { backup.discard() }
        let bytes = try Data(contentsOf: backup.file)
        try Data(bytes.dropLast()).write(to: backup.file)
        do {
            _ = try await b.restore(backup.file, password: "样本", repairOnly: true)
            XCTFail("尾帧损坏时不发布已暂存的原件")
        } catch BackupCipher.Failure.invalidData {}
        XCTAssertTrue(try b.media.isMissing(missing.fileName))
        try bytes.write(to: backup.file)
        let progress = Progress(totalUnitCount: -1)
        let result = try await b.restore(backup.file, password: "样本", progress: progress, repairOnly: true)
        XCTAssertEqual(result.repaired, 1)
        XCTAssertTrue(progress.isFinished)
        XCTAssertEqual(try b.media.load(missing), payload)
        XCTAssertEqual(try b.media.load(kept), Data([1, 2, 3]))
        XCTAssertTrue(try b.media.isMissing(conflict.fileName))
        let unchanged = try await b.entry(local.day), original = try await b.entry(other.day)
        let count = try await b.days().count
        XCTAssertEqual(unchanged, local)
        XCTAssertEqual(original, other)
        XCTAssertEqual(count, 2)
        let bad = b.media.url(for: missing)
        var damaged = try Data(contentsOf: bad)
        damaged[damaged.endIndex - 1] ^= 1
        try damaged.write(to: bad)
        let checked = try await b.checkLibrary()
        XCTAssertEqual(checked, LibraryCheck(days: 2, originals: 3, missing: 1, unreadable: 1, firstIssue: local.day))
        let repeated = try await b.restore(backup.file, password: "样本", repairOnly: true)
        XCTAssertEqual(repeated.repaired, 0)
        XCTAssertEqual(try Data(contentsOf: bad), damaged)
    }

    func testRepairRollsBackEarlierMovesWhenLaterOriginalDoesNotMatch() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let files = [MediaFile(name: "初.png"), MediaFile(name: "末.png")].sorted { $0.fileName < $1.fileName }
        var note = Sample.note("两份原件")
        note.blocks.append(DiaryBlock(kind: .photo, assets: files))
        for file in files { try store.media.save(Data([1, 2, 3]), as: file) }
        let entry = try await Sample.write(store, [note], mode: .seal)
        let backup = try await store.backup(password: "样本")
        defer { backup.discard() }

        // Simulate an upgraded library. Only its old folder acknowledgement
        // for the last original in publication order survived.
        let database = try JournalDatabase(folder: root)
        try database.prepareSync(reset: false)
        try database.execute("DELETE FROM original_proofs")
        let last = files[1]
        let earlier = AttachmentProof(fileName: last.fileName, size: 3, digest: Data(repeating: 0, count: 32))
        try database.confirm(last, proof: earlier, stamp: LocalMediaStamp(store.media.url(for: last)))
        for file in files { try FileManager.default.removeItem(at: store.media.url(for: file)) }
        let progress = Progress(totalUnitCount: -1)
        do {
            _ = try await store.restore(backup.file, password: "样本", progress: progress, repairOnly: true)
            XCTFail("后一个原件不符时必须撤回前一个")
        } catch JournalFailure.invalid {}
        XCTAssertEqual(progress.completedUnitCount, progress.totalUnitCount - 1)
        for file in files { XCTAssertTrue(try store.media.isMissing(file.fileName)) }
        XCTAssertEqual(try database.verified(last)?.proof, earlier)
        XCTAssertNil(try database.originalProof(files[0].fileName))
        let current = try await store.entry(entry.day)
        XCTAssertEqual(current, entry)
    }

    func testIndependentRepairAfterExpiryDeletionAndChangesToOtherPassages() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday
        let source = try JournalStore(folder: root.appending(path: "source"))
        let image = MediaFile(name: "手绘.png")
        let payload = Data(repeating: 41, count: FileFrames.chunk + 3)
        try source.media.save(payload, as: image)
        var original = Sample.note("要保留的文字")
        original.blocks.append(DiaryBlock(kind: .drawing, text: "窗台", assets: [image]))
        let saved = try await Sample.write(source, [original])
        let package = try await source.backup(password: "样本")
        defer { package.discard() }
        enum Change: CaseIterable { case expiry, deletion, otherPassage, legacy, caption }
        for change in Change.allCases {
            let folder = root.appending(path: UUID().uuidString)
            let target = try JournalStore(folder: folder)
            _ = try await target.restore(package.file, password: "样本")
            switch change {
            case .expiry, .legacy:
                if change == .legacy {
                    let previous = try JournalDatabase(folder: folder)
                    try previous.execute("DROP TRIGGER retain_original_proof; DROP TABLE original_proofs; DROP TABLE folder_files")
                    previous.close()
                    let reopened = try JournalDatabase(folder: folder)
                    XCTAssertNil(try reopened.originalProof(image.fileName))
                    reopened.close()
                    let check = try await target.checkLibrary()
                    XCTAssertEqual(check.withoutProof, 1)
                    XCTAssertTrue(check.message.contains("只确认了文件可读"))
                }
                try await target.settle(at: t + 4 * 86_400, zone: .gmt)
            case .caption:
                var updated = original
                updated.blocks[1].text = "窗台上的花"
                try await Sample.write(target, [updated], at: t + 1)
            case .deletion, .otherPassage:
                let addition = Sample.note("后来写的另一段", at: t + 5)
                try await Sample.write(target, [original, addition], at: t + 5)
                if change == .deletion {
                    let ticket = try await target.begin(saved.day, at: t + 6, zone: .gmt)
                    try await target.remove(ticket, at: t + 7, zone: .gmt)
                    _ = try await target.restore(package.file, password: "样本")
                }
            }
            let before = try await target.entry(saved.day)
            try FileManager.default.removeItem(at: target.media.url(for: image))
            let full = try await target.restore(package.file, password: "样本")
            XCTAssertEqual(full.conflicts, [saved.day])
            XCTAssertTrue(try target.media.isMissing(image.fileName))
            let report = try await target.restore(package.file, password: "样本", repairOnly: true)
            XCTAssertEqual(report.repaired, 1)
            XCTAssertEqual(report.conflicts, [.otherPassage, .caption].contains(change) ? [saved.day] : [])
            XCTAssertEqual(try target.media.load(image), payload)
            let after = try await target.entry(saved.day)
            XCTAssertEqual(before, after)
            let check = try await target.checkLibrary()
            XCTAssertEqual(check, LibraryCheck(days: 1, originals: 1))
            let again = try await target.restore(package.file, password: "样本", repairOnly: true)
            XCTAssertEqual(again.repaired, 0)
        }
    }

    func testRepairFollowsAMoveOnlyWithALiveReferenceAndAPriorProof() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday, window = WritingWindow(now: t, zone: .gmt)
        let file = MediaFile(name: "桥.jpg")
        let bytes = Data([8, 2, 5])
        var part = Sample.note("雨后")
        part.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let store = try JournalStore(folder: root)
        try store.media.save(bytes, as: file)
        try await Sample.write(store, [part])
        let backup = try await store.backup(password: "样本")
        defer { backup.discard() }
        let ticket = try await store.begin(window.today, at: t, zone: .gmt)
        _ = try await store.move(part.id, in: ticket, at: t + 1, zone: .gmt)
        _ = try await store.save([], in: ticket, revision: 1, mode: .finish, at: t + 1, zone: .gmt)
        let db = try JournalDatabase(folder: root)
        let proof = try XCTUnwrap(db.originalProof(file.fileName))
        try store.media.removeOriginal(at: store.media.url(for: file))
        func check(_ count: Int, line: UInt = #line) async throws {
            let before = try [window.today, window.yesterday].map { try db.entry($0) }
            let report = try await store.restore(backup.file, password: "样本", repairOnly: true)
            XCTAssertEqual(report.repaired, count, line: line)
            XCTAssertEqual(try [window.today, window.yesterday].map { try db.entry($0) }, before, line: line)
            XCTAssertEqual(try store.media.isMissing(file.fileName), count == 0, line: line)
        }
        try db.execute("DELETE FROM original_proofs")
        try await check(0)
        try db.rememberOriginal(proof)
        try db.execute("DELETE FROM day_info")
        XCTAssertNil(try db.mediaReferences())
        try await check(1)
        XCTAssertEqual(try store.media.load(file), bytes)
        XCTAssertNil(try db.mediaReferences())
        let other = try await store.begin(window.yesterday, at: t + 2, zone: .gmt)
        try await store.remove(other, at: t + 2, zone: .gmt)
        try store.media.removeOriginal(at: store.media.url(for: file))
        XCTAssertEqual(try db.originalProof(file.fileName), proof)
        try await check(0)
    }

    func testRestoreAndRepairRejectDifferentBytesForAKnownMissingOriginal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try JournalStore(folder: root.appending(path: "source"))
        let image = MediaFile(name: "同名.png")
        var part = Sample.note("同一段")
        part.blocks.append(DiaryBlock(kind: .photo, assets: [image]))
        try source.media.save(Data([1, 2, 3]), as: image)
        let entry = try await Sample.write(source, [part])
        let backup = try await source.backup(password: "样本")
        defer { backup.discard() }
        for repair in [false, true] {
            let folder = root.appending(path: UUID().uuidString)
            let target = try JournalStore(folder: folder)
            try target.media.save(Data([3, 2, 1]), as: image)
            try await Sample.write(target, [part])
            if !repair {
                let ticket = try await target.begin(entry.day, at: Sample.midday, zone: .gmt)
                try await target.remove(ticket, at: Sample.midday + 2, zone: .gmt)
            }
            let prior = try await target.entry(entry.day)
            try FileManager.default.removeItem(at: target.media.url(for: image))
            do {
                _ = try await target.restore(backup.file, password: "样本", repairOnly: repair)
                XCTFail("不能在已有摘要不符时接收同名同长度的文件")
            } catch JournalFailure.invalid {}
            let current = try await target.entry(entry.day)
            XCTAssertEqual(current, prior)
            XCTAssertTrue(try target.media.isMissing(image.fileName))
        }
    }

    func testCheckCatchesMalformedRowAndPlainEmptyFileWithoutWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try JournalStore(folder: root)
        let file = MediaFile(name: "空.png")
        var note = Sample.note("字")
        note.blocks.append(DiaryBlock(kind: .drawing, assets: [file]))
        try library.media.save(Data([4]), as: file)
        try await Sample.write(library, [note])
        try Data().write(to: library.media.url(for: file))
        let database = try JournalDatabase(folder: root)
        try database.execute("INSERT INTO days VALUES ('2025-12-01', x'7B', 1, 1, 0)")
        let progress = Progress(totalUnitCount: -1)
        let checked = try await library.checkLibrary(progress: progress)
        XCTAssertTrue(progress.isFinished)
        let brokenDay = try XCTUnwrap(Day("2025-12-01"))
        XCTAssertEqual(checked, LibraryCheck(days: 1, unreadableDays: 1, originals: 1,
                                             unreadable: 1, firstIssue: brokenDay))
        XCTAssertTrue(checked.message.contains(brokenDay.description))
        do {
            let file = try await library.backup(password: "样本")
            file.discard()
            XCTFail("含损坏日记的库不应生成备份")
        } catch let issue as BackupSourceIssue {
            XCTAssertEqual(issue, .entry(brokenDay))
            XCTAssertTrue(issue.localizedDescription.contains(brokenDay.description))
            XCTAssertEqual(LibraryLog.category(issue), "invalid")
        }
        let usage = try await library.storageUsage()
        XCTAssertTrue(usage.incomplete)
        XCTAssertEqual(try database.query("SELECT 1 FROM days WHERE entry=x'7B'"), 1)
        let cancelled = Progress(totalUnitCount: -1)
        cancelled.cancel()
        do { _ = try await library.checkLibrary(progress: cancelled); XCTFail() } catch is CancellationError {}
    }

    func testDatePrecisionSurvivesRestoreAndExport() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try JournalStore(folder: root.appending(path: "source"))
        let target = try JournalStore(folder: root.appending(path: "target"))
        var imported = Sample.note("纸上")
        imported.dateOnly = true
        imported.city = "样本城市"
        imported.place = "样本公园"
        XCTAssertNil(imported.displayPlace)
        XCTAssertEqual(imported.fullSignature, "6 月 16 日")
        let entry = try await Sample.write(source, [imported, Sample.note("正午")])
        let archive = try await source.backup(password: "样例")
        defer { archive.discard() }
        _ = try await target.restore(archive.file, password: "样例")
        let restored = try await target.entry(entry.day)
        XCTAssertEqual(restored?.passages.first, imported)
        let file = try await target.export(.text, days: [entry.day])
        defer { file.discard() }
        let body = try String(contentsOf: file.file, encoding: .utf8)
        XCTAssertEqual(body, "2026-06-16\n\n纸上\n6 月 16 日\n\n正午\n6 月 16 日　12:00")
        let pdf = try await target.export(.pdf, days: [entry.day])
        defer { pdf.discard() }
        let book = try XCTUnwrap(PDFDocument(url: pdf.file))
        XCTAssertFalse(try XCTUnwrap(book.string).contains("样本"))
        let page = try XCTUnwrap(book.page(at: 0))
        // PDFKit can group the right-aligned stamps separately from the prose.
        let dates = book.findString("6 月 16 日", withOptions: []).map { $0.bounds(for: page).midY }
        let times = book.findString("12:00", withOptions: [])
        XCTAssertEqual(dates.count, 2)
        XCTAssertEqual(times.count, 1)
        XCTAssertEqual(try XCTUnwrap(times.first).bounds(for: page).midY, try XCTUnwrap(dates.min()), accuracy: 1)
    }

    func testRestoreReportsSameWritingWithDifferentSealsAndDeletions() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appending(path: "archive"), b = root.appending(path: "local")
        let archive = try JournalDatabase(folder: a)
        let local = try JournalDatabase(folder: b)
        let t = Sample.midday
        var expected = [JournalEntry]()
        enum Difference: CaseIterable { case editable, automatic, sealTime, removal, fixed, fixedLate, none }
        for (i, difference) in Difference.allCases.enumerated() {
            let time = t + Double(i) * 86_400
            let day = Day(time, zone: .gmt)
            let first = Sample.note("原文", at: time)
            var saved = JournalEntry(day: day, passages: [first])
            var current = saved
            if difference != .removal { saved.seal(at: time + 5) }
            switch difference {
            case .editable: break
            case .automatic: current.seal(at: time + 5, automatic: true)
            case .sealTime: current.seal(at: time + 6)
            case .removal: saved.removals[UUID()] = time + 1
            case .fixed, .fixedLate:
                let extra = Sample.note("异机封存", at: time + (difference == .fixed ? 1 : 6))
                func joined(_ delay: TimeInterval) -> JournalEntry {
                    var independent = JournalEntry(day: day, passages: [extra])
                    independent.seal(at: time + delay)
                    return saved.merging(independent)
                }
                current = joined(8)
                saved = joined(7)
            case .none: current = saved
            }
            try archive.put(saved)
            try local.put(current)
            expected.append(current)
        }
        archive.close()
        local.close()
        let source = try JournalStore(folder: a), target = try JournalStore(folder: b)
        let backup = try await source.backup(password: "封存边界")
        defer { backup.discard() }
        for repair in [false, true] {
            let result = try await target.restore(backup.file, password: "封存边界", repairOnly: repair)
            XCTAssertEqual(result.unchanged, 1)
            XCTAssertEqual(result.conflicts, expected.dropLast().map(\.day))
            let message = repair ? result.repairMessage : result.message
            for conflict in expected.dropLast() { XCTAssertTrue(message.contains(conflict.day.description)) }
            XCTAssertFalse(message.contains(try XCTUnwrap(expected.last).day.description))
            XCTAssertEqual(result.added, 0)
            XCTAssertEqual(result.repaired, 0)
        }
        for entry in expected {
            let item = try await target.entry(entry.day)
            XCTAssertEqual(item, entry)
        }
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

    func testLargeRestoreKeepsForegroundReadsAvailableUntilPublication() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root.appending(path: "本机"), access: VaultSession(.init(size: .bits256)))
        let local = try await Sample.write(store, [Sample.note("本机原文")])
        let media = MediaVault(directory: root.appending(path: "样本"))
        let photo = MediaFile(name: "原图.jpeg")
        let bytes = Data(repeating: 0x53, count: 3 * FileFrames.chunk + 19)
        try media.save(bytes, as: photo)
        let archive = root.appending(path: "多日.diary")
        // The day rows and search index together exceed the 2 MiB worker cache.
        let count = 32, text = String(repeating: "x", count: 64 << 10)
        try DiaryBackup.write(count: count, media: media, password: "样本", to: archive) { i in
            let date = Sample.midday - Double((i + 1) * 86_400)
            var part = Sample.note("待补日" + text, at: date)
            if i == 0 { part.blocks.append(DiaryBlock(kind: .photo, assets: [photo])) }
            return JournalEntry(day: Day(date, zone: .gmt), passages: [part])
        }

        for cancel in [true, false] {
            let paused = expectation(description: "正在核对原件")
            let publishing = expectation(description: "索引已写，事务未提交")
            let release = DispatchSemaphore(value: 0)
            let progress = Progress(totalUnitCount: -1)
            let watcher = progress.observe(\.completedUnitCount, options: .old) { value, change in
                let remaining = value.totalUnitCount - value.completedUnitCount
                let previous = value.totalUnitCount - (change.oldValue ?? 0)
                if remaining < 2 << 20, previous >= 2 << 20 { paused.fulfill() }
                else if remaining == 1 { publishing.fulfill() }
                else { return }
                XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
            }
            defer { watcher.invalidate() }
            let restoring = Task { try await store.restore(archive, password: "样本", progress: progress) }
            await fulfillment(of: [paused], timeout: 8)
            do {
                try await store.settle(at: Sample.midday, zone: .gmt)
                let index = try await store.skyIndex()
                let page = try await store.entryForReading(local.day)
                let matches = try await store.matches("待补日")
                XCTAssertEqual(index.0, [local.day])
                XCTAssertEqual(page, local)
                XCTAssertTrue(matches.isEmpty)
                XCTAssertFalse(FileManager.default.fileExists(atPath: store.media.url(for: photo).path))
            } catch { XCTFail("核对附件时前台读取失败，\(error)") }
            release.signal()
            await fulfillment(of: [publishing], timeout: 10)
            // The rollback journal has spilled. These are real SQLite readers
            // on the main connection; closing a search must not cancel restore.
            let reader = Task { try await store.days() }
            let search = Task { try await store.matches("待补日") }
            let deadline = ContinuousClock.now + .seconds(3)
            while await store.restoreReaders?.count != 2, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let waiting = await store.restoreReaders?.count
            XCTAssertEqual(waiting, 2)
            search.cancel()
            do { _ = try await search.value; XCTFail("已取消的检索不能继续") } catch is CancellationError {}
            if cancel { progress.cancel() }
            release.signal()
            let visible = try await reader.value
            XCTAssertEqual(visible.count, cancel ? 1 : count + 1)
            do {
                let report = try await restoring.value
                XCTAssertFalse(cancel)
                XCTAssertEqual(report.added, count)
                XCTAssertEqual(try store.media.load(photo), bytes)
            } catch is CancellationError {
                XCTAssertTrue(cancel)
                XCTAssertFalse(FileManager.default.fileExists(atPath: store.media.url(for: photo).path))
            }
            let days = try await store.days(), hits = try await store.matches("待补日")
            XCTAssertEqual(days.count, cancel ? 1 : count + 1)
            XCTAssertEqual(hits.count, cancel ? 0 : count)
        }
    }

    func testCancelRestoreReleasesAWaitingProviderBeforeTheFileArrives() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root.appending(path: "原库"))
        let held = root.appending(path: "尚未下载.diary")
        try Data().write(to: held)
        let occupied = expectation(description: "文件服务持有写权限")
        let released = expectation(description: "文件服务退出")
        let allow = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            defer { released.fulfill() }
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: held, options: .forReplacing, error: &error) { _ in
                occupied.fulfill()
                _ = allow.wait(timeout: .now() + 5)
            }
            XCTAssertNil(error)
        }
        await fulfillment(of: [occupied], timeout: 2)
        let cancelled = expectation(description: "文件服务仍占用时可以退出恢复")
        let restore = Task {
            defer { cancelled.fulfill() }
            do {
                _ = try await store.restore(held, password: "样本")
                XCTFail("未取得文件")
            } catch is CancellationError {} catch { XCTFail(String(describing: error)) }
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while await store.canMaintainLibrary && ContinuousClock.now < deadline { await Task.yield() }
        // The provider still holds the file. Let the reader enter coordination.
        try await Task.sleep(for: .milliseconds(50))
        let available = await store.canMaintainLibrary
        XCTAssertFalse(available)
        restore.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        allow.signal()
        await fulfillment(of: [released], timeout: 2)
        let idle = await store.canMaintainLibrary
        XCTAssertTrue(idle)
    }

    func testPausedExportLeavesStoreUsableAndRejectsAnOldGeneration() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = VaultSession()
        let store = try JournalStore(folder: root, access: access)
        var entry = try await Sample.write(store, [Sample.note("第一版")])
        for lock in [false, true] {
            let paused = expectation(description: "正在导出")
            let resume = DispatchSemaphore(value: 0)
            let progress = Progress(totalUnitCount: -1)
            // Pause the dedicated transfer queue after reading one complete day.
            let watcher = progress.observe(\.completedUnitCount) { value, _ in
                guard value.completedUnitCount == 1 else { return }
                paused.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 3), .success)
            }
            defer { watcher.invalidate() }
            let day = entry.day
            let export = Task { try await store.export(.text, days: [day], progress: progress) }
            await fulfillment(of: [paused], timeout: 3)
            let visible = try await store.entryForReading(day)
            XCTAssertEqual(visible, entry)
            let canPrune = await store.canMaintainLibrary
            XCTAssertFalse(canPrune)
            if lock {
                access.lock()
                await store.closeIfLocked()
                access.activate(nil)
                try await store.resume()
            } else {
                entry = try await Sample.write(store, [Sample.note("第二版")])
            }
            resume.signal()
            do {
                let stale = try await export.value
                stale.discard()
                XCTFail("不可交付过期文件")
            } catch is CancellationError {
                XCTAssertTrue(lock)
            } catch JournalFailure.busy {
                XCTAssertFalse(lock)
            }
            let canMaintain = await store.canMaintainLibrary
            XCTAssertTrue(canMaintain)
        }
    }

    func testCancelledExportAndInterruptedPickerHandoff() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = PrivacyLock(storage: TestCredentials(), verifyFace: { true })
        await lock.start()
        let store = try JournalStore(folder: root, access: lock.access)
        lock.store = store
        let asset = MediaFile(name: "一段声音.m4a")
        let bytes = Data(repeating: 27, count: FileFrames.chunk * 3)
        try store.media.save(bytes, as: asset)
        var passage = Sample.note("未交付")
        passage.blocks.append(DiaryBlock(kind: .audio, assets: [asset]))
        let day = try await Sample.write(store, [passage]).day
        let issued = try await lock.prepare(.firstSetup, password: "012345", kind: .sixDigits)
        let card = try XCTUnwrap(issued)
        try await lock.confirm(card.groups[card.challenge])

        let progress = Progress(totalUnitCount: -1)
        let watcher = progress.observe(\.fractionCompleted) { value, _ in
            // The text accounts for 1/4. Cancel on the first media chunk.
            if value.fractionCompleted > 0.25 { value.cancel() }
        }
        defer { watcher.invalidate() }
        do {
            let unexpected = try await store.export(.originals, days: [day], progress: progress)
            unexpected.discard()
            XCTFail("取消后仍交付了明文")
        } catch is CancellationError {}
        XCTAssertTrue(progress.isCancelled)
        XCTAssertLessThan(progress.fractionCompleted, 0.5)
        XCTAssertEqual(try store.media.load(asset), bytes)

        let sent = try await store.export(.text, days: [day])
        defer { sent.discard() }
        let delivery = PendingExport(sent, revision: lock.revision)
        XCTAssertEqual(delivery.take(for: lock)?.file, sent.file)
        XCTAssertNil(delivery.take(for: lock))
        let file = try await store.export(.originals, days: [day])
        let pending = PendingExport(file, revision: lock.revision)
        lock.lockNow()
        XCTAssertNil(pending.take(for: lock))
        let directory = file.file.deletingLastPathComponent()
        let deadline = ContinuousClock.now + .seconds(3)
        while FileManager.default.fileExists(atPath: directory.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        // A protected folder may refuse deletion until unlock. A retry
        // must never touch the separate directory already owned by Files.
        let delayed = try TransferFile(name: "未交付.txt")
        let parent = delayed.file.deletingLastPathComponent()
        let fm = FileManager.default
        try Data([1]).write(to: delayed.file)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            delayed.discard()
        }
        delayed.discard()
        XCTAssertTrue(fm.fileExists(atPath: parent.path))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        TransferFile.retryDiscards()
        let retry = ContinuousClock.now + .seconds(3)
        while fm.fileExists(atPath: parent.path), ContinuousClock.now < retry {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(fm.fileExists(atPath: parent.path))
        XCTAssertTrue(fm.fileExists(atPath: sent.file.path))
        XCTAssertTrue(fm.fileExists(atPath: store.media.url(for: asset).path))
    }

    func testExportControlsAndInclusiveSpansAcrossTenYears() {
        let days = (0..<3650).map { Day(Sample.midday - Double($0) * 86_400, zone: .gmt) }
        let first = days[0].date(), last = days[days.count - 1].date()
        for range in ExportRange.allCases {
            XCTAssertFalse(range.hasSelection(in: [], chosen: [], from: first, to: last))
            for picked: Set<Day> in [[], [days[5]], [days[5], days[3200]]] {
                let result = range.selection(in: days, chosen: picked, from: first, to: last)
                XCTAssertEqual(range.hasSelection(in: days, chosen: picked, from: first, to: last), !result.isEmpty)
            }
        }
        let sparse = days.enumerated().compactMap { $0.offset % 3 == 0 ? $0.element : nil }
        for (a, b) in [(0, 0), (1, 2), (1, 3), (3040, 7), (3649, 3649), (0, 3649), (3648, 3647)] {
            let expected = Set(sparse.filter { days[max(a, b)] <= $0 && $0 <= days[min(a, b)] })
            let from = days[a].date(), to = days[b].date()
            XCTAssertEqual(ExportRange.span.selection(in: sparse, chosen: [], from: from, to: to), expected)
            XCTAssertEqual(ExportRange.span.hasSelection(in: sparse, chosen: [], from: from, to: to), !expected.isEmpty)
        }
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
