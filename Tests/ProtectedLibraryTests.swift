import CryptoKit
import XCTest
@testable import Diary

@MainActor
final class ProtectedLibraryTests: XCTestCase {
    func testLockRecoveryAndRemovalKeepSealsAttachmentsAndIndex() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = TestCredentials()
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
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
        try await store.chooseSync(enabled: false, account: "test-only")
        let sync = try await store.agreement()
        let file = root.appending(path: "Journal.sqlite")
        let plain = try Data(contentsOf: file)
        XCTAssertNotNil(plain.range(of: Data(text.utf8)))
        let card = try await gate.prepare(.firstSetup, password: "013579", kind: .sixDigits)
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

        let changed = try await gate.prepare(.password("013579"), password: "换个测试密码", kind: .phrase)
        try await gate.confirm(changed.groups[changed.challenge])
        gate.lockNow()
        let next = try await gate.prepare(.recovery(changed.groups.joined()), password: "321654", kind: .sixDigits)
        try await gate.confirm(next.groups[next.challenge])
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
        XCTAssertFalse(FileManager.default.fileExists(atPath: LibraryProtection.workArea(root).path))
    }

    func testInterruptedCopyUsesOnlyLiveDirectoryAndPreservesDraft() async throws {
        let root = Sample.root()
        let area = LibraryProtection.workArea(root)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: area) }
        let page = try await Sample.write(JournalStore(folder: root), [Sample.note("灯下的原稿")])
        let access = VaultSession(SymmetricKey(size: .bits256))
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: area.appending(path: "Notebook"))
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
        let card = try await gate.prepare(.firstSetup, password: "654321", kind: .sixDigits)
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
