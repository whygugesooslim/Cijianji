import CryptoKit
import XCTest
@testable import Diary

private actor MemorySecrets: SyncSecrets {
    private var keys = [String: SyncCipher]()
    func load(_ folderID: String) -> SyncCipher? { keys[folderID] }
    func save(_ cipher: SyncCipher) { keys[cipher.folderID] = cipher }
}

@MainActor
final class FolderSyncTests: XCTestCase {
    private let fm = FileManager.default

    private func makeFolder(_ root: URL, name: String = "共享目录") throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func create(_ url: URL, using sync: FolderSync) async throws -> SyncCipher {
        sync.active = true
        await sync.select(url)
        let pairing = try XCTUnwrap(sync.pairing, sync.message ?? "")
        let cipher = try XCTUnwrap(pairing.creating)
        try await sync.confirm(pairing, input: cipher.groups[pairing.challenge])
        XCTAssertTrue(sync.enabled)
        XCTAssertNil(sync.pairing)
        return cipher
    }

    private func join(_ url: URL, using sync: FolderSync, secret: SyncCipher) async throws {
        sync.active = true
        await sync.select(url)
        let pairing = try XCTUnwrap(sync.pairing, sync.message ?? "")
        XCTAssertNil(pairing.creating)
        try await sync.confirm(pairing, input: secret.groups.joined(separator: " "))
    }

    private func run(_ sync: FolderSync, manual: Bool = false, line: UInt = #line) async throws {
        await sync.update(manual: manual) {}
        XCTAssertNil(sync.message, line: line)
        XCTAssertNotNil(sync.lastCheck, line: line)
    }

