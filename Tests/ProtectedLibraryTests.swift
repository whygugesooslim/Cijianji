import CryptoKit
import DiaryDomain
import XCTest
@testable import Diary

@MainActor
final class ProtectedLibraryTests: XCTestCase {
    func testConversionCannotReplaceAnotherWritersCommit() async throws {
        let root = Sample.root(), key = SymmetricKey(size: .bits256)
        let area = LibraryProtection.workArea(root)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: area) }
        let main = try JournalStore(folder: root)
        let page = try await Sample.write(main, [Sample.note("原稿")])
        let edit = Sample.note("交换前另存")
        let oldMedia: MediaVault
        do {
            let other = try JournalStore(folder: root)
            oldMedia = other.media
            do {
                try await main.protect(with: key) {
                    try await Sample.write(other, [edit])
                }
                XCTFail("旧副本不能替换独立连接仍在用的日记库")
            } catch JournalFailure.busy {}
            do {
                try await other.protect(with: key) { XCTFail("第一次升级失败不能解除原连接的共享保护") }
                XCTFail()
            } catch JournalFailure.busy {}
            try await Sample.write(other, [edit])
            let current = try await main.entry(page.day)
            XCTAssertEqual(current?.passages, [edit])
        }
        try await main.protect(with: key) {}
        XCTAssertThrowsError(try oldMedia.save(Data([7]), as: MediaFile(name: "已关闭的导入.jpg")))
        let photo = MediaFile(name: "新库.jpg")
        try main.media.save(Data([8]), as: photo)
        XCTAssertEqual(try main.media.load(photo), Data([8]))
        let encrypted = try await main.entry(page.day)
        XCTAssertEqual(encrypted?.passages, [edit])
    }

    func testOpeningDuringConversionCannotRecoverALiveSwap() async throws {
        let root = Sample.root(), key = SymmetricKey(size: .bits256)
        let area = LibraryProtection.workArea(root)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: area) }
        let main = try JournalStore(folder: root)
        let edit = Sample.note("保留")
        let page = try await Sample.write(main, [edit])
        let changed = JournalEntry(day: page.day, passages: [Sample.note("另一连接写下的字")])
        let separate = Sample.root()
        defer { try? FileManager.default.removeItem(at: separate) }
        try await main.protect(with: key) {
            XCTAssertThrowsError(try JournalDatabase(folder: root).put(changed)) {
                guard case JournalFailure.busy = $0 else { return XCTFail() }
            }
            XCTAssertThrowsError(try JournalStore(folder: root))
            try JournalDatabase(folder: separate).put(changed)
            XCTAssertTrue(FileManager.default.fileExists(atPath: area.appending(path: "Enabling").path))
        }
        XCTAssertEqual(try JournalDatabase(folder: separate).entry(page.day), changed)
        let saved = try await main.entry(page.day)
        XCTAssertEqual(saved, page)
    }

    func testReopeningDuringCredentialRemovalCannotRollbackALiveSwap() async throws {
        let root = Sample.root(), key = SymmetricKey(size: .bits256)
        let area = LibraryProtection.workArea(root)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: area) }
        let main = try JournalStore(folder: root, access: VaultSession(key))
        let edit = Sample.note("交换前")
        let page = try await Sample.write(main, [edit])
        try await main.removeProtection {
            XCTAssertThrowsError(try JournalStore(folder: root, access: VaultSession(key)))
            XCTAssertThrowsError(try JournalStore(folder: root))
            XCTAssertTrue(FileManager.default.fileExists(atPath: area.appending(path: "Disabling").path))
        }
        let saved = try await main.entry(page.day)
        XCTAssertEqual(saved?.passages, [edit])
        XCTAssertFalse(FileManager.default.fileExists(atPath: area.path))
    }

    func testPruneCannotRemoveUnregisteredMediaHeldByAnotherWriter() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cleaner = try JournalStore(folder: root)
        let file = MediaFile(name: "待入稿.jpg"), unused = MediaFile(name: "放弃.jpg")
        let data = Data([1, 7, 3])
        do {
            let writer = try JournalStore(folder: root)
            let ticket = try await writer.begin(at: Sample.midday, zone: .gmt)
            try writer.media.save(data, as: file)
            try writer.media.save(data, as: unused)
            try await cleaner.pruneMedia()
            XCTAssertEqual(try writer.media.load(file), data)
            var note = Sample.note("和照片一起")
            note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
            _ = try await writer.save([note], in: ticket, revision: 1, mode: .finish, at: Sample.midday, zone: .gmt)
            try await cleaner.pruneMedia()
            XCTAssertTrue(try writer.media.isMissing(unused.fileName))
            let next = try await writer.begin(at: Sample.midday, zone: .gmt)
            try writer.media.save(data, as: unused)
            try await writer.abandonOpening(next)
            try await cleaner.pruneMedia()
            XCTAssertTrue(try writer.media.isMissing(unused.fileName))
            try writer.media.save(data, as: unused)
            try await cleaner.pruneMedia()
            XCTAssertEqual(try writer.media.load(unused), data)
        }
        try await cleaner.pruneMedia()
        XCTAssertEqual(try cleaner.media.load(file), data)
        XCTAssertTrue(try cleaner.media.isMissing(unused.fileName))
    }

    func testActiveVisitRemainsPrivateUntilWritingEnds() async throws {
        let root = Sample.root(), key = SymmetricKey(size: .bits256)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "主库")
        let main = try JournalStore(folder: url, access: VaultSession(key))
        let visit = try WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(key))
        do { try await main.removeProtection { XCTFail("尚未落笔也不能撤走暂存凭据") }; XCTFail() }
        catch JournalFailure.busy {}
        let draft = try await Sample.write(visit, [Sample.note("未收尾")])
        let warning = try await main.receiveWriting()
        XCTAssertEqual(warning, JournalStore.pendingNotice)
        let first = try await main.entry(draft.day)
        XCTAssertNil(first)
        XCTAssertEqual(try WritingInbox.pending(url).count, 1)
        let final = try await Sample.write(visit, [Sample.note("收尾")])
        await visit.retireWriting()
        let done = try await main.receiveWriting()
        XCTAssertNil(done)
        let result = try await main.entry(draft.day)
        XCTAssertEqual(result?.passages, final.passages)
    }

    func testRecordingWaitsForItsEditorAfterPublicationAndWhileRetrying() async throws {
        let root = Sample.root(), bytes = Data(repeating: 9, count: 512)
        defer { try? FileManager.default.removeItem(at: root) }
        for retry in [false, true] {
            let url = root.appending(path: UUID().uuidString)
            let writer = try JournalStore(folder: url), reader = try JournalStore(folder: url)
            let ticket = try await writer.begin(at: Sample.midday, zone: .gmt)
            let draft = try RecordingDraft(store: writer, day: ticket.day, began: Sample.midday, zone: .gmt)
            let file = draft.file(duration: 1)
            if retry {
                do { try await draft.commit(file, to: writer.media); XCTFail() }
                catch CocoaError.fileReadNoSuchFile {}
            } else {
                try bytes.write(to: draft.input)
                try await draft.commit(file, to: writer.media)
            }
            let notice = try await reader.receiveWriting()
            XCTAssertEqual(notice, JournalStore.pendingNotice)
            let prior = try await reader.entry(ticket.day)
            XCTAssertNil(prior)
            guard FileManager.default.fileExists(atPath: draft.folder.path) else {
                XCTFail("录音仍属于原编辑器")
                continue
            }
            if retry {
                try bytes.write(to: draft.input)
                try await draft.commit(file, to: writer.media)
            }
            var note = Sample.note("原插入位置")
            note.blocks.append(DiaryBlock(kind: .audio, assets: [file]))
            let saved = try await writer.save([note], in: ticket, revision: 1, mode: .finish, at: Sample.midday, zone: .gmt)
            draft.discard()
            let current = try await reader.entry(ticket.day)
            XCTAssertEqual(current, saved)
            XCTAssertEqual(current?.passages, [note])
            XCTAssertEqual(try reader.media.load(file), bytes)
            try await reader.requireMergedWriting()
        }
    }

    func testArrivalReadsTheSealCommittedWhilePublishingMedia() async throws {
        let root = Sample.root(), fm = FileManager.default, key = SymmetricKey(size: .bits256)
        defer { try? fm.removeItem(at: root) }
        for visit in [true, false] {
            let url = root.appending(path: UUID().uuidString)
            let main = try JournalStore(folder: url, access: VaultSession(key))
            let original = try await Sample.write(main, [Sample.note("原稿")])
            let bytes = Data(repeating: 75, count: FileFrames.chunk + 97)
            let file: MediaFile
            if visit {
                let writer = try WritingInbox.begin(beside: url, publicKey: WritingEnvelope.publicKey(key))
                file = MediaFile(name: "随笔.jpg")
                try writer.media.save(bytes, as: file)
                var part = Sample.note("暂存稿")
                part.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
                try await Sample.write(writer, [part])
                await writer.retireWriting()
            } else {
                let draft = try RecordingDraft(store: main, day: original.day, began: Sample.midday, zone: .gmt)
                file = draft.file(duration: 1)
                try bytes.write(to: draft.input)
                try await draft.commit(file, to: main.media)
                try fm.moveItem(at: main.media.url(for: file), to: draft.folder.appending(path: file.fileName))
            }
            // Hold an uncommitted revision until the copy has actually appeared.
            // The receiver can still read the old day, but cannot begin a write.
            let other = try JournalDatabase(folder: url, key: key)
            var edited = JournalEntry(day: original.day, passages: [Sample.note("改后封存")])
            edited.seal(at: Sample.midday + 1)
            try other.execute("BEGIN IMMEDIATE")
            try other.put(edited)
            let arrival = Task.detached { try await main.receiveWriting() }
            let deadline = ContinuousClock.now + .seconds(3)
            let target = main.media.url(for: file).path
            while !fm.fileExists(atPath: target), ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertTrue(fm.fileExists(atPath: target))
            try other.execute("COMMIT")
            let notice = try await arrival.value
            XCTAssertNil(notice)
            let result = try await main.entry(original.day)
            XCTAssertEqual(result?.passages, edited.passages)
            XCTAssertEqual(result?.sealedAt, edited.sealedAt)
            XCTAssertEqual(result?.late.count, 1)
            XCTAssertEqual(result?.media, [file])
            XCTAssertEqual(try main.media.load(file), bytes)
            try await main.requireMergedWriting()
        }
    }

    func testBackupFirstOneCardAcrossDevicesDisableAndExplicitReplacement() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = PrivacyLock(storage: TestCredentials(), verifyFace: { true })
        await start.start()
        let source = try JournalStore(folder: root.appending(path: "source"), access: start.access)
        start.store = source
        let card = RecoveryCode()
        let grouped = card.groups.joined(separator: "-").lowercased()
        XCTAssertFalse(start.hasRecoveryKey)
        try await start.registerBackupKey(card.fingerprint)
        let key = try await start.backupKey(grouped)
        try await Sample.write(source, [Sample.note("起笔")], mode: .seal)
        let file = try await source.backup(password: key.compact)
        defer { file.discard() }
        let credentials = TestCredentials()
        let next = PrivacyLock(storage: credentials, verifyFace: { true })
        await next.start()
        let library = try JournalStore(folder: root.appending(path: "target"), access: next.access)
        next.store = library
        let report = try await library.verifyBackup(file.file, password: grouped)
        XCTAssertFalse(next.hasRecoveryKey)
        let restored = try await library.restore(file.file, password: grouped)
        XCTAssertEqual(restored.recoveryFingerprint, report.recoveryFingerprint)
        XCTAssertFalse(next.hasRecoveryKey)
        try await next.registerBackupKey(XCTUnwrap(report.recoveryFingerprint))
        do {
            _ = try await next.prepare(.firstSetup, password: "493216", kind: .sixDigits, using: RecoveryCode().compact)
            XCTFail("先备份时已登记的密钥不可替换")
        } catch LockIssue.invalidKey {}
        let issued = try await next.prepare(.firstSetup, password: "493216", kind: .sixDigits, using: grouped)
        XCTAssertNil(issued)
        XCTAssertTrue(next.enabled)
        let current = try await credentials.load()
        let bytes = try JSONEncoder().encode(current)
        XCTAssertNil(bytes.range(of: Data(card.compact.utf8)))
        let oldPassword = try await next.backupKey(grouped)
        XCTAssertEqual(oldPassword.compact, key.compact)
        try await next.disable(password: "493216")
        next.access.lock()
        await library.closeIfLocked()
        let reboot = PrivacyLock(storage: credentials, verifyFace: { true })
        await reboot.start()
        let reopened = try JournalStore(folder: root.appending(path: "target"), access: reboot.access)
        reboot.store = reopened
        XCTAssertTrue(reboot.hasRecoveryKey)
        do { _ = try await reboot.backupKey("493216"); XCTFail() } catch LockIssue.invalidKey {}
        let again = try await reboot.prepare(.firstSetup, password: "123456", kind: .sixDigits, using: grouped)
        XCTAssertNil(again)
        let rotation = try await reboot.prepare(.password("123456"), password: "123456", kind: .sixDigits, replacing: true)
        let rotated = try XCTUnwrap(rotation)
        _ = try await reboot.backupKey(grouped)
        try await reboot.confirm(rotated.groups[rotated.challenge])
        do { _ = try await reboot.backupKey(grouped); XCTFail() } catch LockIssue.invalidKey {}
        _ = try await reboot.backupKey(rotated.groups.joined())
        let old = try await reopened.verifyBackup(file.file, password: grouped)
        XCTAssertEqual(report, old)
    }

    func testLegacyCredentialRetainsCardAndOriginalBackupPasswords() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestCredentials()
        let code = RecoveryCode()
        let original = try LockCredential(password: "028461", kind: .sixDigits, recovery: code)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        fields.removeValue(forKey: "recoveryFingerprint")
        let legacy = try JSONDecoder().decode(LockCredential.self, from: JSONSerialization.data(withJSONObject: fields))
        await storage.set(legacy)
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
        await gate.start()
        try await gate.unlock(password: "028461")
        let store = try JournalStore(folder: root, access: gate.access)
        gate.store = store
        try await Sample.write(store, [Sample.note("老日记")])
        let phrase = " " + code.groups.joined(separator: "-").lowercased() + " "
        let archive = try await store.backup(password: phrase)
        defer { archive.discard() }
        let read = try await store.verifyBackup(archive.file, password: phrase)
        XCTAssertNil(read.recoveryFingerprint)
        let change = try await gate.prepare(.password("028461"), password: "密码改成另一种形式", kind: .phrase)
        XCTAssertNil(change)
        let key = try await gate.backupKey(code.compact)
        XCTAssertEqual(key.fingerprint, code.fingerprint)
        try await gate.disable(password: "密码改成另一种形式")
        let retained = try await gate.backupKey(code.compact)
        XCTAssertEqual(retained.compact, code.compact)
    }

    func testLockRecoveryAndRemovalKeepSealsAttachmentsAndIndex() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestCredentials()
        let gate = PrivacyLock(storage: storage, verifyFace: { true }, verifyOwner: { true })
        await gate.start()
        let store = try JournalStore(folder: root, access: gate.access)
        gate.store = store
        let photo = MediaFile(name: "样本.jpg")
        let bytes = Data(repeating: 39, count: 513)
        let text = "测试检索，路上洗了个脚"
        var note = Sample.note(text)
        note.blocks.append(DiaryBlock(kind: .photo, text: "半池波光", assets: [photo]))
        try store.media.save(bytes, as: photo)
        let page = try await Sample.write(store, [note], mode: .seal)
        let proof = try store.media.proof(photo.fileName)
        try await store.chooseSync(folderID: "test-only", link: FolderLink(bookmark: Data([3]), name: "授权目录"))
        let sync = try await store.agreement()
        let file = root.appending(path: "Journal.sqlite")
        let plain = try Data(contentsOf: file)
        XCTAssertNotNil(plain.range(of: Data(text.utf8)))
        let issued = try await gate.prepare(.firstSetup, password: "013579", kind: .sixDigits)
        let card = try XCTUnwrap(issued)
        try await gate.confirm(card.groups[card.challenge])

        let protected = try Data(contentsOf: file)
        let original = try Data(contentsOf: store.media.url(for: photo))
        for fragment in [text, "半池波光", "SQLite format 3", "test-only", "search_text"] {
            XCTAssertNil(protected.range(of: Data(fragment.utf8)))
        }
        XCTAssertNil(original.range(of: bytes))
        XCTAssertThrowsError(try JournalStore(folder: root))
        XCTAssertThrowsError(try JournalStore(folder: root, access: VaultSession(.init(size: .bits256))))
        gate.lockNow()
        XCTAssertThrowsError(try store.media.load(photo))
        do { _ = try await store.days(); XCTFail("应用锁定后仍可读取日期") } catch {}
        await store.closeIfLocked()
        let displaced = root.appending(path: "unavailable.sqlite")
        try FileManager.default.moveItem(at: file, to: displaced)
        do { try await gate.unlock(password: "013579"); XCTFail("库暂不可用时应保留遮挡") } catch {}
        XCTAssertTrue(gate.covered)
        XCTAssertNotNil(gate.unlockNotice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.moveItem(at: displaced, to: file)
        try await gate.unlock(password: "013579")
        XCTAssertNil(gate.unlockNotice)
        let hits = try await store.matches("洗脚")
        XCTAssertEqual(hits.map(\.id), [page.day])
        let captions = try await store.matches("", media: .photo)
        XCTAssertEqual(captions.map(\.excerpt), ["半池波光"])

        let changed = try await gate.prepare(.password("013579"), password: "换个测试密码23", kind: .phrase)
        XCTAssertNil(changed)
        gate.lockNow()
        let next = try await gate.prepare(.recovery(card.groups.joined()), password: "321654", kind: .sixDigits)
        XCTAssertNil(next)
        XCTAssertEqual(try Data(contentsOf: file), protected)
        XCTAssertEqual(try Data(contentsOf: store.media.url(for: photo)), original)
        XCTAssertEqual(try store.media.load(photo), bytes)
        let read = try await store.entry(page.day)
        XCTAssertEqual(read, page)
        let found = try await store.matches("波光")
        XCTAssertEqual(found.map(\.id), [page.day])
        let export = try await store.export(.originals, days: [page.day])
        defer { export.discard() }
        XCTAssertEqual(try Data(contentsOf: export.file.appending(path: "001.jpg")), bytes)

        try await gate.disable(password: "321654")
        let restored = try JournalStore(folder: root)
        let value = try await restored.entry(page.day)
        let agreement = try await restored.agreement()
        XCTAssertEqual(value, page)
        XCTAssertEqual(agreement, sync)
        XCTAssertEqual(try Data(contentsOf: restored.media.url(for: photo)), bytes)
        XCTAssertEqual(try JournalDatabase(folder: root).originalProof(photo.fileName), proof)
        XCTAssertFalse(FileManager.default.fileExists(atPath: LibraryProtection.workArea(root).path))
    }

    func testConversionPreflightCancellationAndVerifiedCompletion() throws {
        let root = Sample.root()
        let area = LibraryProtection.workArea(root)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: area) }
        let source = try JournalDatabase(folder: root)
        let media = MediaVault(directory: root.appending(path: "Media"))
        let file = MediaFile(name: "长录音.m4a")
        let bytes = Data(repeating: 27, count: 3 * FileFrames.chunk + 7)
        try media.save(bytes, as: file)
        let key = SymmetricKey(size: .bits256)
        let progress = Progress(totalUnitCount: -1)
        XCTAssertThrowsError(try LibraryProtection.convert(root, source: source, media: media, to: key,
                                                           progress: progress, availableBytes: 100)) { error in
            guard case let LibraryProtection.Failure.space(required, available) = error else { return XCTFail() }
            XCTAssertGreaterThan(required, UInt64(bytes.count))
            XCTAssertEqual(available, 100)
        }
        XCTAssertFalse(source.closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: area.path))
        let observation = progress.observe(\.completedUnitCount, options: .new) { progress, _ in
            if progress.completedUnitCount > FileFrames.chunk { progress.cancel() }
        }
        XCTAssertThrowsError(try LibraryProtection.convert(root, source: source, media: media, to: key,
                                                           progress: progress)) { XCTAssertTrue($0 is CancellationError) }
        observation.invalidate()
        XCTAssertTrue(progress.isCancelled)
        XCTAssertFalse(source.closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: area.path))
        XCTAssertEqual(try media.load(file), bytes)
        let partial = Progress(totalUnitCount: -1)
        let journal = try LibraryUsage.journalSize(root)
        try FileFrames.$writeLimit.withValue(UInt64(FileFrames.chunk + 128)) {
            do {
                try LibraryProtection.convert(root, source: source, media: media, to: key, progress: partial).close()
                XCTFail("第二块应当写满")
            } catch LibraryProtection.Failure.full { }
        }
        XCTAssertEqual(partial.completedUnitCount, Int64(journal) + Int64(FileFrames.chunk))
        XCTAssertFalse(source.closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: area.path))
        XCTAssertEqual(try media.load(file), bytes)
        let next = Progress(totalUnitCount: -1)
        try LibraryProtection.convert(root, source: source, media: media, to: key, progress: next).close()
        XCTAssertEqual(next.fractionCompleted, 1)
        XCTAssertFalse(next.isCancellable)
        XCTAssertEqual(try MediaVault(directory: media.directory, session: VaultSession(key)).load(file), bytes)
    }

    func testUsageCountsStoredCopiesOnceAcrossSealedAndLatePassages() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = VaultSession(SymmetricKey(size: .bits256))
        let store = try JournalStore(folder: root, access: access)
        let image = MediaFile(name: "照片.png"), sketch = MediaFile(name: "墨迹.png")
        let clip = MediaFile(name: "声音.m4a"), absent = MediaFile(name: "未收到.heic")
        let other = MediaFile(name: "旧附件.dat")
        for (i, file) in [image, sketch, clip, other, absent].enumerated() {
            try store.media.save(Data(repeating: 7, count: i + 1), as: file)
        }
        var note = Sample.note("风景")
        note.blocks += [DiaryBlock(kind: .photo, assets: [image, absent]), DiaryBlock(kind: .audio, assets: [clip])]
        var entry = try await Sample.write(store, [note], mode: .seal)
        try store.media.removeOriginal(at: store.media.url(for: absent))
        entry.late = [Passage(beganAt: Sample.midday + 1, blocks: [
            DiaryBlock(kind: .photo, assets: [image]), DiaryBlock(kind: .drawing, assets: [sketch])
        ])]
        try JournalDatabase(folder: root, key: access.read()).put(entry)
        let usage = try await store.storageUsage()
        let overhead = UInt64(FileFrames.headerLength + FileFrames.overhead)
        XCTAssertEqual(usage.photos, overhead + 1)
        XCTAssertEqual(usage.drawings, overhead + 2)
        XCTAssertEqual(usage.recordings, overhead + 3)
        XCTAssertEqual(usage.other, overhead + 4)
        XCTAssertEqual(usage.missing, 1)
        XCTAssertEqual(usage.journal, try FileFrames.regularSize(root.appending(path: "Journal.sqlite")))
        XCTAssertEqual(usage.total, usage.journal + overhead * 4 + 10)
        XCTAssertEqual(try store.media.load(other).count, 4)
    }

    func testInterruptedCopyUsesOnlyLiveDirectoryAndPreservesDraft() async throws {
        let root = Sample.root()
        let area = LibraryProtection.workArea(root)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: area) }
        let page = try await Sample.write(JournalStore(folder: root), [Sample.note("灯下的原稿")])
        let access = VaultSession(SymmetricKey(size: .bits256))
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        try fm.createDirectory(at: area.appending(path: "Enabling"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try JournalStore(folder: root, access: access)) { error in
            guard case LibraryProtection.Failure.interruptedEnable = error else { return XCTFail() }
        }
        do {
            let original = try JournalStore(folder: root)
            try await original.protect(with: XCTUnwrap(access.read())) {}
        }
        let store = try JournalStore(folder: root, access: access)
        let result = try await store.entry(page.day)
        XCTAssertEqual(result, page)
        XCTAssertFalse(fm.fileExists(atPath: area.path))

        let ticket = try await store.begin(page.day, at: Sample.midday, zone: .gmt)
        let master = try XCTUnwrap(access.read())
        access.lock()
        await store.closeIfLocked()
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        XCTAssertThrowsError(try JournalStore(folder: root))
        XCTAssertTrue(fm.fileExists(atPath: area.path))
        access.activate(master)
        try await store.resume()
        XCTAssertFalse(fm.fileExists(atPath: area.path))
        let saved = try await store.save([Sample.note("解锁后续写")], in: ticket, revision: 2, mode: .finish,
                                         at: Sample.midday, zone: .gmt)
        XCTAssertEqual(saved.passages.first?.plainText, "解锁后续写")
    }

    func testAttachmentFailureLeavesPlaintextOrCiphertextIntact() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestCredentials()
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
        await gate.start()
        let store = try JournalStore(folder: root, access: gate.access)
        gate.store = store
        let page = try await Sample.write(store, [Sample.note("原件")])
        let fm = FileManager.default
        let clip = MediaFile(name: "录音.m4a")
        let bad = store.media.url(for: clip)
        try fm.createDirectory(at: bad, withIntermediateDirectories: true)
        let issued = try await gate.prepare(.firstSetup, password: "654321", kind: .sixDigits)
        let card = try XCTUnwrap(issued)
        do { try await gate.confirm(card.groups[card.challenge]); XCTFail("不能跳过附件") } catch {}
        XCTAssertFalse(gate.enabled)
        let value = try await storage.load()
        XCTAssertNil(value)
        let original = try await store.entry(page.day)
        XCTAssertEqual(original, page)
        try fm.removeItem(at: bad)
        try store.media.save(Data([1,2,3]), as: clip)
        // The same confirmation screen remains visible after rollback.
        try await gate.confirm(card.groups[card.challenge])
        let data = try Data(contentsOf: bad)
        try data.dropLast().write(to: bad)
        do { try await gate.disable(password: "654321"); XCTFail("破损附件不能通过校验") } catch {}
        XCTAssertTrue(gate.enabled)
        try data.write(to: bad)
        gate.lockNow()
        try await gate.unlock(password: "654321")
        XCTAssertEqual(try store.media.load(clip), Data([1,2,3]))
        let intact = try await store.entry(page.day)
        XCTAssertEqual(intact, page)
    }

    func testEnablePreparesBeforePersistAndRejectsConcurrentChanges() async throws {
        let root = Sample.root()
        let area = LibraryProtection.workArea(root)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: area) }
        let original = try JournalStore(folder: root)
        let page = try await Sample.write(original, [Sample.note("原件")])
        let key = SymmetricKey(size: .bits256)
        let wrong = original.media.directory.appending(path: "unreadable")
        try fm.createDirectory(at: wrong, withIntermediateDirectories: true)
        do {
            try await original.protect(with: key) { XCTFail("转换失败不应写钥匙串") }
            XCTFail()
        } catch {}
        try fm.removeItem(at: wrong)
        for cancel in [false, true] {
            let progress = Progress(totalUnitCount: -1)
            do {
                try await original.protect(with: key, progress: progress) {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: area.appending(path: "Enabling/Journal.sqlite").path))
                    do { _ = try await original.begin(at: Sample.midday, zone: .gmt); XCTFail() } catch {}
                    if cancel { progress.cancel() } else { throw LockIssue.unavailable }
                }
                XCTFail()
            } catch {
                if cancel { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? LockIssue, .unavailable) }
            }
            XCTAssertFalse(fm.fileExists(atPath: area.path))
            let current = try await original.entry(page.day)
            XCTAssertEqual(current, page)
            XCTAssertNil(try original.media.session.read())
        }
    }

    func testInterruptedEnableRequiresAuthenticationAndRetainsLockedVisit() async throws {
        let root = Sample.root(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        for enable in [false, true] {
            let url = root.appending(path: UUID().uuidString)
            let page = try await Sample.write(JournalStore(folder: url), [Sample.note("原库")])
            let storage = TestCredentials()
            let key = SymmetricKey(size: .bits256)
            var saved = try LockCredential(password: "248601", kind: .sixDigits, recovery: RecoveryCode(), master: key)
            saved.writingKey = try WritingEnvelope.publicKey(key)
            await storage.set(saved)
            let gate = PrivacyLock(storage: storage, verifyFace: { true })
            await gate.start()
            do { _ = try await gate.resolveInterruptedEnable(in: url, encrypt: false); XCTFail() } catch {}
            let desk = try WritingInbox.begin(beside: url, publicKey: XCTUnwrap(gate.writingKey))
            try await Sample.write(desk, [Sample.note("锁屏新稿", at: Sample.midday + 1)])
            await desk.retireWriting()
            try await gate.unlock(password: "248601")
            let bad = url.appending(path: "Media/bad")
            try fm.createDirectory(at: bad, withIntermediateDirectories: true)
            do { _ = try await gate.resolveInterruptedEnable(in: url, encrypt: true); XCTFail() } catch {}
            XCTAssertTrue(gate.enabled)
            XCTAssertEqual(try WritingInbox.pending(url).count, 1)
            if enable { try fm.removeItem(at: bad) }
            _ = try await gate.resolveInterruptedEnable(in: url, encrypt: enable)
            XCTAssertEqual(gate.enabled, enable)
            let used = try await storage.load()
            XCTAssertEqual(used != nil, enable)
            let reopened = try JournalStore(folder: url, access: gate.access)
            let notice = try await reopened.receiveWriting()
            XCTAssertNil(notice)
            let result = try await reopened.entry(page.day)
            XCTAssertEqual(result?.passages.map(\.plainText), ["原库", "锁屏新稿"])
            if enable {
                do { _ = try await gate.resolveInterruptedEnable(in: url, encrypt: false); XCTFail() } catch {}
                XCTAssertThrowsError(try JournalStore(folder: url))
            }
        }
    }

    func testInterruptedDisableRetainsCiphertextUntilKeychainCommit() async throws {
        let root = Sample.root()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: LibraryProtection.workArea(root)) }
        let key = SymmetricKey(size: .bits256)
        let store = try JournalStore(folder: root, access: VaultSession(key))
        let page = try await Sample.write(store, [Sample.note("关闭前")])
        let file = root.appending(path: "Journal.sqlite")
        let sealed = try Data(contentsOf: file)
        do {
            try await store.removeProtection { throw LockIssue.unavailable }
            XCTFail("凭据清除失败时不应关闭应用锁")
        } catch LockIssue.unavailable {}
        XCTAssertEqual(try Data(contentsOf: file), sealed)
        XCTAssertTrue(store.media.session.locked)
        XCTAssertThrowsError(try JournalStore(folder: root))

        store.media.session.activate(key)
        try await store.resume()
        let reopened = try await store.entry(page.day)
        XCTAssertEqual(reopened, page)
        store.media.session.lock()
        await store.closeIfLocked()

        // Terminated after the swap. Authentication of the retained copy is
        // required before it can replace anything in the active directory.
        do {
            let db = try JournalDatabase(folder: root, key: key)
            let media = MediaVault(directory: root.appending(path: "Media"), session: VaultSession(key))
            try LibraryProtection.convert(root, source: db, media: media, to: nil, holdingOriginal: true).close()
        }
        XCTAssertNotEqual(try Data(contentsOf: file), sealed)
        XCTAssertThrowsError(try JournalStore(folder: root, access: VaultSession(.init(size: .bits256))))
        let resumed = try JournalStore(folder: root, access: VaultSession(key))
        let original = try await resumed.entry(page.day)
        XCTAssertEqual(original, page)
        XCTAssertEqual(try Data(contentsOf: file), sealed)
        XCTAssertFalse(fm.fileExists(atPath: LibraryProtection.workArea(root).path))
    }

    func testMissingOrBrokenDatabaseCannotReplaceAnExistingLibrary() throws {
        let fm = FileManager.default
        let root = Sample.root()
        let area = LibraryProtection.workArea(root)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: area) }
        let media = MediaVault(directory: root.appending(path: "Media"))
        let asset = MediaFile(name: "保留.png")
        try media.save(Data([53]), as: asset)
        XCTAssertThrowsError(try JournalStore(folder: root))
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        let previous = area.appending(path: "保留")
        try Data([42]).write(to: previous)
        let file = root.appending(path: "Journal.sqlite")
        for bytes in [Data(), Data("SQLite format 3\0".utf8), Data(repeating: 2, count: 128)] {
            try bytes.write(to: file)
            XCTAssertThrowsError(try JournalStore(folder: root))
            XCTAssertEqual(try Data(contentsOf: previous), Data([42]))
            XCTAssertEqual(try media.load(asset), Data([53]))
        }
    }
}
