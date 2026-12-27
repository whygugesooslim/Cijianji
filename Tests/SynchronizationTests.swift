import CryptoKit
import XCTest
@testable import Diary

/// Fault injection on the same immutable page boundary as the filesystem transport.
actor MemoryFolder: SyncRepository {
    nonisolated let cipher = SyncCipher(folderID: "A")
    private var id = "A"
    private var batches = [[String: Data]]()
    private var media = [String: SyncAsset]()
    private var failOne = false
    private var delayed = false
    private var missing: Int?
    private var waiting: Int?
    private var pauseAt: Int?
    private var afterSave: (@Sendable () async throws -> Void)?
    private(set) var puts = 0
    private(set) var fetches = 0
    private(set) var saves = [Int]()
    private(set) var mediaFetchSizes = [Int]()
    private(set) var offsets = [Int]()

    func verify(_ key: SyncCipher) throws {
        guard id == key.folderID else { throw FolderFailure.changedFolder }
        try key.confirm(cipher.verifier())
    }
    func replaceFolder() { id = "B" }
    func removeMedia(_ file: MediaFile) { media["media-" + file.id.uuidString] = nil }
    func failFirstItem() { failOne = true }
    func interrupt(after count: Int) { pauseAt = count }
    func delayNewestPageOnce() { delayed = true }
    func setPages(missing: Int? = nil, waiting: Int? = nil) {
        self.missing = missing
        self.waiting = waiting
    }
    private func name(_ index: Int) -> String { String(format: "%08d", index) }
    func inventory() -> SyncInventory {
        defer { delayed = false }
        let visible = batches.indices.dropLast(delayed ? 1 : 0)
        return SyncInventory(pages: Set(visible.filter { $0 != missing }.map(name)), originals: Set(media.keys))
    }

    func readPage(_ id: String) throws -> [String: Data] {
        guard let index = Int(id), batches.indices.contains(index) else { throw FolderFailure.invalidObject }
        offsets.append(index)
        if index == waiting { throw FolderFailure.waiting }
        if index == pauseAt { pauseAt = nil; throw FolderFailure.unavailable }
        return batches[index]
    }

    func seed(_ entry: JournalEntry, id: String, proofs: [String: AttachmentProof] = [:]) throws {
        let item = SyncSnapshot(entry: entry, proofs: proofs, revision: Int64(batches.count + 1))
        batches.append([id: try cipher.seal(JSONEncoder().encode(item), id: id)])
    }

    func seedDamagedPage(containing entry: JournalEntry) throws {
        // Put a malformed authenticated snapshot after a valid one in iteration order.
        var page = ["entry-1": Data(), "entry-2": Data()]
        let keys = Array(page.keys)
        var invalid = entry
        invalid.passages += entry.passages
        for (id, value) in zip(keys, [entry, invalid]) {
            let item = SyncSnapshot(entry: value, proofs: [:], revision: 1)
            page[id] = try cipher.seal(JSONEncoder().encode(item), id: id)
        }
        batches.append(page)
    }

    func onNextSave(_ body: @escaping @Sendable () async throws -> Void) { afterSave = body }

    func writePage(_ records: [String: Data]) async throws -> String {
        saves.append(records.count)
        if failOne { failOne = false; throw FolderFailure.unavailable }
        let id = name(batches.count)
        batches.append(records)
        puts += records.count
        let action = afterSave
        afterSave = nil
        try await action?()
        return id
    }

    func saveMedia(_ files: [String: SyncAsset]) -> SyncResults<Void> {
        saves.append(files.count)
        var results = SyncResults<Void>()
        for (id, value) in files {
            if failOne {
                failOne = false
                results[id] = .failure(FolderFailure.unavailable)
            } else if media[id] != nil {
                results[id] = .failure(FolderFailure.exists)
            } else {
                puts += 1
                media[id] = value
                results[id] = .success(())
            }
        }
        return results
    }

    func fetchMedia(_ ids: [String: UInt64]) -> SyncResults<SyncAsset> {
        fetches += 1
        mediaFetchSizes.append(ids.count)
        var results = SyncResults<SyncAsset>()
        for id in ids.keys {
            if let payload = media[id] { results[id] = .success(payload) }
            else { results[id] = .failure(JournalFailure.unavailableMedia) }
        }
        return results
    }
}

extension JournalStore {
    func enableTestFolder() throws {
        try chooseSync(folderID: "A", link: FolderLink(bookmark: Data([1]), name: "隔离目录"))
    }

    func synchronize(with folder: MemoryFolder) async throws {
        try await synchronize(with: folder, cipher: folder.cipher)
    }
}

@MainActor
final class SynchronizationTests: XCTestCase {
    func testRecoveryKeyBindsFolderAndLargeRecord() throws {
        let cipher = SyncCipher(folderID: "A")
        let code = cipher.groups.joined(separator: "-").lowercased()
        let joined = try SyncCipher(folderID: "A", recovery: code)
        let foreign = try SyncCipher(folderID: "B", recovery: code)
        let verifier = try cipher.verifier()
        XCTAssertNoThrow(try joined.confirm(verifier))
        XCTAssertThrowsError(try foreign.confirm(verifier))
        XCTAssertThrowsError(try SyncCipher(folderID: "A").confirm(verifier))
        XCTAssertThrowsError(try SyncCipher(folderID: "A", recovery: "123456"))
        let id = "entry-" + String(repeating: "7", count: 64)
        for delta in [-1, 0, 1] {
            var entry = JournalEntry(day: Day(Sample.midday), passages: [Sample.note("绝不会传到服务器的原文")])
            entry.removals[UUID()] = Sample.midday
            let overhead = try JSONEncoder().encode(SyncSnapshot(entry: entry, proofs: [:], revision: 1)).count
            entry.passages[0].blocks[0].text += String(repeating: "x", count: (128 << 10) + delta - overhead)
            let snapshot = SyncSnapshot(entry: entry, proofs: [:], revision: 1)
            let bytes = try cipher.snapshot(snapshot, id: id)
            XCTAssertNil(bytes.range(of: Data("绝不会传到服务器的原文".utf8)))
            XCTAssertThrowsError(try cipher.open(bytes, id: id + "b"))
            XCTAssertThrowsError(try foreign.open(bytes, id: id))
            var corrupt = bytes
            corrupt[corrupt.count - 1] ^= 1
            XCTAssertThrowsError(try joined.open(corrupt, id: id))
            let read = try JSONDecoder().decode(SyncSnapshot.self, from: joined.open(bytes, id: id))
            XCTAssertEqual(read, snapshot)
        }
    }

