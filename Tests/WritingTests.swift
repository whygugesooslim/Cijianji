import CryptoKit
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
    }
}
