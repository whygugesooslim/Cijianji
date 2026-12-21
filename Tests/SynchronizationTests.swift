import CloudKit
import CryptoKit
import XCTest
@testable import Diary

private actor MemorySecrets: CloudSecrets {
    private var keys = [String: CloudCipher]()
    func load(_ account: String) -> CloudCipher? { keys[account] }
    func save(_ cipher: CloudCipher) { keys[cipher.account] = cipher }
}

private actor MemoryCloud: JournalCloud {
    nonisolated let cipher = CloudCipher(account: "A")
    private var id = "A"
    private var entries = [String]()
    private var old = [String]()
    private var objects = [String: CloudPayload]()
    private var originals = [String: CloudPayload]()
    private var pageSize: Int
    private var failOne = false
    private var interruptVerification = false
    private var expire = false
    private var pauseAt: Int?
    private(set) var puts = 0
    private(set) var fetches = 0
    private(set) var saves = [Int]()
    private(set) var mediaFetchSizes = [Int]()
    private(set) var offsets = [Int]()

    private var registered: CloudCipher?
    private var beforeID: (@Sendable () async -> Void)?
    private var afterSave: (@Sendable () async -> Void)?
    private(set) var probes = [Int]()
    init(pageSize: Int = 32, enrolled: Bool = true) {
        self.pageSize = pageSize
        registered = enrolled ? cipher : nil
    }

    func available() -> Bool { true }
    func invalidate() {}
    func onIdentity(_ body: @escaping @Sendable () async -> Void) { beforeID = body }
    func accountID() async -> String {
        let answer = id
        let action = beforeID
        beforeID = nil
        await action?()
        return answer
    }
    func switchAccount(_ account: String = "B") { id = account }
    func reset() { registered = nil }
    func verifier() throws -> Data? { try registered?.verifier() }
    func enroll(_ cipher: CloudCipher) throws {
        guard registered == nil else { throw CloudVault.Failure.exists }
        registered = cipher
    }
    func removeMedia(_ file: MediaFile) { objects["media-" + file.id.uuidString] = nil }
    func missingMedia(_ ids: [String]) -> Set<String> {
        probes.append(ids.count)
        return Set(ids.filter { objects[$0] == nil })
    }
    func expireNextToken() { expire = true }
    func failFirstItem() { failOne = true }
    func failNextEntryReadback() { interruptVerification = true }
    func interrupt(after count: Int) { pauseAt = count }
    func changes(since token: Data?, legacy: Bool) throws -> CloudBatch {
        let offset = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let list = legacy ? old : entries
        if !legacy {
            offsets.append(offset)
            if expire, token != nil { expire = false; throw CloudVault.Failure.expiredToken }
            if offset == pauseAt { pauseAt = nil; throw CloudVault.Failure.unavailable }
        }
        let stop = min(offset + pageSize, list.count)
        var changes = [String: CloudPayload]()
        for key in list[offset..<stop] { changes[key] = legacy ? originals[key] : objects[key] }
        return CloudBatch(records: changes, token: list.isEmpty ? nil : Data(String(stop).utf8), more: stop < list.count)
    }

    func seed(_ entry: JournalEntry, id: String, legacy: Bool = false, proofs: [String: AttachmentProof] = [:]) throws {
        if legacy {
            originals[id] = .inline(try JSONEncoder().encode(entry))
            old.append(id)
        } else {
            let data = try JSONEncoder().encode(CloudSnapshot(entry: entry, proofs: proofs))
            objects[id] = .inline(try cipher.seal(data, id: id))
            entries.append(id)
        }
    }

    func seedMedia(_ file: MediaFile, payload: CloudPayload, legacy: Bool = false) {
        if legacy { originals["media-" + file.id.uuidString] = payload }
        else { objects["media-" + file.id.uuidString] = payload }
    }

    func onNextSave(_ body: @escaping @Sendable () async -> Void) { afterSave = body }
    func save(_ batch: [String: CloudPayload]) async -> CloudResults<Void> {
        saves.append(batch.count)
        var results = CloudResults<Void>()
        for (id, value) in batch {
            if failOne {
                failOne = false
                results[id] = .failure(CloudVault.Failure.unavailable)
                continue
            }
            if id.hasPrefix("media-"), objects[id] != nil {
                results[id] = .failure(CloudVault.Failure.exists)
                continue
            }
            puts += 1
            objects[id] = value
            if id.hasPrefix("entry-") { entries.append(id) }
            results[id] = .success(())
        }
        let action = afterSave
        afterSave = nil
        await action?()
        return results
    }

    func fetch(_ ids: [String], legacy: Bool) -> CloudResults<CloudPayload> {
        fetches += 1
        if ids.first?.hasPrefix("media-") == true { mediaFetchSizes.append(ids.count) }
        var results = CloudResults<CloudPayload>()
        for id in ids {
            if interruptVerification && !legacy && id.hasPrefix("entry-") {
                interruptVerification = false
                results[id] = .failure(CloudVault.Failure.unavailable)
            } else if let payload = legacy ? originals[id] : objects[id] { results[id] = .success(payload) }
            else { results[id] = .failure(JournalFailure.unavailableMedia) }
        }
        return results
    }
}