    func testSyncAssetsStreamBetweenDifferentLocalKeysAndRejectDamage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = MediaVault(directory: root.appending(path: "a"), session: VaultSession(.init(size: .bits256)))
        let b = MediaVault(directory: root.appending(path: "b"), session: VaultSession(.init(size: .bits256)))
        let cipher = SyncCipher(folderID: "A")
        let file = MediaFile(name: "录音.m4a")
        let bytes = Data(repeating: 0x59, count: 3 * FileFrames.chunk + 71)
        try a.save(bytes, as: file)
        let (payload, proof) = try await cipher.encrypt(file, from: a)
        let asset = payload
        let stored = try Data(contentsOf: asset.url)
        XCTAssertEqual(stored.count, bytes.count + FileFrames.headerLength + 4 * FileFrames.overhead)
        XCTAssertNil(stored.range(of: bytes.prefix(512)))
        let other = MediaFile(name: file.name)
        do {
            try await cipher.receive(payload, file: other, proof: proof, into: b)
            XCTFail("记录身份不一致")
        } catch {}
        let wrong = AttachmentProof(fileName: file.fileName, size: proof.size, digest: Data(repeating: 0, count: 32))
        do {
            try await cipher.receive(payload, file: file, proof: wrong, into: b)
            XCTFail("最终摘要不一致")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.url(for: file).path))
        var corrupt = stored
        corrupt[corrupt.count - 2] ^= 1
        try corrupt.write(to: asset.url)
        do {
            try await cipher.receive(payload, file: file, proof: proof, into: b)
            XCTFail("末块损坏")
        } catch {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: b.directory.path).isEmpty)
        try stored.write(to: asset.url)
        try await cipher.receive(payload, file: file, proof: proof, into: b)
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
            let folder = MemoryFolder()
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
            for store in [a, b] { try await store.enableTestFolder() }
            try await a.synchronize(with: folder, cipher: folder.cipher, constrained: constrained)
            let saved = await folder.saves
            // Two 4 MiB originals are over budget once framed. The next
            // pair fits exactly. Two 1 MiB text bodies must travel separately.
            let groups = constrained || DiaryImages.powerLimited ? Array(repeating: 1, count: files.count) : [1, 1, 2, 2]
            XCTAssertEqual(saved, groups + [1, 1])
            try await b.synchronize(with: folder, cipher: folder.cipher, constrained: constrained)
            let fetched = await folder.mediaFetchSizes
            XCTAssertEqual(fetched, groups)
            for (item, size) in zip(files, sizes) {
                XCTAssertEqual(try b.media.load(item), Data(repeating: 71, count: size))
            }
        }
    }

    func testInterruptedPagesResumeWithoutRepeatingValidatedWork() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        for index in 0..<43 {
            let stamp = Sample.midday - Double(index * 86_400)
            try await Sample.write(a, [Sample.note("样本 \(index)", at: stamp)], at: stamp)
        }
        for store in [a, b] { try await store.enableTestFolder() }
        await folder.failFirstItem()
        do { try await a.synchronize(with: folder); XCTFail() } catch FolderFailure.unavailable {}
        let first = await folder.saves
        XCTAssertEqual(first, [32])
        try await a.synchronize(with: folder)
        let saved = await folder.saves
        XCTAssertEqual(saved, [32, 32, 11])
        let count = await folder.puts
        XCTAssertEqual(count, 43)
        let initial = try await b.agreement()
        await folder.interrupt(after: 1)
        do { try await b.synchronize(with: folder); XCTFail() } catch FolderFailure.unavailable {}
        let partial = try await b.agreement()
        XCTAssertEqual(initial, partial)
        let old = try await b.days()
        XCTAssertTrue(old.isEmpty)
        let reopened = try JournalStore(folder: root.appending(path: "b"))
        async let download: Void = reopened.synchronize(with: folder)
        // A foreground read sees the prior library or the whole committed
        // batch. It must not cause another fetch of a validated page.
        for _ in 0..<32 {
            if try await reopened.entryForReading(Day(Sample.midday, zone: .gmt)) != nil {
                let visible = try await reopened.days()
                XCTAssertTrue((1...43).contains(visible.count))
                break
            }
            await Task.yield()
        }
        try await download
        let offsets = await folder.offsets
        XCTAssertEqual(offsets, [0, 1, 1])
        try await reopened.synchronize(with: folder)
        let days = try await reopened.days()
        XCTAssertEqual(days.count, 43)
        for day in days {
            let entry = try await reopened.entry(day)
            XCTAssertEqual(entry?.passages.count, 1)
        }
        let after = await folder.puts
        XCTAssertEqual(after, count)
    }

    func testPublishedPageSurvivesLostLocalAcknowledgmentWithoutAnotherWrite() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
        do {
            let store = try JournalStore(folder: root)
            try await store.enableTestFolder()
            try await Sample.write(store, [Sample.note("刊出后中断")])
            await folder.onNextSave { throw CancellationError() }
            do { try await store.synchronize(with: folder); XCTFail() } catch is CancellationError {}
        }
        let reopened = try JournalStore(folder: root)
        try await reopened.synchronize(with: folder)
        try await reopened.synchronize(with: folder)
        let writes = await folder.puts
        XCTAssertEqual(writes, 1)
        let db = try JournalDatabase(folder: root)
        XCTAssertTrue(try db.days(visibleOnly: false, changedOnly: true).isEmpty)
    }

    func testWritingDuringUploadResumesWithNewestRevision() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try JournalStore(folder: root.appending(path: "a"))
        let peer = try JournalStore(folder: root.appending(path: "b"))
        let folder = MemoryFolder()
        for store in [local, peer] { try await store.enableTestFolder() }
        var note = Sample.note("首稿")
        let day = try await Sample.write(local, [note]).day
        note.blocks[0].text = "回来又写了一句"
        note.modifiedAt = Sample.midday + 2
        let latest = note
        // A writing session interrupts the gap between publication and local acknowledgement.
        await folder.onNextSave {
            try await Sample.write(local, [latest], at: Sample.midday + 2)
        }
        do { try await local.synchronize(with: folder); XCTFail() } catch JournalFailure.busy {}
        try await local.synchronize(with: folder)
        let writes = await folder.puts
        XCTAssertEqual(writes, 2)
        try await peer.synchronize(with: folder)
        try await local.synchronize(with: folder)
        for store in [local, peer] {
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [latest])
            XCTAssertEqual(result?.late, [])
        }
        let settled = await folder.puts
        XCTAssertEqual(settled, writes)
    }

    func testMergedPageRefreshesBeforeAnOutgoingFailureAndOnlyOnce() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder()
        let old = Sample.note("本机原文")
        let other = Sample.note("异机先写", at: Sample.midday - 3)
        let entry = try await Sample.write(store, [old], at: Sample.midday + 10, mode: .seal)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        try await book.read(entry.day)
        XCTAssertEqual(book.visible, [old])
        try await store.enableTestFolder()
        try await folder.seed(JournalEntry(day: entry.day, passages: [other]), id: "entry-other")
        await folder.failFirstItem()
        do {
            try await store.synchronize(with: folder, cipher: folder.cipher) {
                do { try await book.refresh() }
                catch { XCTFail(String(describing: error)) }
            }
            XCTFail("应模拟上传失败")
        } catch FolderFailure.unavailable {}
        XCTAssertEqual(book.visible, [other, old])
        try await store.synchronize(with: folder, cipher: folder.cipher) {
            XCTFail("只续传上传失败的记录时不应重建阅读页")
        }
        XCTAssertEqual(book.visible, [other, old])
    }

    func testOrphanGraceRespectsEachSnapshotAndStagedReferences() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
        let store = try JournalStore(folder: root)
        let file = MediaFile(name: "图.png")
        let raw = Data(repeating: 5, count: 3000)
        try store.media.save(raw, as: file)
        var note = Sample.note("原稿")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let entry = try await Sample.write(store, [note])
        try await store.enableTestFolder()
        try await store.synchronize(with: folder)
        let ticket = try await store.begin(entry.day, at: Sample.midday, zone: .gmt)
        try await store.remove(ticket, at: Sample.midday + 30, zone: .gmt)
        try await store.synchronize(with: folder)
        let db = try JournalDatabase(folder: root)
        let later = Sample.midday + 40 * 86_400
        try db.track(entry, owner: "entry-peer")
        XCTAssertTrue(try db.orphanCandidates(at: later).isEmpty)
        try db.track(JournalEntry(day: entry.day), owner: "entry-peer")
        XCTAssertTrue(try db.orphanCandidates(at: later).isEmpty)
        XCTAssertTrue(try db.orphanCandidates(at: later + 29 * 86_400).isEmpty)
        XCTAssertEqual(try db.orphanCandidates(at: later + 31 * 86_400), [file.id])
        try db.query("INSERT INTO folder_refs VALUES('staging',?)", key: file.id.uuidString)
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

    func testOfflineRevisionAndIndependentSealsSurviveAllOrders() throws {
        let t = Sample.midday
        let day = Day(t, zone: .gmt)
        let original = Sample.note("原文", at: t + 5)
        let draft = Sample.note("初稿", at: t + 8)
        var final = draft
        final.modifiedAt = t + 25
        final.blocks[0].text = "终稿"
        var a = JournalEntry(day: day, passages: [original])
        a.seal(at: t + 10)
        let b = JournalEntry(day: day, passages: [draft])
        let c = JournalEntry(day: day, passages: [final])

        func check(_ entries: [JournalEntry], body: [Passage], late: [Passage], fixed: Set<UUID>? = nil) throws {
            for entry in entries { try entry.validate() }
            let first = entries[0].merging(entries[1]).merging(entries[2])
            XCTAssertEqual(first.passages, body)
            XCTAssertEqual(first.late, late)
            if let fixed { XCTAssertEqual(first.fixedIDs, fixed) }
            try first.validate()
            for i in entries.indices {
                for j in entries.indices where i != j {
                    let x = entries[i], y = entries[j], z = entries[3 - i - j]
                    let left = x.merging(y).merging(z)
                    let right = x.merging(y.merging(z))
                    XCTAssertEqual(left, first)
                    XCTAssertEqual(right, first)
                    let decoded = try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(left))
                    XCTAssertEqual(decoded.merging(z).merging(y).merging(x), first)
                }
            }
        }
        try check([a, b, c], body: [original], late: [final], fixed: [original.id])
        var fixed = b
        fixed.seal(at: t + 20)
        let deletion = JournalEntry(day: day, removals: [draft.id: t + 9])
        try check([a, fixed, deletion], body: [original, draft], late: [], fixed: [original.id, draft.id])
        try check([a, fixed, c], body: [original, draft], late: [final], fixed: [original.id, draft.id])
        var third = final
        third.modifiedAt = t + 9
        var anotherSeal = JournalEntry(day: day, passages: [third])
        anotherSeal.seal(at: t + 30)
        try check([a, fixed, anotherSeal], body: [original, draft], late: [third], fixed: [original.id, draft.id])

        // Two replicas share a draft. One seals it intact, one first removes
        // the last passage. A third, independent seal shifts both to late.
        var p1 = Sample.note("p1", at: t + 14)
        p1.modifiedAt = t + 19
        let p16 = Sample.note("p16", at: t + 34)
        var both = JournalEntry(day: day, passages: [p1, p16])
        var deleted = both
        both.seal(at: t + 60)
        deleted.setContent([p1], at: t + 35)
        deleted.seal(at: t + 56)
        try check([a, both, deleted], body: [original], late: [p1, p16])

        // Same timestamp, different text, plus deletions and a later version
        // of C. Neither D nor a second copy of A should reappear on replay.
        let one = Sample.note("A c", at: t + 1)
        let two = Sample.note("C c", at: t + 2)
        let three = Sample.note("D a", at: t + 3)
        let open = JournalEntry(day: day, passages: [one, two, three])
        var changed = two
        changed.blocks[0].text = "C b"
        var manual = JournalEntry(day: day, passages: [one, changed])
        manual.seal(at: t + 3)
        var removed = JournalEntry(day: day, removals: [one.id: t + 3, UUID(): t + 4, three.id: t + 6])
        removed.seal(at: t + 7)
        var newer = Sample.note("C c", at: t + 8)
        newer.id = two.id
        removed.late = [newer]
        try check([open, manual, removed], body: [one, changed], late: [newer])

        var missingTime = a
        missingTime.sealedAt = nil
        XCTAssertThrowsError(try missingTime.validate())
        var missingPassage = both.merging(deleted)
        missingPassage.late.removeAll()
        XCTAssertThrowsError(try missingPassage.validate())
    }

    func testSealAndDeletionOrderAcrossClockOffsets() throws {
        let t = Sample.midday, day = Day(t, zone: .gmt)
        let draft = Sample.note("底稿", at: t + 1)
        let other = Sample.note("独立落笔", at: t + 2)
        var samples = [JournalEntry]()
        for cutoff: Double in [0, -10, 5, 10, 20] {
            func add(_ source: JournalEntry) {
                var entry = source
                if cutoff != 0 { entry.seal(at: t + abs(cutoff), automatic: cutoff < 0) }
                samples.append(entry)
            }
            for delta: Double in [2, 6, 15] {
                var edit = draft
                edit.modifiedAt = t + delta
                edit.blocks[0].text = "修订 \(delta)"
                add(JournalEntry(day: day, passages: [edit]))
                add(JournalEntry(day: day, passages: [other], removals: [draft.id: t + delta]))
            }
            if cutoff != 0 { add(JournalEntry(day: day, passages: [other])) }
        }
        var accepted = 0, held = 0
        for (i, a) in samples.enumerated() {
            try a.validate()
            for j in i..<samples.count {
                let b = samples[j], pair = a.merging(b)
                XCTAssertEqual(pair, b.merging(a))
                XCTAssertEqual(pair.merging(a), pair)
                XCTAssertEqual(pair.merging(b), pair)
                for c in samples[j...] {
                    // Commutativity above leaves three distinct pairings.
                    let results = [pair.merging(c), a.merging(b.merging(c)), a.merging(c).merging(b)]
                    let valid = results.map { $0.preservesSeals(from: [a, b, c]) }
                    XCTAssertEqual(Set(valid).count, 1)
                    guard valid[0] else { held += 1; continue }
                    accepted += 1
                    XCTAssertEqual(results[0], results[1])
                    XCTAssertEqual(results[0], results[2])
                    try results[0].validate()
                    XCTAssertEqual(results[0].merging(c).merging(b).merging(a), results[0])
                }
            }
        }
        XCTAssertEqual(accepted + held, 7140)
        XCTAssertGreaterThanOrEqual(accepted, 6997)
    }

    func testRestoreBelongsToItsOwnWritingAcrossDeletionAndReplay() throws {
        let t = Sample.midday, day = Day(t, zone: .gmt)
        let first = Sample.note("原文", at: t + 2)
        var edit = first
        edit.blocks[0].text = "删除前的中间稿"
        edit.modifiedAt = t + 6
        let changed = JournalEntry(day: day, passages: [edit])
        let deleted = JournalEntry(day: day, removals: [first.id: t + 6])
        var recovered = JournalEntry(day: day, passages: [first])
        recovered.reinstating(over: deleted, at: t + 12)
        XCTAssertEqual(changed.merging(deleted).merging(recovered), recovered)
        XCTAssertEqual(recovered.merging(changed).merging(deleted), recovered)
        var sealed = JournalEntry(day: day, passages: [first])
        sealed.seal(at: t + 5)
        var repeatText = first
        repeatText.modifiedAt = t + 12
        var again = JournalEntry(day: day, passages: [repeatText])
        again.seal(at: t + 15)
        let merged = sealed.merging(again)
        XCTAssertEqual(merged.passages, [first])
        XCTAssertTrue(merged.late.isEmpty)
        XCTAssertEqual(merged.merging(changed), merged)
        XCTAssertEqual(sealed.merging(changed).merging(again), merged)
        edit.modifiedAt = t + 12
        let atSameTime = JournalEntry(day: day, passages: [edit])
        let replay = merged.merging(atSameTime)
        XCTAssertEqual(replay, sealed.merging(again.merging(atSameTime)))
        XCTAssertEqual(replay, replay.merging(again).merging(atSameTime))
        try replay.validate()

        // Restoring an explicitly sealed page must still let a peer's
        // unseen edit reach the second page. Test both notification orders.
        let tombstone = JournalEntry(day: day, removals: [first.id: t + 5])
        var reinstated = sealed
        reinstated.reinstating(over: tombstone, at: t + 20)
        let expected = sealed.merging(changed)
        XCTAssertEqual(expected.late, changed.passages)
        for merged in [reinstated.merging(changed).merging(tombstone),
                       tombstone.merging(reinstated).merging(changed),
                       changed.merging(tombstone).merging(reinstated)] {
            XCTAssertEqual(merged, expected)
            XCTAssertEqual(merged.merging(reinstated), expected)
        }
        var twoPages = expected
        twoPages.reinstating(over: tombstone, at: t + 20)
        XCTAssertEqual(twoPages.merging(tombstone), expected)
    }

    func testConflictingSealedVersionsStayPendingWithoutBlockingAnotherDay() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder(), t = Sample.midday
        let note = Sample.note("本机封存")
        let local = try await Sample.write(store, [note], at: t + 1, mode: .seal)
        try await store.enableTestFolder()
        for i in 2...3 {
            var part = note
            part.blocks[0].text = "异机封存 \(i)"
            part.modifiedAt = t + Double(i)
            var saved = JournalEntry(day: local.day, passages: [part])
            saved.seal(at: t + Double(i))
            try await folder.seed(saved, id: "entry-\(i)")
        }
        let other = JournalEntry(day: Day(t - 86400, zone: .gmt), passages: [Sample.note("可合入")])
        try await folder.seed(other, id: "entry-another")
        for _ in 0..<2 {
            do { try await store.synchronize(with: folder); XCTFail("不能覆盖任何一个已封存版本") }
            catch FolderFailure.sealConflict(let day) { XCTAssertEqual(day, local.day) }
            let retained = try await store.entry(local.day), received = try await store.entry(other.day)
            XCTAssertEqual(retained, local)
            XCTAssertEqual(received, other)
            let writes = await folder.puts
            XCTAssertEqual(writes, 0)
        }
        let review = try await store.review(local.day, cipher: folder.cipher)
        XCTAssertEqual(review.incoming.count, 2)
        XCTAssertTrue(!review.canKeepAll)
        do { try await store.keepAll(review, with: folder, cipher: folder.cipher); XCTFail("核对不能改封存页") }
        catch FolderFailure.sealConflict(let blocked) { XCTAssertEqual(blocked, local.day) }
    }

    func testLegacyAdditionalPageCannotBeErasedByASealedDeletion() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder(), t = Sample.midday
        let p0 = Sample.note("已封原页", at: t + 4)
        let p16 = Sample.note("旧版另存的封存段", at: t + 34)
        var old = JournalEntry(day: Day(t, zone: .gmt), passages: [p0])
        old.seal(at: t + 16)
        old.late = [p16] // Before fixedLateAt, this page had no per-passage proof.
        let replay = old.merging(JournalEntry(day: old.day, passages: [p16]))
        XCTAssertNil(replay.unsealedLate, "相同的普通稿不能解除旧版封存保护")
        try await store.enableTestFolder()
        try await folder.seed(old, id: "entry-old")
        try await store.synchronize(with: folder)
        var deletion = JournalEntry(day: old.day, passages: [p0], removals: [p16.id: t + 35])
        deletion.seal(at: t + 56)
        try await folder.seed(deletion, id: "entry-delete")
        do { try await store.synchronize(with: folder); XCTFail("旧版另存页不能被静默删除") }
        catch FolderFailure.sealConflict(let day) { XCTAssertEqual(day, old.day) }
        let pending = try await store.entry(old.day)
        XCTAssertEqual(pending, old)
        var proof = JournalEntry(day: old.day, passages: [p16])
        proof.seal(at: t + 60)
        try await folder.seed(proof, id: "entry-proof")
        try await store.synchronize(with: folder)
        let resolved = try await store.entry(old.day)
        XCTAssertEqual(resolved?.late, [p16])
        XCTAssertEqual(resolved?.fixedLateAt?[p16.id], t + 60)
        var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(resolved)) as? [String: Any])
        invalid["unsealedLate"] = [p16.id.uuidString]
        let mixed = try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: invalid))
        XCTAssertThrowsError(try mixed.validate())
    }

    func testMoveBackKeepsBothOfflineVersionsAndOriginalsInEitherOrder() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday, window = WritingWindow(now: t, zone: .gmt)
        let first = Sample.note("落笔", at: t)
        let file = MediaFile(name: "后来添的照片.jpg")
        let bytes = Data([8, 3, 7])
        for moveFirst in [true, false] {
            let folder = MemoryFolder()
            func replica() throws -> JournalStore {
                try JournalStore(folder: root.appending(path: UUID().uuidString), access: VaultSession(.init(size: .bits256)))
            }
            let a = try replica(), b = try replica(), c = try replica()
            try await Sample.write(a, [first])
            for store in [a, b, c] { try await store.enableTestFolder() }
            for store in [a, b] { try await store.synchronize(with: folder) }
            let today = try await a.begin(window.today, at: t, zone: .gmt)
            _ = try await a.move(first.id, in: today, at: t + 5, zone: .gmt)
            _ = try await a.save([], in: today, revision: 1, mode: .finish, at: t + 5, zone: .gmt)
            var newer = first
            newer.modifiedAt = t + 10
            newer.blocks.append(DiaryBlock(kind: .photo, text: "图注", assets: [file]))
            try b.media.save(bytes, as: file)
            try await Sample.write(b, [newer], at: t + 10)
            let order = moveFirst ? [a, b] : [b, a]
            for store in order + order { try await store.synchronize(with: folder) }
            let yesterday = try await a.begin(window.yesterday, at: t + 20, zone: .gmt)
            let destination = try await a.entry(window.today)
            XCTAssertEqual(destination?.passages, [newer])
            do {
                _ = try await a.move(first.id, in: yesterday, at: t + 20, zone: .gmt)
                XCTFail("不能用旧稿替换另一台设备补过照片的版本")
            } catch JournalFailure.moveConflict(let other) { XCTAssertEqual(other, window.today) }
            let live = await a.session
            XCTAssertEqual(live?.entry, yesterday.entry)
            _ = try await a.save(yesterday.entry.passages, in: yesterday, revision: 1, mode: .finish, at: t + 21, zone: .gmt)
            for store in [a, b, c, a] {
                try await store.synchronize(with: folder)
                try await store.pruneMedia()
                let from = try await store.entry(window.yesterday), to = try await store.entry(window.today)
                XCTAssertEqual(from, yesterday.entry)
                XCTAssertEqual(to, destination)
                XCTAssertEqual(try store.media.load(file), bytes)
            }
        }
    }

    func testMoveCoalescesOnlyTheSameStampedWritingAndRetainsObservedVersion() throws {
        let t = Sample.midday, window = WritingWindow(now: t, zone: .gmt)
        let first = Sample.note("落笔", at: t)
        var newer = first
        newer.modifiedAt = t + 10
        var source = JournalEntry(day: window.yesterday, passages: [newer])
        var target = JournalEntry(day: window.today, passages: [first])
        for field in [\Passage.city, \Passage.place] {
            var different = target
            different.passages[0][keyPath: field] = "新地点"
            XCTAssertThrowsError(try source.move(first.id, to: &different, in: window))
        }
        var styled = target
        styled.passages[0].blocks[0].styles = [TextRun(start: 0, length: 1, bold: true)]
        XCTAssertThrowsError(try source.move(first.id, to: &styled, in: window))
        XCTAssertEqual(source.passages, [newer])
        try source.move(first.id, to: &target, in: window)
        XCTAssertTrue(source.isEmpty)
        XCTAssertEqual(target.passages, [first])
        var stale = first
        stale.blocks[0].text = "较早的中间稿"
        stale.modifiedAt = t + 9
        XCTAssertEqual(target.merging(JournalEntry(day: window.today, passages: [stale])), target)
    }

    func testClockRollbackPreservesObservedEditsMovesAndDeletions() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let remote = MemoryFolder(), t = Sample.midday
        let first = Sample.note("快钟初稿", at: t + 5)
        let source = try await Sample.write(a, [first], at: t + 5)
        for store in [a, b] {
            try await store.enableTestFolder()
            try await store.synchronize(with: remote)
        }
        var changed = first
        changed.blocks[0].text = "慢钟改稿"
        changed.modifiedAt = t + 2
        let edit = try await Sample.write(b, [changed], at: t + 2)
        XCTAssertEqual(edit.passages.first?.beganAt, first.beganAt)
        XCTAssertGreaterThan(try XCTUnwrap(edit.passages.first?.modifiedAt), t + 5)
        let unchanged = try await Sample.write(b, [changed], at: t + 1)
        XCTAssertEqual(unchanged, edit)
        for store in [b, a] { try await store.synchronize(with: remote) }
        let received = try await a.entry(source.day)
        XCTAssertEqual(received, edit)

        let ticket = try await b.begin(source.day, at: t, zone: .gmt)
        let left = try await b.move(first.id, in: ticket, at: t, zone: .gmt)
        XCTAssertEqual(left.merging(edit), left)
        _ = try await b.save([], in: ticket, revision: 1, mode: .finish, at: t, zone: .gmt)
        let yesterday = WritingWindow(now: t, zone: .gmt).yesterday
        let other = try await b.begin(yesterday, at: t, zone: .gmt)
        _ = try await b.move(first.id, in: other, at: t - 1, zone: .gmt)
        let back = try await b.entry(source.day)
        var again = try XCTUnwrap(back)
        XCTAssertEqual(again.merging(left).passages, again.passages)
        let last = again
        again.setContent([], at: t - 2)
        XCTAssertEqual(last.merging(again), again)
        var restored = source
        restored.reinstating(over: again, at: t - 3)
        var deleted = restored
        deleted.setContent([Sample.note("保留", at: t - 4)], at: t - 4)
        deleted.seal(at: t - 4)
        XCTAssertEqual(restored.merging(deleted).merging(source), deleted)
    }

    func testReplayedLatePassageStaysSeparateAcrossClockChanges() throws {
        let time = Sample.midday
        let day = Day(time, zone: .gmt)
        let body = Sample.note("原页", at: time)
        let additional = Sample.note("校时后补回的录音", at: time - 60)
        for automatic in [true, false] {
            var old = JournalEntry(day: day, passages: [body])
            old.seal(at: time + 30, automatic: automatic)
            var restored = old
            restored.late = [additional]
            XCTAssertEqual(restored.merging(old), restored)
            XCTAssertEqual(old.merging(restored).merging(old), restored)
        }
        var deleted = JournalEntry(day: day, passages: [body], removals: [additional.id: time - 60])
        deleted.seal(at: time)
        let stale = JournalEntry(day: day, passages: [additional])
        XCTAssertEqual(deleted.merging(stale), deleted)
    }

    func testRestoreCannotRaceAnInFlightTransfer() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let saved = try await Sample.write(a, [Sample.note("单独恢复")], at: Sample.midday - 86400)
        let archive = try await a.backup(password: "样本")
        defer { archive.discard() }
        let folder = MemoryFolder()
        try await Sample.write(b, [Sample.note("同步中")])
        try await b.enableTestFolder()
        let url = archive.file
        await folder.onNextSave {
            for repair in [false, true] {
                do { _ = try await b.restore(url, password: "样本", repairOnly: repair); XCTFail() }
                catch JournalFailure.busy {}
            }
        }
        try await b.synchronize(with: folder)
        let before = try await b.entry(saved.day)
        XCTAssertNil(before)
        let result = try await b.restore(url, password: "样本")
        XCTAssertEqual(result.added, 1)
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
        let folder = MemoryFolder()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let time = Sample.time("2026-12-13T20:20:00Z")
        let note = Sample.note("旧副本", at: time)
        let source = try await Sample.write(a, [note], at: time)
        for store in [a, b] {
            try await store.enableTestFolder()
            try await store.synchronize(with: folder)
        }
        let midnight = Sample.time("2026-12-15T00:00:00Z")
        let edit = try await a.begin(source.day, at: midnight - 100, zone: .gmt)
        var revised = note
        revised.blocks[0].text = "跨夜写完的内容"
        revised.modifiedAt = midnight + 580
        try await b.settle(at: midnight, zone: .gmt)
        try await b.synchronize(with: folder)
        _ = try await a.save([revised], in: edit, revision: 1, mode: .finish, at: midnight + 600, zone: .gmt)
        for store in [a, b, a, b] { try await store.synchronize(with: folder) }
        for store in [a, b] {
            let result = try await store.entry(source.day)
            XCTAssertEqual(result?.passages, [revised])
            XCTAssertNotNil(result?.sealedAt)
            XCTAssertNil(result?.manualSeal)
            XCTAssertEqual(result?.late, [])
        }
    }

    func testRestorePreservesUnrelatedDeletionsRegardlessOfSealOrDeliveryOrder() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday, day = Day(t, zone: .gmt)
        let first = Sample.note("原文"), second = Sample.note("备份以外的落笔", at: t + 2)
        func replica() throws -> JournalStore { try JournalStore(folder: root.appending(path: UUID().uuidString)) }
        for sealed in [false, true] {
            let origin = try replica()
            let snapshot = try await Sample.write(origin, [first], at: t + 6, mode: sealed ? .seal : .finish)
            let backup = try await origin.backup(password: "还原")
            defer { backup.discard() }
            for delivered in 0...2 {
                let a = try replica(), b = try replica(), c = try replica(), folder = MemoryFolder()
                try await Sample.write(a, [first, second], at: t + 3)
                for store in [a, b, c] { try await store.enableTestFolder() }
                for store in [a, b] { try await store.synchronize(with: folder) }
                let ticket = try await a.begin(day, at: t + 7, zone: .gmt)
                try await a.remove(ticket, at: t + 8, zone: .gmt)
                for store in [a, b].prefix(delivered) { try await store.synchronize(with: folder) }
                let report = try await a.restore(backup.file, password: "还原")
                XCTAssertEqual(report.added, 1)
                for store in [a, b, a, b, c] {
                    try await store.synchronize(with: folder)
                    let saved = try await store.entry(day)
                    XCTAssertEqual(saved?.passages, [first])
                    XCTAssertEqual(saved?.late, [])
                    XCTAssertEqual(saved?.removals, [second.id: t + 8])
                    XCTAssertEqual(saved?.manualSeal, snapshot.manualSeal)
                    XCTAssertEqual(saved?.fixedIDs, snapshot.fixedIDs)
                }
            }
        }
    }

    func testDeliberateRestoreSurvivesDeletionEchoWithoutChangingStamps() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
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
            try await store.enableTestFolder()
            try await store.synchronize(with: folder)
        }
        let ticket = try await a.begin(source.day, at: Sample.midday, zone: .gmt)
        try await a.remove(ticket, at: Sample.midday + 2, zone: .gmt)
        try await a.synchronize(with: folder)
        try await b.synchronize(with: folder)
        let missing = try await b.days()
        XCTAssertTrue(missing.isEmpty)
        await folder.removeMedia(files[0])
        let report = try await a.restore(archive.file, password: "恢复")
        XCTAssertEqual(report.added, 1)
        let writes = await folder.puts
        await folder.failFirstItem()
        do { try await a.synchronize(with: folder); XCTFail("缺件未补齐不能发布正文") }
        catch FolderFailure.unavailable {}
        let interrupted = await folder.puts
        XCTAssertEqual(writes, interrupted)
        try await a.synchronize(with: folder)
        let repaired = await folder.puts
        XCTAssertEqual(repaired - writes, 2) // one missing original, then its snapshot
        try await b.pruneMedia()
        for store in [b, a, b, a] { try await store.synchronize(with: folder) }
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
            let folder = MemoryFolder()
            var fixed = JournalEntry(day: base.day, passages: [second])
            fixed.seal(at: Sample.midday + 10)
            let removed = JournalEntry(day: base.day, removals: [first.id: Sample.midday + 20])
            try await store.enableTestFolder()
            let items = order == 0 ? [fixed, removed] : [removed, fixed]
            for (index, item) in items.enumerated() {
                try await folder.seed(item, id: "entry-\(index)")
            }
            try await store.synchronize(with: folder)
            let result = try await store.entry(base.day)
            XCTAssertEqual(result?.passages, [first, second])
            XCTAssertEqual(result?.manualSeal, fixed.sealedAt)
            XCTAssertEqual(result?.fixedIDs, fixed.fixedIDs)
            try await folder.seed(removed, id: "entry-repeat")
            try await store.synchronize(with: folder)
            let replay = try await store.entry(base.day)
            XCTAssertEqual(replay, result)
        }
    }

    func testFirstMergeKeepsTheLocalDraftWhenAnAttachmentArrivesAfterRestart() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday, folder = MemoryFolder()
        let path = root.appending(path: "local")
        let first = Sample.note("配对之前")
        let file = MediaFile(name: "另一天空.jpg")
        let source = MediaVault(directory: root.appending(path: "originals"))
        try source.save(Data([7, 6, 5]), as: file)
        let (asset, proof) = try await folder.cipher.encrypt(file, from: source)
        var second = Sample.note("附有照片", at: t + 5)
        second.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        var sealed = JournalEntry(day: Day(t, zone: .gmt), passages: [second])
        sealed.seal(at: t + 10)
        try await folder.seed(sealed, id: "entry-photo", proofs: [file.id.uuidString: proof])
        let deletion = JournalEntry(day: sealed.day, removals: [first.id: t + 20])
        try await folder.seed(deletion, id: "entry-delete")
        do {
            let store = try JournalStore(folder: path)
            try await Sample.write(store, [first])
            try await store.enableTestFolder()
            do { try await store.synchronize(with: folder); XCTFail() } catch JournalFailure.unavailableMedia {}
            let pending = try await store.entry(sealed.day)
            XCTAssertEqual(pending?.passages, [first])
        }
        _ = await folder.saveMedia(["media-" + file.id.uuidString: asset])
        let reopened = try JournalStore(folder: path)
        try await reopened.synchronize(with: folder)
        let result = try await reopened.entry(sealed.day)
        XCTAssertEqual(result?.passages, [first, second])
        XCTAssertEqual(result?.fixedIDs, sealed.fixedIDs)
        XCTAssertEqual(try reopened.media.load(file), Data([7, 6, 5]))
        let plan = try await reopened.agreement()
        XCTAssertNil(plan?.joiningDrafts)
    }

    func testWritingAnotherParagraphDoesNotUndoKnownDeletion() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let t = Sample.midday, day = Day(t, zone: .gmt)
        let first = Sample.note("已经同步过的旧稿")
        let second = Sample.note("本机新增", at: t + 3)
        let third = Sample.note("异机封存", at: t + 5)
        for publishedHere in [true, false] {
            let store = try JournalStore(folder: root.appending(path: String(publishedHere)))
            let folder = MemoryFolder()
            if publishedHere {
                try await Sample.write(store, [first])
            } else {
                try await folder.seed(JournalEntry(day: day, passages: [first]), id: "entry-old")
            }
            try await store.enableTestFolder()
            try await store.synchronize(with: folder)
            try await Sample.write(store, [first, second], at: t + 3)
            var fixed = JournalEntry(day: day, passages: [third])
            fixed.seal(at: t + 10)
            try await folder.seed(fixed, id: "entry-seal")
            try await folder.seed(JournalEntry(day: day, removals: [first.id: t + 20]), id: "entry-old")
            try await store.synchronize(with: folder)
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [second, third])
            XCTAssertEqual(result?.removals[first.id], t + 20)
            XCTAssertEqual(result?.fixedIDs, fixed.fixedIDs)
        }
    }

    func testTwoOfflineLibrariesMergeAndSeparateLateWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let folder = MemoryFolder()
        let time = Sample.midday
        let day = Day(time, zone: .gmt)
        let original = Sample.note("原文", at: time)
        var offline = Sample.note("另一个时区", at: time - 12)
        offline.offsetSeconds = 19_800
        let after = Sample.note("另存", at: time + 18)
        try await Sample.write(a, [original], at: time + 12, mode: .seal)
        try await Sample.write(b, [offline, after], at: time + 25)
        try await a.synchronize(with: folder)
        var count = await folder.puts
        XCTAssertEqual(count, 0)
        try await a.enableTestFolder()
        try await b.enableTestFolder()
        for store in [a, b, a, b, a] { try await store.synchronize(with: folder) }
        let first = try await a.entry(day)
        let second = try await b.entry(day)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first?.passages, [offline, original])
        XCTAssertEqual(first?.late, [after])
        XCTAssertEqual(first?.sealedAt, time + 12)
        let hits = try await a.matches("另存")
        XCTAssertEqual(hits.first?.late, true)
        count = await folder.puts
        for store in [a, b] { try await store.synchronize(with: folder) }
        let repeated = await folder.puts
        XCTAssertEqual(count, repeated)
    }

    func testAttachmentAndFolderBoundaries() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let folder = MemoryFolder()
        let asset = MediaFile(name: "../../image.heic")
        let payload = Data(repeating: 3, count: 84_000)
        try a.media.save(payload, as: asset)
        var photo = Sample.note("图")
        photo.blocks.append(DiaryBlock(kind: .photo, assets: [asset]))
        try await Sample.write(a, [photo])
        try await a.enableTestFolder()
        try await b.enableTestFolder()
        try await a.synchronize(with: folder)
        let session = try await b.begin(at: Sample.midday, zone: .gmt)
        do { try await b.synchronize(with: folder); XCTFail() } catch JournalFailure.busy {}
        _ = try await b.save([], in: session, revision: 1, mode: .finish, at: Sample.midday, zone: .gmt)
        try await b.synchronize(with: folder)
        XCTAssertEqual(try b.media.load(asset), payload)
        try await b.synchronize(with: folder)
        let fetches = await folder.fetches
        XCTAssertEqual(fetches, 1)
        // An older library has only the proof obtained at folder sync.
        // A change of folder must not forget the expected bytes.
        let previous = try JournalDatabase(folder: root.appending(path: "b"))
        try previous.execute("DROP TRIGGER retain_original_proof; DROP TABLE original_proofs")
        previous.close()
        let local = try JournalDatabase(folder: root.appending(path: "b"))
        XCTAssertEqual(try local.query("SELECT 1 FROM original_proofs"), 0)
        let sample = b.media.url(for: asset)
        // A matching file timestamp is insufficient when two sources of
        // evidence disagree. Neither backup nor sync may pick one silently.
        let wrong = AttachmentProof(fileName: asset.fileName, size: UInt64(payload.count), digest: Data(repeating: 0, count: 32))
        try local.query("INSERT INTO original_proofs VALUES(?,?)", key: asset.id.uuidString,
                        data: JSONEncoder().encode(OriginalRecord(proof: wrong)))
        XCTAssertThrowsError(try local.verified(asset))
        XCTAssertThrowsError(try local.originalProof(asset.fileName))
        XCTAssertThrowsError(try local.proofs(for: [asset.id]))
        try local.execute("DELETE FROM original_proofs")
        for reset in [false, true] {
            if reset {
                try local.transaction { try local.prepareSync(reset: true) }
                XCTAssertNil(try local.verified(asset))
            }
            try payload.prefix(128).write(to: sample)
            let check = try await b.checkLibrary()
            XCTAssertEqual(check.unreadable, 1)
            XCTAssertEqual(check.firstIssue, Day(Sample.midday, zone: .gmt))
            do {
                let bad = try await b.backup(password: "样本")
                bad.discard()
                XCTFail("已有同步摘要的本机原件不能只检查非空")
            } catch let error as BackupSourceIssue {
                XCTAssertEqual(error, .original(Day(Sample.midday, zone: .gmt)))
            }
            try payload.write(to: sample)
        }
        let writes = await folder.puts
        let before = try await a.agreement()
        // Publishing a real edit must revalidate the original even when the UUID and size match.
        photo.blocks[1].text = "补图注"
        photo.modifiedAt = Sample.midday + 1
        try await Sample.write(a, [photo], at: Sample.midday + 1)
        try a.media.save(Data(repeating: 4, count: payload.count), as: asset)
        do { try await a.synchronize(with: folder); XCTFail("同名等长的替换件沿用了旧确认") }
        catch JournalFailure.invalid {}
        let interrupted = try await a.agreement()
        XCTAssertEqual(interrupted, before)
        let afterFailure = await folder.puts
        XCTAssertEqual(afterFailure, writes)
        try a.media.save(payload, as: asset)
        try await a.synchronize(with: folder)
        let unchanged = await folder.puts
        XCTAssertEqual(writes + 1, unchanged)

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
        await folder.removeMedia(asset)
        try await a.synchronize(with: folder)
        let restored = await folder.puts
        XCTAssertEqual(restored, unchanged + 34)
        let fresh = try JournalStore(folder: root.appending(path: "fresh"))
        try await fresh.enableTestFolder()
        try await fresh.synchronize(with: folder)
        let all = try await fresh.days()
        XCTAssertEqual(all.count, 33)
        XCTAssertEqual(try fresh.media.load(asset), payload)

        await folder.replaceFolder()
        do { try await b.synchronize(with: folder); XCTFail() } catch FolderFailure.changedFolder {}
        let after = await folder.puts
        XCTAssertEqual(restored, after)
        let retained = try await b.days()
        XCTAssertEqual(retained.count, 1)
    }

    func testOnlyMergedAttachmentsDownloadAndCollisionsPreserveOriginal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder()
        let file = MediaFile(name: "照片.jpg")
        let day = Day(Sample.midday, zone: .gmt)
        var note = Sample.note("跨页")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let entry = JournalEntry(day: day, passages: [note])
        let deleted = JournalEntry(day: day, removals: [note.id: Sample.midday + 5])
        let proof = AttachmentProof(fileName: file.fileName, size: 1, digest: Data(repeating: 0, count: 32))
        try await folder.seed(entry, id: "entry-photo", proofs: [file.id.uuidString: proof])
        try await folder.seed(deleted, id: "entry-removed")
        try await store.enableTestFolder()
        try await store.synchronize(with: folder)
        let calls = await folder.fetches
        let visible = try await store.days()
        XCTAssertTrue(visible.isEmpty)
        XCTAssertEqual(calls, 0)

        let importing = try JournalStore(folder: root.appending(path: "import"))
        let old = MemoryFolder()
        try importing.media.save(Data([9, 8, 7]), as: file)
        try await old.seed(entry, id: "entry-before", proofs: [file.id.uuidString: proof])
        try await importing.enableTestFolder()
        do { try await importing.synchronize(with: old); XCTFail("冲突附件不能自动覆盖") }
        catch JournalFailure.invalid {}
        let retained = try await importing.days()
        XCTAssertTrue(retained.isEmpty)
        XCTAssertEqual(try importing.media.load(file), Data([9, 8, 7]))
    }

    func testRefreshMaySealAnotherUnmergedDayWithoutLosingItsDraft() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let remote = MemoryFolder()
        try await store.enableTestFolder()
        // The first refresh sees a local draft which belongs to the next batch.
        let start = Sample.midday - 39 * 86_400
        let first = try await Sample.write(store, [Sample.note("原稿", at: start)], at: start)
        for i in 0..<40 {
            let time = start + Double(i) * 86_400
            let entry = JournalEntry(day: Day(time, zone: .gmt), passages: [Sample.note("异机", at: time - 1)])
            try await remote.seed(entry, id: "entry-\(i)")
        }
        try await store.synchronize(with: remote, cipher: remote.cipher) {
            do { try await store.settle(at: Sample.midday + 3 * 86_400, zone: .gmt) }
            catch { XCTFail(String(describing: error)) }
        }
        let merged = try await store.entry(first.day)
        XCTAssertNotNil(merged?.sealedAt)
        XCTAssertEqual(merged?.passages.map(\.plainText), ["异机", "原稿"])
        let before = await remote.puts
        try await store.synchronize(with: remote)
        let after = await remote.puts
        XCTAssertEqual(before, after)
    }

    func testLargeMergeCheckpointsBeforeForegroundInterruption() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = MemoryFolder()
        let key = SymmetricKey(size: .bits256)
        let count = 3650
        let writer = try JournalStore(folder: root.appending(path: "a"), access: VaultSession(key))
        let db = try JournalDatabase(folder: root.appending(path: "a"), key: key)
        try db.transaction {
            for i in 0..<count {
                let time = Sample.midday - Double(i * 86400)
                let part = Sample.note("十年 \(i)", at: time)
                try db.put(JournalEntry(day: Day(time, zone: .gmt), passages: [part]))
            }
        }
        db.close()
        try await writer.enableTestFolder()
        try await writer.synchronize(with: remote)
        let reader = try JournalStore(folder: root.appending(path: "b"), access: VaultSession(key))
        try await reader.enableTestFolder()
        let interrupted = Task {
            try await reader.synchronize(with: remote, cipher: remote.cipher) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await interrupted.value; XCTFail() } catch is CancellationError {}
        let prefix = try await reader.days()
        XCTAssertTrue((1...32).contains(prefix.count))
        let partial = try await reader.matches("十年")
        XCTAssertEqual(partial.map(\.id), prefix)
        let newest = try XCTUnwrap(prefix.first)
        let resumed = try JournalStore(folder: root.appending(path: "b"), access: VaultSession(key))
        async let finishing: Void = resumed.synchronize(with: remote)
        for _ in 0..<40 {
            let result = try await resumed.entryForReading(newest)
            XCTAssertEqual(result?.passages.first?.plainText, "十年 0")
        }
        try await finishing
        let days = try await resumed.days()
        XCTAssertEqual(days.count, count)
        let reads = await remote.offsets
        XCTAssertEqual(reads.count, (count + 31) / 32)
        XCTAssertEqual(Set(reads).count, reads.count)
    }

    func testPublishingNameCollisionLeavesBothOriginalsAndSendsHealthyPeer() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        for store in [a, b] { try await store.enableTestFolder() }
        let shared = MediaFile(name: "同名.jpg"), healthy = MediaFile(name: "另一天.jpg")
        let foreign = MediaVault(directory: root.appending(path: "original"))
        try foreign.save(Data([3, 2, 1]), as: shared)
        let (payload, proof) = try await folder.cipher.encrypt(shared, from: foreign)
        let name = "media-" + shared.id.uuidString
        _ = await folder.saveMedia([name: payload])
        for (index, file) in [shared, healthy].enumerated() {
            let date = Sample.midday - Double(index * 86_400)
            var note = Sample.note("图", at: date)
            try a.media.save(Data([1, 2, 3]), as: file)
            note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
            try await Sample.write(a, [note], at: date, mode: .seal)
        }
        do { try await a.synchronize(with: folder); XCTFail() } catch FolderFailure.invalidObject {}
        XCTAssertEqual(try a.media.load(shared), Data([1, 2, 3]))
        let stored = await folder.fetchMedia([name: try FileFrames.encryptedSize(proof.size)])
        try await folder.cipher.receive(XCTUnwrap(stored[name]).get(), file: shared, proof: proof, into: nil)
        try await b.synchronize(with: folder)
        let first = try await b.days()
        XCTAssertEqual(first, [Day(Sample.midday - 86_400, zone: .gmt)])
        XCTAssertEqual(try b.media.load(healthy), Data([1, 2, 3]))
        let before = await folder.puts
        // Replacing local bytes with those in the folder cannot erase the
        // original measurement. Resolve the collision, then retry.
        try a.media.save(Data([3, 2, 1]), as: shared)
        do { try await a.synchronize(with: folder); XCTFail() }
        catch JournalFailure.invalid {}
        try a.media.save(Data([1, 2, 3]), as: shared)
        await folder.removeMedia(shared)
        try await a.synchronize(with: folder)
        try await b.synchronize(with: folder)
        let after = await folder.puts
        XCTAssertEqual(after, before + 2)
        XCTAssertEqual(try b.media.load(shared), Data([1, 2, 3]))
    }

    func testOutgoingMissingAndEmptyOriginalsWaitOnlyForTheirOwnDays() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        for store in [a, b] { try await store.enableTestFolder() }
        let files = ["缺件.jpg", "空图.jpg", "正常.jpg"].map { MediaFile(name: $0) }
        try a.media.save(Data([9, 4]), as: files[2])
        try Data().write(to: a.media.url(for: files[1]))
        for i in 0..<35 {
            let time = Sample.midday - Double(i * 86_400)
            var note = Sample.note("发送 \(i)", at: time)
            if i < 3 { note.blocks.append(DiaryBlock(kind: .photo, assets: [files[i]])) }
            try await Sample.write(a, [note], at: time, mode: .seal)
        }
        do { try await a.synchronize(with: folder); XCTFail() } catch FolderFailure.localOriginal {}
        try await b.synchronize(with: folder)
        let arrived = try await b.days()
        XCTAssertEqual(arrived.count, 33)
        XCTAssertEqual(arrived.first, Day(Sample.midday - 2 * 86_400, zone: .gmt))
        XCTAssertEqual(try b.media.load(files[2]), Data([9, 4]))
        let before = await folder.puts
        XCTAssertEqual(before, 34)
        for file in files.prefix(2) { try a.media.save(Data([3, 1]), as: file) }
        try await a.synchronize(with: folder)
        try await b.synchronize(with: folder)
        let completed = try await b.days()
        let after = await folder.puts
        XCTAssertEqual(completed.count, 35)
        XCTAssertEqual(after, before + 4)
        for file in files.prefix(2) { XCTAssertEqual(try b.media.load(file), Data([3, 1])) }
    }

    func testMissingAttachmentDoesNotBlockUnrelatedDaysAndRestart() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = MemoryFolder()
        let a = try JournalStore(folder: root.appending(path: "a"))
        let url = root.appending(path: "b")
        let b = try JournalStore(folder: url)
        for store in [a, b] { try await store.enableTestFolder() }
        let first = MediaFile(name: "等待.jpg"), next = MediaFile(name: "已到.m4a")
        for index in 0..<70 {
            let time = Sample.midday - Double(index * 86400)
            var note = Sample.note("样本 \(index)", at: time)
            if index < 2 {
                let file = index == 0 ? first : next
                try a.media.save(Data([5, 9]), as: file)
                note.blocks.append(DiaryBlock(kind: index == 0 ? .photo : .audio, assets: [file]))
            }
            // Pre-seal the sample days so starting tomorrow's editor cannot
            // generate 69 real automatic expiry updates during this assertion.
            try await Sample.write(a, [note], at: time, mode: .seal)
        }
        try await a.synchronize(with: remote)
        await remote.removeMedia(first)
        let oldest = Day(Sample.midday - 69 * 86400, zone: .gmt)
        do { try await b.synchronize(with: remote); XCTFail() } catch JournalFailure.unavailableMedia {}
        let visible = try await b.days()
        XCTAssertEqual(visible.count, 69)
        XCTAssertTrue(visible.contains(oldest))
        XCTAssertFalse(visible.contains(Day(Sample.midday, zone: .gmt)))
        XCTAssertEqual(try b.media.load(next), Data([5, 9]))
        let db = try JournalDatabase(folder: url)
        XCTAssertEqual(try db.stagedMediaIDs(), [first.id.uuidString])
        let results = try await b.matches("样本")
        XCTAssertEqual(results.count, 69)
        let later = Sample.midday + 86400
        try await Sample.write(b, [Sample.note("本机新写", at: later)], at: later)
        do { try await b.synchronize(with: remote); XCTFail() } catch JournalFailure.unavailableMedia {}
        let outgoing = await remote.puts
        XCTAssertEqual(outgoing, 73)
        let prior = await remote.offsets
        let (asset, _) = try await remote.cipher.encrypt(first, from: a.media)
        _ = await remote.saveMedia(["media-" + first.id.uuidString: asset])
        let reopened = try JournalStore(folder: url)
        try await reopened.synchronize(with: remote)
        let all = try await reopened.days()
        let reads = await remote.offsets
        XCTAssertEqual(all.count, 71)
        XCTAssertEqual(prior, reads)
        XCTAssertEqual(try reopened.media.load(first), Data([5, 9]))
        XCTAssertEqual(try db.stagedMediaIDs(), [])
    }

    func testInvalidSnapshotRollsBackItsEntirePageAndRetriesOnlyThatPage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder()
        try await store.enableTestFolder()
        let blocked = JournalEntry(day: Day("2026-06-14")!, passages: [Sample.note("同页")])
        let healthy = JournalEntry(day: Day("2026-06-15")!, passages: [Sample.note("另一页")])
        try await folder.seedDamagedPage(containing: blocked)
        try await folder.seed(healthy, id: "entry-ok")
        for reader in [store, try JournalStore(folder: root)] {
            do { try await reader.synchronize(with: folder); XCTFail() } catch JournalFailure.invalid {}
            let days = try await reader.days()
            XCTAssertEqual(days, [healthy.day])
            let db = try JournalDatabase(folder: root)
            XCTAssertEqual(try db.knownPages(), ["00000001"])
            XCTAssertEqual(try db.query("SELECT 1 FROM folder_heads"), 1)
            XCTAssertEqual(try db.query("SELECT 1 FROM folder_sources"), 1)
            XCTAssertTrue(try db.stagedDays().isEmpty)
        }
        let offsets = await folder.offsets
        XCTAssertEqual(offsets, [0, 1, 0])
    }

    func testCorruptOrIncompletePageNeverChangesVisibleDays() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let folder = MemoryFolder()
        try await store.enableTestFolder()
        let original = try await store.agreement()
        let missing = MediaFile(name: "sound.m4a")
        var audio = Sample.note("声音")
        audio.blocks.append(DiaryBlock(kind: .audio, assets: [missing]))
        let entry = JournalEntry(day: Day(Sample.midday), passages: [audio])
        let proofs = [missing.id.uuidString: AttachmentProof(fileName: missing.fileName, size: 1, digest: Data(repeating: 1, count: 32))]
        try await folder.seed(entry, id: "entry-missing", proofs: proofs)
        do { try await store.synchronize(with: folder); XCTFail() } catch JournalFailure.unavailableMedia {}
        let pending = try await store.agreement()
        XCTAssertEqual(pending, original)
        let absent = try await store.days()
        XCTAssertTrue(absent.isEmpty)
        let invalid = JournalEntry(day: entry.day, passages: [audio, audio])
        try await folder.seed(invalid, id: "entry-missing", proofs: proofs)
        do { try await store.synchronize(with: folder); XCTFail() } catch JournalFailure.invalid {}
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
        let folder = MemoryFolder()
        let (_, proof) = try await folder.cipher.encrypt(pendingTransfer, from: store.media)
        let part = Passage(beganAt: Sample.midday, blocks: [DiaryBlock(kind: .photo, assets: [pendingTransfer])])
        let entry = JournalEntry(day: Day(Sample.midday), passages: [part])
        try await folder.seed(entry, id: "entry-a", proofs: [pendingTransfer.id.uuidString: proof])
        try await folder.seed(JournalEntry(day: Day(Sample.midday + 86_400)), id: "entry-b")
        try await store.enableTestFolder()
        await folder.interrupt(after: 1)
        do { try await store.synchronize(with: folder); XCTFail() } catch FolderFailure.unavailable {}
        let reopened = try JournalStore(folder: root)
        try await reopened.pruneMedia()
        XCTAssertEqual(try reopened.media.load(pendingTransfer), Data([1, 2, 3]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.media.url(for: pendingWrite).path))
        try await reopened.synchronize(with: folder)
        try await reopened.pruneMedia()
        XCTAssertEqual(try reopened.media.load(pendingTransfer), Data([1, 2, 3]))
    }
}