    func testRetryAfterPublishingOnlyTheFolderIdentity() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        sync.active = true
        await sync.select(dir)
        let request = try XCTUnwrap(sync.pairing)
        let key = try XCTUnwrap(request.creating)
        _ = try await FolderVault.connect(request.choice, cipher: key)
        let identity = dir.appending(path: "Cijian.sync")
        let marker = try Data(contentsOf: identity)
        sync.active = false
        sync.active = true
        do {
            _ = try await FolderVault.connect(request.choice, cipher: SyncCipher(folderID: key.folderID))
            XCTFail("目录相同但密钥不同")
        } catch FolderFailure.invalidSecret {}
        try await sync.confirm(request, input: key.groups[request.challenge])
        XCTAssertTrue(sync.enabled)
        XCTAssertEqual(try Data(contentsOf: identity), marker)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["Cijian.sync"])
    }

    func testRestoreHoldsFolderChangesAndAlwaysReleasesTheGate() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        _ = try await create(dir, using: sync)
        try await Sample.write(store, [Sample.note("尚未发出")])
        do {
            try await sync.whileRestoring {
                await sync.update(manual: true) { XCTFail() }
                await sync.select(dir)
                await sync.stop()
                XCTAssertNil(sync.lastCheck)
                XCTAssertNil(sync.pairing)
                XCTAssertTrue(sync.enabled)
                do { try await sync.whileRestoring { XCTFail() } } catch JournalFailure.busy {}
                throw CancellationError()
            }
        } catch is CancellationError {}
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["Cijian.sync"])
        try await run(sync, manual: true)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("page-") })
    }

    func testPairingReopenMergeAndStopWithoutChangingTheOriginals() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "手机"))
        let b = try JournalStore(folder: root.appending(path: "另一端"), access: VaultSession(.init(size: .bits256)))
        let keys = MemorySecrets()
        let first = FolderSync(store: a, keys: keys)
        let second = FolderSync(store: b, keys: MemorySecrets())
        let files = [MediaFile(name: "私密照片.jpg"), MediaFile(name: "原声.m4a"), MediaFile(name: "随手画.png")]
        let bytes = Data(repeating: 0x53, count: FileFrames.chunk + 7)
        var note = Sample.note("一段只留在本机的文字")
        for (file, kind) in zip(files, [DiaryBlock.Kind.photo, .audio, .drawing]) {
            try a.media.save(bytes, as: file)
            note.blocks.append(DiaryBlock(kind: kind, text: "手写图注", assets: [file]))
        }
        let source = try await Sample.write(a, [note])
        let other = Sample.note("同一天的另一笔", at: Sample.midday - 10)
        try await Sample.write(b, [other])

        first.active = true
        await first.select(dir)
        let discarded = try XCTUnwrap(first.pairing, first.message ?? "")
        do { try await first.confirm(discarded, input: "BAD"); XCTFail() } catch LockIssue.wrongGroup {}
        first.cancelPairing()
        do { try await first.confirm(discarded, input: "BAD"); XCTFail() } catch is CancellationError {}
        XCTAssertFalse(first.enabled)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        let secret = try await create(dir, using: first)
        let link = try XCTUnwrap(first.link)
        try await run(first)
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.filter { $0.hasPrefix("media-") }.count, 3)
        XCTAssertEqual(names.filter { $0.hasPrefix("page-") }.count, 1)
        for name in names {
            XCTAssertFalse(name.contains(source.day.description))
            let raw = try Data(contentsOf: dir.appending(path: name))
            for text in ["手写图注", "私密照片", "一段只留在本机的文字", secret.groups.joined()] {
                XCTAssertNil(raw.range(of: Data(text.utf8)))
            }
            XCTAssertNil(raw.range(of: link.bookmark))
            XCTAssertNil(raw.range(of: bytes.prefix(512)))
        }

        second.active = true
        await second.select(dir)
        let request = try XCTUnwrap(second.pairing, second.message ?? "")
        do { try await second.confirm(request, input: String(repeating: "F", count: 64)); XCTFail() }
        catch FolderFailure.invalidSecret {}
        XCTAssertFalse(second.enabled)
        let retained = try await b.entry(source.day)
        XCTAssertEqual(retained?.passages, [other])
        try await second.confirm(request, input: secret.groups.joined(separator: "-"))
        try await run(second)
        let merged = try await b.entry(source.day)
        XCTAssertEqual(merged?.passages, [other, note])
        for file in files { XCTAssertEqual(try b.media.load(file), bytes) }
        let hits = try await b.matches("手写图注")
        XCTAssertEqual(hits.map(\.id), [source.day])

        first.active = false
        let reopened = try JournalStore(folder: root.appending(path: "手机"))
        let again = FolderSync(store: reopened, keys: keys)
        again.active = true
        again.limited = true
        await again.update(manual: false) { XCTFail() }
        XCTAssertEqual(again.link, link)
        XCTAssertNil(again.lastCheck)
        try await run(again, manual: true)
        let back = try await reopened.entry(source.day)
        XCTAssertEqual(merged, back)
        again.limited = false
        try await run(second)
        let settled = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        try await run(again)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), settled)

        await again.stop()
        XCTAssertFalse(again.enabled)
        let stopped = try await reopened.agreement()
        XCTAssertNil(stopped?.link)
        let later = Sample.midday + 86_400
        try await Sample.write(reopened, [Sample.note("关闭后只在本机", at: later)], at: later)
        await again.update(manual: true) { XCTFail() }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), settled)
        for file in files { XCTAssertEqual(try reopened.media.load(file), bytes) }
        await again.select(dir)
        let known = try XCTUnwrap(again.pairing)
        XCTAssertTrue(known.returning)
        try await again.confirm(known, input: "")
        try await run(again)
        try await run(second)
        let days = try await b.days()
        XCTAssertEqual(days.count, 2)
    }

    func testCaptionEditRepairsMissingOriginalAndLatePageCannotUndoIt() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "writer"))
        let reader = try JournalStore(folder: root.appending(path: "reader"))
        let first = FolderSync(store: writer, keys: MemorySecrets())
        let second = FolderSync(store: reader, keys: MemorySecrets())
        let secret = try await create(dir, using: first)
        let photo = MediaFile(name: "试拍.jpg")
        let original = Data([0x91, 0x13, 0x47])
        try writer.media.save(original, as: photo)
        var note = Sample.note("重逢")
        note.blocks.append(DiaryBlock(kind: .photo, text: "原图注", assets: [photo]))
        try await Sample.write(writer, [note])
        try await run(first)
        let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let older = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("page-") })
        let media = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("media-") })
        try fm.removeItem(at: media)
        note.blocks[1].text = "新图注"
        note.modifiedAt = Sample.midday + 1
        let latest = try await Sample.write(writer, [note], at: Sample.midday + 1)
        try await run(first)
        XCTAssertTrue(fm.fileExists(atPath: media.path))
        let inTransit = root.appending(path: "延迟的批次")
        try fm.moveItem(at: older, to: inTransit)
        try await join(dir, using: second, secret: secret)
        try await run(second)
        XCTAssertEqual(try reader.media.load(photo), original)
        try fm.moveItem(at: inTransit, to: older)
        await second.update(manual: false) { XCTFail("同一来源的较早版本不能覆盖新内容") }
        XCTAssertNil(second.message)
        let arrived = try await reader.entry(latest.day)
        XCTAssertEqual(arrived, latest)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 4)
    }

    func testNewPageDetectedWhileOpenAndPresenterReleasedOnPause() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "writer"))
        let reader = try JournalStore(folder: root.appending(path: "reader"))
        let first = FolderSync(store: writer, keys: MemorySecrets())
        let second = FolderSync(store: reader, keys: MemorySecrets())
        let secret = try await create(dir, using: first)
        try await join(dir, using: second, secret: secret)
        try await run(second)
        let link = try XCTUnwrap(second.link)
        let observer = Task {
            try await FolderAccess.observe(link) {
                await second.update(manual: false) {}
            }
        }
        defer { observer.cancel() }
        func listening() -> Bool {
            NSFileCoordinator.filePresenters.contains { $0.presentedItemURL?.lastPathComponent == dir.lastPathComponent
                && $0.presentedItemURL?.deletingLastPathComponent().lastPathComponent == root.lastPathComponent }
        }
        let deadline = ContinuousClock.now + .seconds(6)
        while !listening() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(listening())
        let source = try await Sample.write(writer, [Sample.note("隔岸来信")])
        try await run(first)
        while try await reader.days().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        let received = try await reader.entry(source.day)
        XCTAssertEqual(received, source)
        second.active = false
        observer.cancel()
        do { try await observer.value } catch is CancellationError {}
        XCTAssertFalse(listening())
    }

    func testMissingOrReplacedFolderNeverReceivesEntriesAndFailedSetupDoesNotEnroll() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let sync = FolderSync(store: a, keys: MemorySecrets())
        let peer = FolderSync(store: b, keys: MemorySecrets())
        let occupied = try makeFolder(root, name: "其他资料")
        let doc = occupied.appending(path: "别的文件")
        try Data([1, 2, 3]).write(to: doc)
        sync.active = true
        await sync.select(occupied)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(sync.message, FolderFailure.occupied.localizedDescription)
        XCTAssertEqual(try Data(contentsOf: doc), Data([1, 2, 3]))
        let alias = try makeFolder(root, name: "链接目录")
        try fm.createSymbolicLink(at: alias.appending(path: "Cijian.sync"), withDestinationURL: doc)
        await sync.select(alias)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(try Data(contentsOf: doc), Data([1, 2, 3]))

        let dir = try makeFolder(root)
        let entry = try await Sample.write(a, [Sample.note("只给指定的目录")])
        await sync.select(dir)
        let pending = try XCTUnwrap(sync.pairing)
        let fresh = try XCTUnwrap(pending.creating)
        _ = try await create(dir, using: peer)
        do { try await sync.confirm(pending, input: fresh.groups[pending.challenge]); XCTFail() }
        catch FolderFailure.occupied {}
        XCTAssertFalse(sync.enabled)
        sync.cancelPairing()

        let own = try makeFolder(root, name: "专用")
        _ = try await create(own, using: sync)
        let identity = own.appending(path: "Cijian.sync")
        let saved = try Data(contentsOf: identity)
        try fm.removeItem(at: identity)
        await sync.update(manual: true) { XCTFail() }
        XCTAssertNotNil(sync.message)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: own.path).isEmpty)
        await sync.select(own)
        XCTAssertNil(sync.pairing)
        let replacement = try Data(contentsOf: dir.appending(path: "Cijian.sync"))
        try replacement.write(to: identity)
        await sync.update(manual: true) { XCTFail() }
        XCTAssertEqual(sync.message, FolderFailure.changedFolder.localizedDescription)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: own.path), ["Cijian.sync"])
        let local = try await a.entry(entry.day)
        XCTAssertEqual(local, entry)
        try saved.write(to: identity)
        try await run(sync)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: own.path).count, 2)
    }

    func testInterruptedMediaAndDamagedPageKeepExistingLibraryIntact() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let first = FolderSync(store: a, keys: MemorySecrets())
        let keys = MemorySecrets()
        let second = FolderSync(store: b, keys: keys)
        let secret = try await create(dir, using: first)
        try await join(dir, using: second, secret: secret)
        let file = MediaFile(name: "声音.m4a")
        let sound = Data(repeating: 7, count: 1024)
        try a.media.save(sound, as: file)
        var note = Sample.note("迟到的录音")
        note.blocks.append(DiaryBlock(kind: .audio, assets: [file]))
        let original = try await Sample.write(b, [Sample.note("未同步原文", at: Sample.midday - 1)])
        try await Sample.write(a, [note])
        try await run(first)
        let contents = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let page = try XCTUnwrap(contents.first { $0.lastPathComponent.hasPrefix("page-") })
        let media = try XCTUnwrap(contents.first { $0.lastPathComponent.hasPrefix("media-") })
        let good = try Data(contentsOf: page)
        try Data([0, 1, 2]).write(to: page)
        await second.update(manual: false) { XCTFail() }
        XCTAssertEqual(second.message, FolderFailure.invalidObject.localizedDescription)
        try good.write(to: page)
        let outside = root.appending(path: "还没到达")
        try fm.moveItem(at: media, to: outside)
        await second.update(manual: true) { XCTFail() }
        XCTAssertNotNil(second.message)
        let stillLocal = try await b.entry(original.day)
        XCTAssertEqual(stillLocal, original)
        let ciphertext = try Data(contentsOf: outside)
        var damaged = ciphertext
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: media)
        await second.update(manual: true) { XCTFail() }
        XCTAssertNotNil(second.message)
        XCTAssertTrue(try b.media.isMissing(file.fileName))
        try ciphertext.write(to: media)
        let resumed = FolderSync(store: try JournalStore(folder: root.appending(path: "b")), keys: keys)
        resumed.active = true
        try await run(resumed)
        let final = try await b.entry(original.day)
        XCTAssertEqual(final?.passages.count, 2)
        XCTAssertEqual(try b.media.load(file), sound)
        try fm.removeItem(at: page)
        await resumed.update(manual: true) { XCTFail() }
        XCTAssertEqual(resumed.message, FolderFailure.waiting.localizedDescription)
        let after = try await b.entry(original.day)
        XCTAssertEqual(after, final)
    }
}