private extension JournalStore {
    func synchronize(with cloud: MemoryCloud) async throws {
        try await synchronize(with: cloud, cipher: cloud.cipher)
    }
}

@MainActor
final class SynchronizationTests: XCTestCase {
    func testPairingRecoveryResetAndAccountChangeDuringConfirmation() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = MemoryCloud(enrolled: false)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let first = CloudSync(store: a, remote: cloud, keys: MemorySecrets())
        let second = CloudSync(store: b, remote: cloud, keys: MemorySecrets())
        first.active = true
        second.active = true
        await first.update(manual: false) {}
        XCTAssertEqual(first.invitation?.id, "A")
        await first.choose(true, for: "A")
        let request = try XCTUnwrap(first.pairing)
        let key = try XCTUnwrap(request.creating)
        do { try await first.confirm(request, input: "INVALID"); XCTFail() } catch LockIssue.wrongGroup {}
        XCTAssertFalse(first.enabled)
        try await first.confirm(request, input: key.groups[request.challenge])
        XCTAssertTrue(first.enabled)
        XCTAssertNil(first.pairing)
        await second.update(manual: false) {}
        await second.choose(true, for: "A")
        let join = try XCTUnwrap(second.pairing)
        XCTAssertNil(join.creating)
        do { try await second.confirm(join, input: CloudCipher(account: "A").groups.joined()); XCTFail() }
        catch CloudVault.Failure.invalidSecret {}
        XCTAssertFalse(second.enabled)
        try await second.confirm(join, input: key.groups.joined(separator: " "))
        XCTAssertTrue(second.enabled)
        await second.update(manual: true) {}
        XCTAssertTrue(second.enabled)

        let lost = CloudSync(store: b, remote: cloud, keys: MemorySecrets())
        lost.active = true
        await lost.update(manual: false) {}
        XCTAssertFalse(lost.enabled)
        await lost.choose(true, for: "A")
        let pending = try XCTUnwrap(lost.pairing)
        await cloud.onIdentity {
            await cloud.switchAccount()
            await lost.accountChanged()
            await lost.update(manual: false) {}
        }
        do { try await lost.confirm(pending, input: key.groups.joined()); XCTFail() }
        catch CloudVault.Failure.changedAccount {}
        XCTAssertEqual(lost.invitation?.id, "B")
        XCTAssertEqual(lost.invitation?.changed, true)
        XCTAssertFalse(lost.running)
        XCTAssertNil(lost.pairing)
        XCTAssertFalse(lost.enabled)

        await cloud.switchAccount("A")
        await cloud.reset()
        await first.update(manual: true) {}
        XCTAssertFalse(first.enabled)
        await first.choose(true, for: "A")
        XCTAssertNil(first.pairing)
        XCTAssertEqual(first.message, CloudVault.Failure.resetKeys.localizedDescription)
        await cloud.switchAccount()
        await first.accountChanged()
        await first.update(manual: false) {}
        XCTAssertEqual(first.invitation?.id, "B")
        XCTAssertEqual(first.invitation?.changed, true)
        let before = try await a.agreement()
        XCTAssertEqual(before?.account, "A")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await a.chooseSync(enabled: true, account: "B")
        }
        do { try await cancelled.value; XCTFail() } catch is CancellationError {}
        let after = try await a.agreement()
        XCTAssertEqual(before, after)
    }

    func testRecoveryKeyBindsAccountRecordAndInlineBoundary() throws {
        let cipher = CloudCipher(account: "A")
        let code = cipher.groups.joined(separator: "-").lowercased()
        let joined = try CloudCipher(account: "A", recovery: code)
        let foreign = try CloudCipher(account: "B", recovery: code)
        let verifier = try cipher.verifier()
        XCTAssertNoThrow(try joined.confirm(verifier))
        XCTAssertThrowsError(try foreign.confirm(verifier))
        XCTAssertThrowsError(try CloudCipher(account: "A").confirm(verifier))
        XCTAssertThrowsError(try CloudCipher(account: "A", recovery: "123456"))
        let id = "entry-" + String(repeating: "7", count: 64)
        let name = CKRecord.ID(recordName: id)
        for delta in [-1, 0, 1] {
            var entry = JournalEntry(day: Day(Sample.midday), passages: [Sample.note("绝不会传到服务器的原文")])
            entry.removals[UUID()] = Sample.midday
            let overhead = try JSONEncoder().encode(CloudSnapshot(entry: entry, proofs: [:])).count
            entry.passages[0].blocks[0].text += String(repeating: "x", count: CloudPayload.inlineLimit + delta - overhead)
            let snapshot = CloudSnapshot(entry: entry, proofs: [:])
            let payload = try cipher.snapshot(snapshot, id: id)
            let record = CloudVault.record(payload, key: name)
            XCTAssertEqual(record["file"] != nil, delta > 0)
            let bytes = try CloudVault.payload(record).body()
            XCTAssertNil(bytes.range(of: Data("绝不会传到服务器的原文".utf8)))
            XCTAssertThrowsError(try cipher.open(bytes, id: id + "b"))
            XCTAssertThrowsError(try foreign.open(bytes, id: id))
            var corrupt = bytes
            corrupt[corrupt.count - 1] ^= 1
            XCTAssertThrowsError(try joined.open(corrupt, id: id))
            let read = try JSONDecoder().decode(CloudSnapshot.self, from: joined.open(bytes, id: id))
            XCTAssertEqual(read, snapshot)
        }
    }

    func testCloudAssetsStreamBetweenDifferentLocalKeysAndRejectDamage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = MediaVault(directory: root.appending(path: "a"), session: VaultSession(.init(size: .bits256)))
        let b = MediaVault(directory: root.appending(path: "b"), session: VaultSession(.init(size: .bits256)))
        let cipher = CloudCipher(account: "A")
        let file = MediaFile(name: "录音.m4a")
        let bytes = Data(repeating: 0x59, count: 3 * FileFrames.chunk + 71)
        try a.save(bytes, as: file)
        let (payload, proof) = try await cipher.encrypt(file, from: a)
        guard case let .asset(asset) = payload else { return XCTFail("附件必须是密文文件") }
        let stored = try Data(contentsOf: asset.url)
        XCTAssertEqual(stored.count, bytes.count + FileFrames.headerLength + 4 * FileFrames.overhead)
        XCTAssertNil(stored.range(of: bytes.prefix(512)))
        let other = MediaFile(name: file.name)
        do {
            try await cipher.receive(payload, file: other, proof: proof, legacy: false, into: b)
            XCTFail("记录身份不一致")
        } catch {}
        let wrong = AttachmentProof(fileName: file.fileName, size: proof.size, digest: Data(repeating: 0, count: 32))
        do {
            try await cipher.receive(payload, file: file, proof: wrong, legacy: false, into: b)
            XCTFail("最终摘要不一致")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.url(for: file).path))
        var corrupt = stored
        corrupt[corrupt.count - 2] ^= 1
        try corrupt.write(to: asset.url)
        do {
            try await cipher.receive(payload, file: file, proof: proof, legacy: false, into: b)
            XCTFail("末块损坏")
        } catch {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: b.directory.path).isEmpty)
        try stored.write(to: asset.url)
        try await cipher.receive(payload, file: file, proof: proof, legacy: false, into: b)
        XCTAssertEqual(try b.load(file), bytes)
        XCTAssertNotEqual(try Data(contentsOf: b.url(for: file)), stored)
    }

    func testCiphertextBatchBudgetsAndConstrainedTransfers() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let half = 4 << 20
        let overhead = Int(try FileFrames.encryptedSize(UInt64(half))) - half
        XCTAssertThrowsError(try FileFrames.encryptedSize(UInt64.max))
        for constrained in [false, true] {
            let base = root.appending(path: constrained ? "limited" : "regular")
            let cloud = MemoryCloud()
            let a = try JournalStore(folder: base.appending(path: "a"))
            let b = try JournalStore(folder: base.appending(path: "b"), access: VaultSession(.init(size: .bits256)))
            let sizes = constrained ? [256, 512] : [half, half, half, half - 2 * overhead, 1, 2]
            let files = sizes.map { _ in MediaFile(name: "原件.jpg") }.sorted { $0.id.uuidString < $1.id.uuidString }
            for (item, size) in zip(files, sizes) {
                try a.media.save(Data(repeating: 71, count: size), as: item)
            }
            var note = Sample.note(String(repeating: "a", count: 1 << 20))
            note.blocks.append(DiaryBlock(kind: .photo, assets: files))
            try await Sample.write(a, [note])
            let next = Sample.midday + 86_400
            try await Sample.write(a, [Sample.note(String(repeating: "b", count: 1 << 20), at: next)], at: next)
            for store in [a, b] { try await store.chooseSync(enabled: true, account: "A") }
            try await a.synchronize(with: cloud, cipher: cloud.cipher, constrained: constrained)
            let saved = await cloud.saves
            // Two 4 MiB originals are over budget once framed. The next
            // pair fits exactly. Two 1 MiB text bodies must travel separately.
            let groups = constrained || DiaryImages.powerLimited ? Array(repeating: 1, count: files.count) : [1, 1, 2, 2]
            XCTAssertEqual(saved, groups + [1, 1])
            try await b.synchronize(with: cloud, cipher: cloud.cipher, constrained: constrained)
            let fetched = await cloud.mediaFetchSizes
            XCTAssertEqual(fetched, groups)
            for (item, size) in zip(files, sizes) {
                XCTAssertEqual(try b.media.load(item), Data(repeating: 71, count: size))
            }
        }
    }

    func testPartialBatchResumesAndCursorExpiryDoesNotDuplicateEntries() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = MemoryCloud(pageSize: 7)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        for index in 0..<43 {
            let stamp = Sample.midday - Double(index * 86_400)
            try await Sample.write(a, [Sample.note("样本 \(index)", at: stamp)], at: stamp)
        }
        for store in [a, b] { try await store.chooseSync(enabled: true, account: "A") }
        await cloud.failFirstItem()
        do { try await a.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.unavailable {}
        let first = await cloud.saves
        XCTAssertEqual(first, [32])
        try await a.synchronize(with: cloud)
        let saved = await cloud.saves
        XCTAssertEqual(saved, [32, 12])
        let count = await cloud.puts
        XCTAssertEqual(count, 43)
        let initial = try await b.agreement()
        await cloud.interrupt(after: 7)
        do { try await b.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.unavailable {}
        let partial = try await b.agreement()
        XCTAssertEqual(initial, partial)
        let old = try await b.days()
        XCTAssertTrue(old.isEmpty)
        let reopened = try JournalStore(folder: root.appending(path: "b"))
        async let download: Void = reopened.synchronize(with: cloud)
        // A foreground read sees the prior library or the whole committed
        // batch. It must not cause another fetch of a validated page.
        for _ in 0..<32 {
            if try await reopened.entryForReading(Day(Sample.midday, zone: .gmt)) != nil {
                let visible = try await reopened.days()
                XCTAssertEqual(visible.count, 43)
                break
            }
            await Task.yield()
        }
        try await download
        let offsets = await cloud.offsets
        XCTAssertEqual(Array(offsets.suffix(8).prefix(3)), [0, 7, 7])
        await cloud.expireNextToken()
        try await reopened.synchronize(with: cloud)
        let days = try await reopened.days()
        XCTAssertEqual(days.count, 43)
        for day in days {
            let entry = try await reopened.entry(day)
            XCTAssertEqual(entry?.passages.count, 1)
        }
        let after = await cloud.puts
        XCTAssertEqual(after, count)
    }

    func testWritingDuringUploadResumesWithNewestRevision() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try JournalStore(folder: root.appending(path: "a"))
        let peer = try JournalStore(folder: root.appending(path: "b"))
        let cloud = MemoryCloud()
        let keys = MemorySecrets()
        await keys.save(cloud.cipher)
        for store in [local, peer] { try await store.chooseSync(enabled: true, account: "A") }
        let sync = CloudSync(store: local, remote: cloud, keys: keys)
        sync.active = true
        var note = Sample.note("首稿")
        let day = try await Sample.write(local, [note]).day
        note.blocks[0].text = "回来又写了一句"
        note.modifiedAt = Sample.midday + 2
        let latest = note
        // The server accepted the old revision, but its reply is still in flight.
        await cloud.onNextSave {
            await Task { @MainActor in
                sync.interrupt()
                do { try await Sample.write(local, [latest], at: Sample.midday + 2) }
                catch { XCTFail(String(describing: error)) }
                await sync.update(manual: false) {}
            }.value
        }
        await sync.update(manual: false) {}
        XCTAssertFalse(sync.running)
        let writes = await cloud.puts
        XCTAssertEqual(writes, 2)
        try await peer.synchronize(with: cloud)
        await sync.update(manual: false) {}
        for store in [local, peer] {
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [latest])
            XCTAssertEqual(result?.late, [])
        }
        let settled = await cloud.puts
        XCTAssertEqual(settled, writes)
    }

    func testMergedPageRefreshesBeforeAnOutgoingFailureAndOnlyOnce() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let cloud = MemoryCloud()
        let old = Sample.note("本机原文")
        let other = Sample.note("异机先写", at: Sample.midday - 3)
        let entry = try await Sample.write(store, [old], at: Sample.midday + 10, mode: .seal)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        try await book.read(entry.day)
        XCTAssertEqual(book.visible, [old])
        try await store.chooseSync(enabled: true, account: "A")
        try await cloud.seed(JournalEntry(day: entry.day, passages: [other]), id: "entry-other")
        await cloud.failFirstItem()
        do {
            try await store.synchronize(with: cloud, cipher: cloud.cipher) {
                do { try await book.refresh() }
                catch { XCTFail(String(describing: error)) }
            }
            XCTFail("应模拟上传失败")
        } catch CloudVault.Failure.unavailable {}
        XCTAssertEqual(book.visible, [other, old])
        try await store.synchronize(with: cloud, cipher: cloud.cipher) {
            XCTFail("只续传上传失败的记录时不应重建阅读页")
        }
        XCTAssertEqual(book.visible, [other, old])
    }

    func testLegacyReadbackAndOrphanGraceRespectEachSnapshot() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = MemoryCloud()
        let store = try JournalStore(folder: root)
        let file = MediaFile(name: "图.png")
        let raw = Data(repeating: 5, count: 3000)
        let asset = try CloudAsset()
        try raw.write(to: asset.url)
        var note = Sample.note("旧稿")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let entry = JournalEntry(day: Day(Sample.midday, zone: .gmt), passages: [note])
        try await cloud.seed(entry, id: "entry-original", legacy: true)
        await cloud.seedMedia(file, payload: .asset(asset), legacy: true)
        try await store.chooseSync(enabled: true, account: "A")
        await cloud.failNextEntryReadback()
        do { try await store.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.unavailable {}
        let pending = try await store.agreement()
        XCTAssertNil(pending?.legacyCursor)
        XCTAssertNotNil(pending?.pendingLegacyCursor)
        XCTAssertEqual(pending?.verifyingLegacy, true)
        try await store.synchronize(with: cloud)
        let completed = try await store.agreement()
        XCTAssertEqual(completed?.legacyCursor, pending?.pendingLegacyCursor)
        XCTAssertNil(completed?.pendingLegacyCursor)
        let checks = await cloud.fetches
        XCTAssertEqual(checks, 4) // read V1 media, verify V2 media once, verify the snapshot twice
        XCTAssertEqual(try store.media.load(file), raw)
        let ticket = try await store.begin(entry.day, at: Sample.midday, zone: .gmt)
        try await store.remove(ticket, at: Sample.midday + 30, zone: .gmt)
        try await store.synchronize(with: cloud)
        let db = try JournalDatabase(folder: root)
        let later = Sample.midday + 40 * 86_400
        XCTAssertTrue(try db.orphanCandidates(at: later).isEmpty) // the V1 device still refers to it
        try db.track(JournalEntry(day: entry.day), owner: "v1-entry-original")
        XCTAssertTrue(try db.orphanCandidates(at: later).isEmpty)
        XCTAssertTrue(try db.orphanCandidates(at: later + 29 * 86_400).isEmpty)
        XCTAssertEqual(try db.orphanCandidates(at: later + 31 * 86_400), [file.id])
        try db.setMetadata("sync.staged", CloudStaging(cursor: nil, legacy: nil))
        XCTAssertTrue(try db.orphanCandidates(at: later + 32 * 86_400).isEmpty)
        try db.clearStage()
        try db.put(entry, dirty: false)
        XCTAssertTrue(try db.orphanCandidates(at: later + 32 * 86_400).isEmpty)
        try db.put(JournalEntry(day: entry.day), dirty: false)
        XCTAssertTrue(try db.orphanCandidates(at: later + 33 * 86_400).isEmpty)
        XCTAssertTrue(try db.orphanCandidates(at: later + 62 * 86_400).isEmpty)
        XCTAssertEqual(try db.orphanCandidates(at: later + 63 * 86_400), [file.id])
        try db.track(entry, owner: "another-device")
        XCTAssertTrue(try db.orphanCandidates(at: later + 64 * 86_400).isEmpty)
        XCTAssertEqual(try store.media.load(file), raw)
    }

    func testBatchRetriesOnlyRateLimitedItem() async throws {
        actor Attempts {
            var requests = [[String]]()
            func run(_ ids: [String]) -> CloudResults<Int> {
                requests.append(ids)
                if requests.count == 1 {
                    let rate = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 0.0])
                    return ["a": .success(1), "b": .failure(rate), "c": .failure(CKError(.permissionFailure))]
                }
                return ["b": .success(2)]
            }
        }
        let service = CloudVault(containerID: nil)
        let mock = Attempts()
        let result = try await service.batch(["a", "b", "c"]) { @Sendable ids in await mock.run(ids) }
        let history = await mock.requests
        XCTAssertEqual(history, [["a", "b", "c"], ["b"]])
        XCTAssertEqual(try result["a"]?.get(), 1)
        XCTAssertEqual(try result["b"]?.get(), 2)
        XCTAssertThrowsError(try result["c"]?.get())
        XCTAssertEqual(CloudVault.delay(for: CKError(.serviceUnavailable), attempt: 2), 4)
        XCTAssertEqual(CloudVault.delay(for: CKError(.networkUnavailable), attempt: 1), 2)
        XCTAssertNil(CloudVault.delay(for: CKError(.networkFailure), attempt: 3))

        let ordinary: CloudResults<Int> = try await service.batch(["zone"]) { @Sendable _ in
            ["zone": .failure(CKError(.zoneNotFound, userInfo: [CKErrorUserDidResetEncryptedDataKey: false]))]
        }
        XCTAssertThrowsError(try ordinary["zone"]?.get()) {
            XCTAssertEqual(($0 as? CKError)?.code, .zoneNotFound)
        }
        do {
            let _: CloudResults<Int> = try await service.batch(["zone"]) { @Sendable _ in
                ["zone": .failure(CKError(.zoneNotFound, userInfo: [CKErrorUserDidResetEncryptedDataKey: true]))]
            }
            XCTFail("重置后的分区不得继续同步")
        } catch CloudVault.Failure.resetKeys {}
    }

    func testSealedTextWinsAcrossOrdersAndRetries() throws {
        let time = Sample.midday
        let day = Day(time, zone: .gmt)
        var original = Sample.note("当日原文", at: time)
        original.modifiedAt = time + 15
        var sealed = JournalEntry(day: day, passages: [original])
        sealed.seal(at: time + 20)

        var old = original
        old.blocks[0].text = "其他设备旧副本"
        old.modifiedAt = time + 19
        let competing = JournalEntry(day: day, passages: [old])
        let deletion = JournalEntry(day: day, removals: [old.id: time + 10])
        XCTAssertEqual(sealed.merging(deletion), sealed)
        XCTAssertEqual(deletion.merging(sealed), sealed)
        let preserved = sealed.merging(competing)
        XCTAssertEqual(preserved.passages, [original])
        XCTAssertEqual(preserved.late, [old])
        XCTAssertEqual(preserved.additionalTitle, "另存的落笔")
        XCTAssertEqual(competing.merging(sealed), preserved)
        XCTAssertEqual(preserved.merging(competing).merging(sealed), preserved)
        XCTAssertNoThrow(try preserved.validate())

        let before = Sample.note("封存前的另一笔", at: time + 4)
        var changed = before
        changed.blocks[0].text = "封存前修改的另一笔"
        changed.modifiedAt = time + 16
        let b = JournalEntry(day: day, passages: [before])
        let c = JournalEntry(day: day, passages: [changed])
        let d = JournalEntry(day: day, removals: [before.id: time + 18])
        let combined = sealed.merging(b).merging(c)
        XCTAssertEqual(combined.passages, [original, changed])
        XCTAssertEqual(sealed.merging(c).merging(b), combined)
        XCTAssertEqual(sealed.merging(b).merging(d), sealed.merging(d).merging(b))
        XCTAssertEqual(combined.merging(combined), combined)
        XCTAssertEqual(combined.merging(b), combined)
        let tombstones = combined.merging(d)
        XCTAssertEqual(tombstones.passages, [original])
        XCTAssertEqual(tombstones.merging(b), tombstones)
    }

    func testAutomaticExpiryCannotEraseAnOfflineMidnightRevision() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = MemoryCloud()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let time = Sample.time("2026-12-13T20:20:00Z")
        let note = Sample.note("旧副本", at: time)
        let source = try await Sample.write(a, [note], at: time)
        for store in [a, b] {
            try await store.chooseSync(enabled: true, account: "A")
            try await store.synchronize(with: cloud)
        }
        let midnight = Sample.time("2026-12-15T00:00:00Z")
        let edit = try await a.begin(source.day, at: midnight - 100, zone: .gmt)
        var revised = note
        revised.blocks[0].text = "跨夜写完的内容"
        revised.modifiedAt = midnight + 580
        try await b.settle(at: midnight, zone: .gmt)
        try await b.synchronize(with: cloud)
        _ = try await a.save([revised], in: edit, revision: 1, mode: .finish, at: midnight + 600, zone: .gmt)
        for store in [a, b, a, b] { try await store.synchronize(with: cloud) }
        for store in [a, b] {
            let result = try await store.entry(source.day)
            XCTAssertEqual(result?.passages, [revised])
            XCTAssertNotNil(result?.sealedAt)
            XCTAssertNil(result?.manualSeal)
            XCTAssertEqual(result?.late, [])
        }
    }

    func testDeliberateRestoreSurvivesDeletionEchoWithoutChangingStamps() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = MemoryCloud()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        var note = Sample.note("留在备份里的那段话")
        let files = [MediaFile(name: "一.png"), MediaFile(name: "二.png")]
        note.blocks.append(DiaryBlock(kind: .photo, assets: files))
        for file in files { try a.media.save(Data(file.fileName.utf8), as: file) }
        let source = try await Sample.write(a, [note])
        let archive = try await a.backup(password: "恢复")
        defer { archive.discard() }
        for store in [a, b] {
            try await store.chooseSync(enabled: true, account: "A")
            try await store.synchronize(with: cloud)
        }
        let ticket = try await a.begin(source.day, at: Sample.midday, zone: .gmt)
        try await a.remove(ticket, at: Sample.midday + 2, zone: .gmt)
        try await a.synchronize(with: cloud)
        try await b.synchronize(with: cloud)
        let missing = try await b.days()
        XCTAssertTrue(missing.isEmpty)
        await cloud.removeMedia(files[0])
        let report = try await a.restore(archive.file, password: "恢复")
        XCTAssertEqual(report.added, 1)
        let writes = await cloud.puts
        await cloud.failFirstItem()
        do { try await a.synchronize(with: cloud); XCTFail("缺件未补齐不能发布正文") }
        catch CloudVault.Failure.unavailable {}
        let interrupted = await cloud.puts
        XCTAssertEqual(writes, interrupted)
        try await a.synchronize(with: cloud)
        let probes = await cloud.probes
        XCTAssertEqual(probes, [2, 2])
        let repaired = await cloud.puts
        XCTAssertEqual(repaired - writes, 2) // one missing original, then its snapshot
        try await b.pruneMedia()
        for store in [b, a, b, a] { try await store.synchronize(with: cloud) }
        for file in files { XCTAssertEqual(try b.media.load(file), Data(file.fileName.utf8)) }
        for store in [a, b] {
            let result = try await store.entry(source.day)
            XCTAssertEqual(result?.passages, [note])
            let repeatReport = try await store.restore(archive.file, password: "恢复")
            XCTAssertEqual(repeatReport.unchanged, 1)
        }
    }

    func testManualSealIsConsideredBeforeLateDeletionInSameBatch() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Sample.note("不应丢失")
        let second = Sample.note("另一台设备封存", at: Sample.midday + 5)
        for order in [0, 1] {
            let store = try JournalStore(folder: root.appending(path: String(order)))
            let base = try await Sample.write(store, [first])
            let cloud = MemoryCloud(pageSize: 1)
            var fixed = JournalEntry(day: base.day, passages: [second])
            fixed.seal(at: Sample.midday + 10)
            let removed = JournalEntry(day: base.day, removals: [first.id: Sample.midday + 20])
            try await store.chooseSync(enabled: true, account: "A")
            let items = order == 0 ? [fixed, removed] : [removed, fixed]
            for (index, item) in items.enumerated() {
                try await cloud.seed(item, id: "entry-\(index)")
            }
            try await store.synchronize(with: cloud)
            let result = try await store.entry(base.day)
            XCTAssertEqual(result?.passages, [first, second])
            XCTAssertEqual(result?.manualSeal, fixed.sealedAt)
        }
    }

    func testTwoOfflineLibrariesMergeAndSeparateLateWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let cloud = MemoryCloud()
        let time = Sample.midday
        let day = Day(time, zone: .gmt)
        let original = Sample.note("原文", at: time)
        var offline = Sample.note("另一个时区", at: time - 12)
        offline.offsetSeconds = 19_800
        let after = Sample.note("另存", at: time + 18)
        try await Sample.write(a, [original], at: time + 12, mode: .seal)
        try await Sample.write(b, [offline, after], at: time + 25)
        try await a.synchronize(with: cloud)
        var count = await cloud.puts
        XCTAssertEqual(count, 0)
        try await a.chooseSync(enabled: true, account: "A")
        try await b.chooseSync(enabled: true, account: "A")
        for store in [a, b, a, b, a] { try await store.synchronize(with: cloud) }
        let first = try await a.entry(day)
        let second = try await b.entry(day)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first?.passages, [offline, original])
        XCTAssertEqual(first?.late, [after])
        XCTAssertEqual(first?.sealedAt, time + 12)
        let hits = try await a.matches("另存")
        XCTAssertEqual(hits.first?.late, true)
        count = await cloud.puts
        for store in [a, b] { try await store.synchronize(with: cloud) }
        let repeated = await cloud.puts
        XCTAssertEqual(count, repeated)
    }

    func testAttachmentAndAccountBoundaries() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let cloud = MemoryCloud()
        let asset = MediaFile(name: "../../image.heic")
        let payload = Data(repeating: 3, count: 84_000)
        try a.media.save(payload, as: asset)
        var photo = Sample.note("图")
        photo.blocks.append(DiaryBlock(kind: .photo, assets: [asset]))
        try await Sample.write(a, [photo])
        try await a.chooseSync(enabled: true, account: "A")
        try await b.chooseSync(enabled: true, account: "A")
        try await a.synchronize(with: cloud)
        let session = try await b.begin(at: Sample.midday, zone: .gmt)
        do { try await b.synchronize(with: cloud); XCTFail() } catch JournalFailure.busy {}
        _ = try await b.save([], in: session, revision: 1, mode: .finish, at: Sample.midday, zone: .gmt)
        try await b.synchronize(with: cloud)
        XCTAssertEqual(try b.media.load(asset), payload)
        try await b.synchronize(with: cloud)
        let fetches = await cloud.fetches
        XCTAssertEqual(fetches, 1)
        let writes = await cloud.puts
        let before = try await a.agreement()
        try a.media.save(Data(repeating: 4, count: payload.count), as: asset)
        do { try await a.synchronize(with: cloud); XCTFail("同名等长的替换件沿用了旧确认") }
        catch JournalFailure.invalid {}
        let interrupted = try await a.agreement()
        XCTAssertEqual(interrupted?.cursor, before?.cursor)
        try a.media.save(payload, as: asset)
        try await a.synchronize(with: cloud)
        let unchanged = await cloud.puts
        XCTAssertEqual(writes, unchanged)

        // The latest day already tracks the original. A new reference on an
        // older day still needs a presence check, even in a multi-page upload.
        photo.blocks[1].text = "改图注"
        photo.modifiedAt = Sample.midday + 5
        try await Sample.write(a, [photo], at: Sample.midday + 5)
        for index in 1...32 {
            let time = Sample.midday - Double(index) * 86_400
            var older = Sample.note("往日 \(index)", at: time)
            if index == 32 { older.blocks.append(DiaryBlock(kind: .photo, assets: [asset])) }
            try await Sample.write(a, [older], at: time, mode: .seal)
        }
        await cloud.removeMedia(asset)
        try await a.synchronize(with: cloud)
        let probes = await cloud.probes
        let restored = await cloud.puts
        XCTAssertEqual(probes, [1])
        XCTAssertEqual(restored, unchanged + 34)
        let fresh = try JournalStore(folder: root.appending(path: "fresh"))
        try await fresh.chooseSync(enabled: true, account: "A")
        try await fresh.synchronize(with: cloud)
        let all = try await fresh.days()
        XCTAssertEqual(all.count, 33)
        XCTAssertEqual(try fresh.media.load(asset), payload)

        await cloud.switchAccount()
        do { try await b.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.changedAccount {}
        let after = await cloud.puts
        XCTAssertEqual(restored, after)
        let retained = try await b.days()
        XCTAssertEqual(retained.count, 1)
    }

    func testOnlyMergedAttachmentsDownloadAndV1CannotReplaceALocalOriginal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let cloud = MemoryCloud(pageSize: 1)
        let file = MediaFile(name: "照片.jpg")
        let day = Day(Sample.midday, zone: .gmt)
        var note = Sample.note("跨页")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let entry = JournalEntry(day: day, passages: [note])
        let deleted = JournalEntry(day: day, removals: [note.id: Sample.midday + 5])
        let proof = AttachmentProof(fileName: file.fileName, size: 1, digest: Data(repeating: 0, count: 32))
        try await cloud.seed(entry, id: "entry-photo", proofs: [file.id.uuidString: proof])
        try await cloud.seed(deleted, id: "entry-removed")
        try await store.chooseSync(enabled: true, account: "A")
        try await store.synchronize(with: cloud)
        let calls = await cloud.fetches
        let visible = try await store.days()
        XCTAssertTrue(visible.isEmpty)
        XCTAssertEqual(calls, 0)

        let importing = try JournalStore(folder: root.appending(path: "import"))
        let old = MemoryCloud()
        let legacy = try CloudAsset()
        try Data([1, 2, 3]).write(to: legacy.url)
        try importing.media.save(Data([9, 8, 7]), as: file)
        try await old.seed(entry, id: "entry-before", legacy: true)
        await old.seedMedia(file, payload: .asset(legacy), legacy: true)
        try await importing.chooseSync(enabled: true, account: "A")
        do { try await importing.synchronize(with: old); XCTFail("冲突附件不能自动覆盖") }
        catch CloudVault.Failure.invalidObject {}
        let cursor = try await importing.agreement()
        XCTAssertNil(cursor?.legacyCursor)
        XCTAssertEqual(try importing.media.load(file), Data([9, 8, 7]))
    }

    func testCorruptOrIncompleteBatchNeverAdvancesCursor() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let cloud = MemoryCloud()
        try await store.chooseSync(enabled: true, account: "A")
        let original = try await store.agreement()
        let missing = MediaFile(name: "sound.m4a")
        var audio = Sample.note("声音")
        audio.blocks.append(DiaryBlock(kind: .audio, assets: [missing]))
        let entry = JournalEntry(day: Day(Sample.midday), passages: [audio])
        let proofs = [missing.id.uuidString: AttachmentProof(fileName: missing.fileName, size: 1, digest: Data(repeating: 1, count: 32))]
        try await cloud.seed(entry, id: "entry-missing", proofs: proofs)
        do { try await store.synchronize(with: cloud); XCTFail() } catch JournalFailure.unavailableMedia {}
        let pending = try await store.agreement()
        XCTAssertEqual(pending, original)
        let absent = try await store.days()
        XCTAssertTrue(absent.isEmpty)
        let invalid = JournalEntry(day: entry.day, passages: [audio, audio])
        try await cloud.seed(invalid, id: "entry-missing", proofs: proofs)
        do { try await store.synchronize(with: cloud); XCTFail() } catch JournalFailure.invalid {}
        let retry = try await store.agreement()
        XCTAssertEqual(retry, original)
    }

    func testPruneMediaSkipsActiveTransfersAndMediaWrites() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let pendingTransfer = MediaFile(name: "下载中.jpg")
        let pendingWrite = MediaFile(name: "导入中.jpg")
        try store.media.save(Data([1, 2, 3]), as: pendingTransfer)
        try store.media.save(Data([4, 5, 6]), as: pendingWrite)

        await store.beginTransfer()
        try await store.pruneMedia()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.media.url(for: pendingTransfer).path))
        await store.endTransfer()

        store.media.beginWriteActivity()
        try await store.pruneMedia()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.media.url(for: pendingWrite).path))
        store.media.endWriteActivity()

        // A failed second page still protects the first page's download
        // across a restart, without keeping unrelated local leftovers.
        let cloud = MemoryCloud(pageSize: 1)
        let (_, proof) = try await cloud.cipher.encrypt(pendingTransfer, from: store.media)
        let part = Passage(beganAt: Sample.midday, blocks: [DiaryBlock(kind: .photo, assets: [pendingTransfer])])
        let entry = JournalEntry(day: Day(Sample.midday), passages: [part])
        try await cloud.seed(entry, id: "entry-a", proofs: [pendingTransfer.id.uuidString: proof])
        try await cloud.seed(JournalEntry(day: Day(Sample.midday + 86_400)), id: "entry-b")
        try await store.chooseSync(enabled: true, account: "A")
        await cloud.interrupt(after: 1)
        do { try await store.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.unavailable {}
        let reopened = try JournalStore(folder: root)
        try await reopened.pruneMedia()
        XCTAssertEqual(try reopened.media.load(pendingTransfer), Data([1, 2, 3]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.media.url(for: pendingWrite).path))
        try await reopened.synchronize(with: cloud)
        try await reopened.pruneMedia()
        XCTAssertEqual(try reopened.media.load(pendingTransfer), Data([1, 2, 3]))
    }
}
