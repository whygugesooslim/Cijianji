import CryptoKit
import DiaryDomain
import XCTest
@testable import Diary

private extension JournalStore {
    func reviewWhileAnotherConnectionWrites(_ local: JournalEntry, incoming: JournalEntry,
                                           cipher: SyncCipher) throws {
        let id = SyncAgreement(folderID: cipher.folderID, installation: UUID(), link: nil).objectID(for: local.day)
        let item = SyncSnapshot(entry: incoming, proofs: [:], revision: 1)
        try db.transaction { try db.stage([id: cipher.snapshot(item, id: id)], page: "0", cipher: cipher) }
        let other = try JournalDatabase(folder: folder)
        try readReviews(cipher: cipher) { pending in
            XCTAssertNil(try pending(local.day))
            try other.put(local)
        }
    }

    func pendingWriting(_ day: Day, in folder: MemoryFolder) throws -> (dirty: Bool, incoming: [JournalEntry]) {
        let dirty = try db.days(visibleOnly: false, changedOnly: true).contains(day)
        let incoming = try db.snapshots(day, cipher: folder.cipher).map(\.snapshot.entry)
        return (dirty, incoming)
    }
}

@MainActor
final class ConcurrentPassageTests: XCTestCase {
    private let t = Sample.midday
    private let day = Day(Sample.midday, zone: .gmt)
    private let legacyOwner = SyncAgreement(folderID: "A", installation: UUID(), link: nil)

    private func edited(_ original: Passage, _ text: String, at date: Date) -> Passage {
        var updated = original
        updated.blocks[0].text = text
        updated.modifiedAt = date
        return updated
    }

    private func share(_ base: Passage, from a: JournalStore, with b: JournalStore, in folder: MemoryFolder) async throws {
        try await Sample.write(a, [base])
        for store in [a, b] {
            try await store.enableTestFolder()
            try await store.synchronize(with: folder)
        }
    }

    // Keep the old wire format independent of new SyncSnapshot defaults.
    private struct Legacy: Encodable {
        let entry: JournalEntry
        let proofs: [String: AttachmentProof]
        let revision: Int64
    }

    private func publishLegacy(_ entries: [JournalEntry], revision: Int64, to folder: MemoryFolder) async throws {
        var page = [String: Data]()
        for entry in entries {
            let id = legacyOwner.objectID(for: entry.day)
            let bytes = try JSONEncoder().encode(Legacy(entry: entry, proofs: [:], revision: revision))
            page[id] = try folder.cipher.seal(bytes, id: id)
        }
        _ = try await folder.writePage(page)
    }

    func testLateDraftCanStillBeEditedOrDeletedByItsWriterAfterPeerSeals() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        for delete in [false, true] {
            for (shared, publishFirst) in [(false, false), (false, true), (true, false), (true, true)] {
                let folder = MemoryFolder()
                let stores = try (0..<3).map { _ in try JournalStore(folder: root.appending(path: UUID().uuidString)) }
                let a = stores[0], b = stores[1]
                let original = Sample.note("封存时的原页", at: t - 10)
                if shared {
                    try await share(original, from: a, with: b, in: folder)
                    try await stores[2].enableTestFolder()
                } else {
                    for store in stores { try await store.enableTestFolder() }
                }
                try await Sample.write(a, [original], at: t, mode: .seal)
                let draft = shared ? edited(original, "同一次落笔改稿", at: t + 1)
                    : Sample.note("隔着时差写下的草稿", at: t + 1)
                try await Sample.write(b, [draft], at: t + 1)
                try await b.synchronize(with: folder)
                try await a.synchronize(with: folder)
                let separate = try await a.entry(day)
                XCTAssertEqual(separate?.late, [draft])
                try await stores[2].synchronize(with: folder)
                let final = edited(draft, "窗外已经天亮", at: t + 2)
                try await Sample.write(b, delete ? [] : [final], at: t + 2)
                if publishFirst { await folder.delayNewestPageOnce() }
                try await b.synchronize(with: folder)
                let writes = await folder.puts
                try await stores[2].synchronize(with: folder)
                let afterReading = await folder.puts
                XCTAssertEqual(afterReading, writes, "只接收的第三台设备不该成为作者")
                for store in [a, b, stores[2], a] { try await store.synchronize(with: folder) }
                let expected = try await a.entry(day)
                XCTAssertEqual(expected?.passages, [original])
                XCTAssertEqual(expected?.manualSeal, t)
                XCTAssertEqual(expected?.late, delete ? [] : [final])
                XCTAssertEqual(expected?.removals[draft.id], delete ? t + 2 : nil)
                for store in stores {
                    let result = try await store.entry(day)
                    let pending = try await store.hasIncomingWriting()
                    XCTAssertEqual(result, expected)
                    XCTAssertFalse(pending)
                }
            }
        }
    }

    func testConcurrentDraftChangesKeepOriginalEvenWhenItSharesAnID() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        enum Rival: CaseIterable { case earlierDeletion, laterDeletion, edit }
        for (rival, shared) in Rival.allCases.flatMap({ [($0, false), ($0, true)] }) {
            let folder = MemoryFolder()
            let stores = try (0..<4).map { _ in try JournalStore(folder: root.appending(path: UUID().uuidString)) }
            let a = stores[0], b = stores[1], c = stores[2]
            var base = Sample.note("未封的另一次落笔")
            if shared {
                let original = MediaFile(name: "两页同图.jpg")
                try a.media.save(Data([1, 7, 9]), as: original)
                base.blocks.append(DiaryBlock(kind: .photo, assets: [original]))
            }
            try await share(base, from: a, with: b, in: folder)
            for store in stores.suffix(2) { try await store.enableTestFolder() }
            if shared { try await c.synchronize(with: folder) }
            let original = shared ? base : Sample.note("原页", at: t - 20)
            let frozen = try await Sample.write(c, [original], at: shared ? t + 0.5 : t - 10, mode: .seal)
            if !shared, rival == .edit {
                // C has already shelved the base. Neither writer has seen C.
                let index = await folder.inventory().pages.count
                try await c.synchronize(with: folder)
                await folder.setPages(missing: index)
            }
            let photo = MediaFile(name: "山中.jpg"), bytes = Data([12, 15, 24])
            try b.media.save(bytes, as: photo)
            var edit = edited(base, "雾散了", at: t + 2)
            edit.blocks.append(DiaryBlock(kind: .photo, text: "远山", assets: [photo]))
            let other = rival == .edit ? [edited(base, "山路弯弯", at: t + 1)] : []
            let first = rival != .laterDeletion
            let competing = try await Sample.write(a, other, at: first ? t + 1 : t + 3)
            let changed = try await Sample.write(b, [edit], at: t + 2)
            let index = await folder.inventory().pages.count
            try await (first ? a : b).synchronize(with: folder)
            if shared {
                // C has already accepted one change beside its frozen copy.
                // Hide both publications until the other edit is uploaded.
                try await c.synchronize(with: folder)
                await folder.setPages(missing: index)
            }
            let local = try await c.entry(day)
            await folder.delayNewestPageOnce()
            try await (first ? b : a).synchronize(with: folder)
            await folder.setPages()
            let incoming = shared ? [first ? changed : competing] : [competing, changed]
            try await expectConflict(c, in: folder, keeping: local, waitingFor: incoming, dirty: !shared && rival != .edit)
            let review = try await c.review(day, cipher: folder.cipher)
            XCTAssertTrue(review.canKeepAll)
            XCTAssertEqual(review.includesDeletion(in: competing), rival != .edit)
            XCTAssertFalse(review.includesDeletion(in: changed))
            try await c.keepAll(review, with: folder, cipher: folder.cipher)
            let kept = try await c.entry(day)
            XCTAssertEqual(kept?.passages, frozen.passages)
            XCTAssertEqual(kept?.fixedIDs, frozen.fixedIDs)
            XCTAssertEqual(kept?.manualSeal, frozen.manualSeal)
            let late = try XCTUnwrap(kept?.late)
            XCTAssertEqual(late.map(\.plainText).sorted(), (other + [edit]).map(\.plainText).sorted())
            XCTAssertTrue(late.contains(edit))
            XCTAssertEqual(kept?.unsealedLate, Set(late.map(\.id)))
            for store in [c, a, b, stores[3], c] {
                try await store.synchronize(with: folder)
                let value = try await store.entry(day)
                XCTAssertEqual(value, kept)
                XCTAssertEqual(try store.media.load(photo), bytes)
            }
        }
    }

    func testSnapshotRoundTripRequiresDeletionClock() throws {
        let cipher = SyncCipher(folderID: "A"), id = legacyOwner.objectID(for: day)
        let base = Sample.note("保留这段"), removed = UUID()
        let entry = JournalEntry(day: day, passages: [base], removals: [removed: t + 1])
        var snapshot = SyncSnapshot(entry: entry, proofs: [:], revision: 2)
        snapshot.clocks = [base.id: [id: 1], removed: [id: 2]]
        let bytes = try cipher.snapshot(snapshot, id: id)
        XCTAssertEqual(try cipher.readSnapshot(bytes, id: id), snapshot)
        snapshot.clocks?[removed] = nil
        let incomplete = try cipher.seal(JSONEncoder().encode(snapshot), id: id)
        XCTAssertThrowsError(try cipher.readSnapshot(incomplete, id: id))
    }

    private func expectConflict(_ store: JournalStore, in folder: MemoryFolder, keeping local: JournalEntry?,
                                waitingFor incoming: [JournalEntry], dirty: Bool) async throws {
        do { try await store.synchronize(with: folder); XCTFail("不能静默覆盖同一段的另一份稿") }
        catch FolderFailure.writingConflict(let blocked) { XCTAssertEqual(blocked, day) }
        let visible = try await store.entry(day)
        let pending = try await store.pendingWriting(day, in: folder)
        XCTAssertEqual(visible, local)
        XCTAssertEqual(pending.dirty, dirty)
        XCTAssertEqual(pending.incoming.count, incoming.count)
        for entry in incoming { XCTAssertTrue(pending.incoming.contains(entry)) }
    }

    func testUnpublishedDrawingAndRecordingSurviveEditOrDeletionRetryAndPrune() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        for deleting in [false, true] {
            let folder = MemoryFolder(), path = root.appending(path: deleting ? "delete" : "edit")
            let access = VaultSession(.init(size: .bits256))
            let b = try JournalStore(folder: path.appending(path: "b"))
            let base = Sample.note("两台设备都读过的底稿")
            let file = deleting ? MediaFile(name: "声音.m4a", duration: 1) : MediaFile(name: "手绘.png")
            let bytes = Data(file.fileName.utf8)
            var draft = base
            draft.modifiedAt = t + 1
            draft.blocks.append(DiaryBlock(kind: deleting ? .audio : .drawing, assets: [file]))
            let local = JournalEntry(day: day, passages: [draft])
            let other = Sample.note("另一天正常到达", at: t - 86400)
            var writes = 0
            for attempt in 0...1 {
                let a = try JournalStore(folder: path.appending(path: "a"), access: access)
                if attempt == 0 {
                    try await share(base, from: a, with: b, in: folder)
                    try a.media.save(bytes, as: file)
                    try await Sample.write(a, [draft], at: t + 1)
                    if deleting {
                        let ticket = try await b.begin(day, at: t + 2, zone: .gmt)
                        try await b.remove(ticket, at: t + 2, zone: .gmt)
                    } else {
                        try await Sample.write(b, [edited(base, "异机改写", at: t + 2)], at: t + 2)
                    }
                    try await Sample.write(b, [other], at: t - 86400)
                    try await b.synchronize(with: folder)
                    writes = await folder.puts
                }
                let remote = try await b.entry(day)
                try await expectConflict(a, in: folder, keeping: local, waitingFor: [XCTUnwrap(remote)], dirty: true)
                try await a.prepareIndex()
                try await a.pruneMedia()
                XCTAssertEqual(try a.media.load(file), bytes)
                let received = try await a.entry(Day(t - 86400, zone: .gmt)), total = await folder.puts
                XCTAssertEqual(received?.passages, [other])
                XCTAssertEqual(total, writes)
            }
        }
    }

    func testPendingDeletionRetainsIncomingPhotoWhileAnotherDayUploads() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let folder = MemoryFolder(), base = Sample.note("底稿")
        try await share(base, from: a, with: b, in: folder)
        let file = MediaFile(name: "离线照片.jpg"), bytes = Data([9, 8, 7])
        var revised = base
        revised.modifiedAt = t + 1
        revised.blocks.append(DiaryBlock(kind: .photo, text: "河边", assets: [file]))
        try b.media.save(bytes, as: file)
        let remote = try await Sample.write(b, [revised], at: t + 1)
        let ticket = try await a.begin(day, at: t + 2, zone: .gmt)
        try await a.remove(ticket, at: t + 2, zone: .gmt)
        let deleted = JournalEntry(day: day, removals: [base.id: t + 2])
        let other = try await Sample.write(a, [Sample.note("仍能上传", at: t - 86400)], at: t - 86400)
        try await b.synchronize(with: folder)
        // The provider delivered the original before the competing page was reconciled.
        try a.media.save(bytes, as: file)
        try await expectConflict(a, in: folder, keeping: deleted, waitingFor: [remote], dirty: true)
        try await a.prepareIndex()
        try await a.pruneMedia()
        XCTAssertEqual(try a.media.load(file), bytes)
        try await b.synchronize(with: folder)
        let received = try await b.entry(other.day)
        XCTAssertEqual(received, other)
    }

    func testTransactionRejectsAStaleOrForeignReadBeforeWriting() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let other = try JournalDatabase(folder: root)
        let initial = try db.version
        let page = JournalEntry(day: day, passages: [Sample.note("另一连接")])
        try other.put(page)
        let current = try db.version
        for version in [initial, try other.version] {
            do { try db.transaction(ifCurrent: version) { XCTFail("不能用过期版本或其他连接的版本写入") } }
            catch JournalFailure.busy {}
        }
        try db.transaction(ifCurrent: current) { try db.put(JournalEntry(day: day, passages: [Sample.note("本机")])) }
        do { try db.transaction(ifCurrent: current) { XCTFail("本连接已更新正文") } }
        catch JournalFailure.busy {}
        XCTAssertEqual(try other.entry(day)?.passages.first?.plainText, "本机")
    }

    func testOtherConnectionWritingDuringPublicationStaysDirtyThroughAcknowledgement() async throws {
        let root = Sample.root(), folder = MemoryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JournalStore(folder: root)
        try await first.enableTestFolder()
        let base = Sample.note("早上出门")
        try await Sample.write(first, [base])
        let second = try JournalStore(folder: root)
        let date = t + 1, updated = edited(base, "早上出门，想起落了钥匙。", at: date)
        await folder.onNextSave {
            try await Sample.write(second, [updated], at: date)
        }
        do { try await first.synchronize(with: folder); XCTFail("不能替另一窗口的新稿确认上传") }
        catch JournalFailure.busy {}
        let pending = try await second.pendingWriting(day, in: folder)
        XCTAssertTrue(pending.dirty)
        try await first.synchronize(with: folder)
        let peer = try JournalStore(folder: root.appending(path: "peer"))
        try await peer.enableTestFolder()
        try await peer.synchronize(with: folder)
        let result = try await peer.entry(day)
        XCTAssertEqual(result?.passages, [updated])
    }

    func testEarlierOfflineDeletionCannotBeSilentlyReversedByALaterEditInEitherOrder() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        for deletionPublishedFirst in [true, false] {
            let folder = MemoryFolder(), base = Sample.note("改删之前")
            let path = root.appending(path: deletionPublishedFirst ? "delete-first" : "edit-first")
            let a = try JournalStore(folder: path.appending(path: "a"))
            let b = try JournalStore(folder: path.appending(path: "b"))
            try await share(base, from: a, with: b, in: folder)
            if !deletionPublishedFirst {
                // An offline round trip must not turn a later explicit deletion into a move.
                let yesterday = WritingWindow(now: t, zone: .gmt).yesterday
                for source in [day, yesterday] {
                    let moving = try await a.begin(source, at: t, zone: .gmt)
                    let remaining = try await a.move(base.id, in: moving, at: t, zone: .gmt)
                    _ = try await a.save(remaining.passages, in: moving, revision: 1, mode: .finish, at: t, zone: .gmt)
                }
            }
            let ticket = try await a.begin(day, at: t + 1, zone: .gmt)
            try await a.remove(ticket, at: t + 1, zone: .gmt)
            let deleted = JournalEntry(day: day, removals: [base.id: t + 1])
            let revised = try await Sample.write(b, [edited(base, "未见删除时改写", at: t + 2)], at: t + 2)
            if deletionPublishedFirst {
                try await a.synchronize(with: folder)
                try await expectConflict(b, in: folder, keeping: revised, waitingFor: [deleted], dirty: true)
            } else {
                try await b.synchronize(with: folder)
                try await expectConflict(a, in: folder, keeping: deleted, waitingFor: [revised], dirty: true)
            }
        }
    }

    func testBothPublishedTextEditsStayPendingOnEachReplicaAndNewReader() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder(), base = Sample.note("起初")
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let c = try JournalStore(folder: root.appending(path: "c"))
        try await share(base, from: a, with: b, in: folder)
        try await c.enableTestFolder()
        let first = try await Sample.write(a, [edited(base, "甲稿", at: t + 1)], at: t + 1)
        let second = try await Sample.write(b, [edited(base, "乙稿", at: t + 1)], at: t + 1)
        try await a.synchronize(with: folder)
        // Both writes reached the provider before either author saw the other's page.
        await folder.delayNewestPageOnce()
        try await b.synchronize(with: folder)
        try await expectConflict(a, in: folder, keeping: first, waitingFor: [second], dirty: false)
        try await expectConflict(b, in: folder, keeping: second, waitingFor: [first], dirty: false)
        try await expectConflict(c, in: folder, keeping: nil, waitingFor: [first, second], dirty: false)
        let writes = await folder.puts
        XCTAssertEqual(writes, 3)

        // Once the two authors agree, the newer page replaces the pending one.
        try await Sample.write(b, [edited(base, "甲稿", at: t + 2)], at: t + 2)
        for store in [b, a, c] {
            try await store.synchronize(with: folder)
            let result = try await store.entry(day), pending = try await store.pendingWriting(day, in: folder)
            XCTAssertEqual(result?.passages.map(\.plainText), ["甲稿"])
            XCTAssertTrue(pending.incoming.isEmpty && !pending.dirty)
        }
    }

    func testOverlappingKeepAllRespectsAnExistingEditedOrDeletedCopy() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        enum Change: CaseIterable { case unchanged, edited, deleted, rewritten }
        for change in Change.allCases {
            let folder = MemoryFolder(), base = Sample.note("底稿")
            let a = try JournalStore(folder: root.appending(path: UUID().uuidString))
            let b = try JournalStore(folder: root.appending(path: UUID().uuidString))
            let c = try JournalStore(folder: root.appending(path: UUID().uuidString))
            try await share(base, from: a, with: b, in: folder)
            try await c.enableTestFolder()
            try await c.synchronize(with: folder)
            let first = try await Sample.write(a, [edited(base, "甲", at: t + 1)], at: t + 1)
            let second = try await Sample.write(b, [edited(base, "乙", at: t + 2)], at: t + 2)
            let third = try await Sample.write(c, [edited(base, "丙", at: t + 3)], at: t + 3)
            try await b.synchronize(with: folder)
            for (store, local) in [(a, first), (c, third)] {
                try await expectConflict(store, in: folder, keeping: local, waitingFor: [second], dirty: true)
                let review = try await store.review(day, cipher: folder.cipher)
                try await store.keepAll(review, with: folder, cipher: folder.cipher)
            }
            guard var left = try await a.entry(day), var right = try await c.entry(day) else { return XCTFail() }
            XCTAssertEqual(left.passages.first { $0.id == base.id }, second.passages.first)
            XCTAssertEqual(right.passages.first { $0.id == base.id }, third.passages.first)
            let firstCopy = try XCTUnwrap(left.passages.first { $0.id != base.id })
            let index = try XCTUnwrap(right.passages.firstIndex { $0.id != base.id })
            XCTAssertEqual(firstCopy.plainText, "甲")
            XCTAssertEqual(right.passages[index].plainText, "乙")
            if change == .rewritten {
                // Same signature as before, but this edit is newer than A's confirmation.
                let main = try XCTUnwrap(left.passages.firstIndex { $0.id == base.id })
                for (stamp, text) in [(t + 2.5, "另写"), (t + 2.8, "乙")] {
                    var parts = left.passages
                    parts[main] = edited(parts[main], text, at: stamp)
                    left = try await Sample.write(a, parts, at: stamp)
                }
            }
            if change != .unchanged {
                var parts = right.passages
                if change == .edited {
                    parts[index] = edited(parts[index], "乙改稿", at: t + 4)
                    parts.append(Sample.note("乙", at: t + 4))
                } else { parts.remove(at: index) }
                right = try await Sample.write(c, parts, at: t + 4)
            }

            // Neither author saw the other's resolution before publishing.
            try await a.synchronize(with: folder)
            await folder.delayNewestPageOnce()
            try await c.synchronize(with: folder)
            if change == .rewritten {
                try await Sample.write(a, [Sample.note("照常同步", at: t - 86400)], at: t - 86400)
            }
            let expected = ([firstCopy] + right.passages).sorted { $0.id < $1.id }
            var confirmed = [JournalEntry]()
            for (store, local, peer) in [(a, left, right), (c, right, left)] {
                try await expectConflict(store, in: folder, keeping: local, waitingFor: [peer], dirty: false)
                let review = try await store.review(day, cipher: folder.cipher)
                XCTAssertEqual(review.local, local)
                XCTAssertEqual(review.incoming, [peer])
                if change == .rewritten {
                    XCTAssertFalse(review.canKeepAll)
                    do { try await store.keepAll(review, with: folder, cipher: folder.cipher); XCTFail() }
                    catch FolderFailure.writingConflict(let blocked) { XCTAssertEqual(blocked, day) }
                    continue
                }
                XCTAssertTrue(review.canKeepAll)
                try await store.keepAll(review, with: folder, cipher: folder.cipher)
                let entry = try await store.entry(day)
                let kept = try XCTUnwrap(entry)
                XCTAssertEqual(kept.passages.sorted { $0.id < $1.id }, expected)
                XCTAssertTrue(kept.late.isEmpty)
                XCTAssertEqual(kept.removals, right.removals)
                confirmed.append(kept)
            }
            if change == .rewritten {
                let waiting = try await a.conflictDays(cipher: folder.cipher)
                let previous = try await c.entry(Day(t - 86400, zone: .gmt))
                XCTAssertEqual(waiting, [day])
                XCTAssertEqual(previous?.passages.first?.plainText, "照常同步")
                let backup = try await a.backup(password: "核对期间")
                defer { backup.discard() }
                let fresh = try JournalStore(folder: root.appending(path: "恢复"))
                let report = try await fresh.restore(backup.file, password: "核对期间")
                let restored = try await fresh.entry(day)
                XCTAssertEqual(report.added, 2)
                XCTAssertEqual(restored?.passages, left.passages)
                let pending = try await a.pendingWriting(day, in: folder)
                XCTAssertEqual(pending.incoming, [right])

                // A real edit gives the review new evidence. Retrying the
                // unchanged versions alone must not discard either draft.
                var parts = left.passages
                let main = try XCTUnwrap(parts.firstIndex { $0.id == base.id })
                parts[main] = edited(parts[main], "乙后来补写", at: t + 6)
                let revised = try await Sample.write(a, parts, at: t + 6)
                try await expectConflict(a, in: folder, keeping: revised, waitingFor: [right], dirty: true)
                let ready = try await a.review(day, cipher: folder.cipher)
                XCTAssertTrue(ready.canKeepAll)
                try await a.keepAll(ready, with: folder, cipher: folder.cipher)
                for store in [a, c, b] {
                    try await store.synchronize(with: folder)
                    let copy = try await store.entry(day)
                    XCTAssertEqual(copy?.passages.map(\.plainText).sorted(), ["甲", "乙后来补写", "丙"].sorted())
                    XCTAssertEqual(copy?.removals, right.removals)
                }
                continue
            }
            XCTAssertEqual(confirmed[0], confirmed[1])
            for store in [a, c, b, a, c] {
                try await store.synchronize(with: folder)
                let replayed = try await store.entry(day)
                XCTAssertEqual(replayed, confirmed[0])
            }
        }
    }

    func testThirdWriterCanBringBackAPhotoAfterTwoDraftsWereKept() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        for sealed in [false, true] {
            let path = root.appending(path: UUID().uuidString), folder = MemoryFolder()
            let a = try JournalStore(folder: path.appending(path: "a"))
            let b = try JournalStore(folder: path.appending(path: "b"))
            let cPath = path.appending(path: "c")
            let file = MediaFile(name: "同一张照片.jpg"), bytes = Data([8, 1, 7])
            try a.media.save(bytes, as: file)
            var base = Sample.note("起初")
            base.blocks.append(DiaryBlock(kind: .photo, text: "桥", assets: [file]))
            try await share(base, from: a, with: b, in: folder)
            let third: JournalEntry
            do {
                let c = try JournalStore(folder: cPath)
                try await c.enableTestFolder()
                try await c.synchronize(with: folder)
                let draft = edited(base, "丙", at: t + (sealed ? 1.5 : 3))
                third = try await Sample.write(c, [draft], at: t + 3, mode: sealed ? .seal : .finish)
                try await c.synchronize(with: folder)
            }
            // Only the third writer can see its new page while the first two keep both edits.
            await folder.setPages(missing: 1)
            let first = try await Sample.write(a, [edited(base, "甲", at: t + 1)], at: t + 1)
            var removed = edited(base, "乙", at: t + 2)
            removed.blocks.removeLast()
            let second = try await Sample.write(b, [removed], at: t + 2)
            try await a.synchronize(with: folder)
            await folder.delayNewestPageOnce()
            try await b.synchronize(with: folder)
            try await expectConflict(a, in: folder, keeping: first, waitingFor: [second], dirty: false)
            let review = try await a.review(day, cipher: folder.cipher)
            try await a.keepAll(review, with: folder, cipher: folder.cipher)
            let saved = try await a.entry(day)
            let pair = try XCTUnwrap(saved)
            XCTAssertEqual(pair.media, [file])
            // Both independent confirmations can reuse the photo ID omitted by the winning edit.
            try await expectConflict(b, in: folder, keeping: second, waitingFor: [first], dirty: false)
            let other = try await b.review(day, cipher: folder.cipher)
            try await b.keepAll(other, with: folder, cipher: folder.cipher)
            let kept = try await b.entry(day)
            XCTAssertEqual(kept, pair)
            XCTAssertEqual(kept?.passages.first { $0.id != base.id }?.media, [file])
            try await b.synchronize(with: folder)
            try await a.synchronize(with: folder)
            let reconciled = try await a.entry(day)
            XCTAssertEqual(reconciled, pair)
            XCTAssertEqual(reconciled?.passages.count, 2)
            let previous = try await Sample.write(a, [Sample.note("昨天", at: t - 86400)], at: t - 86400)
            try await a.synchronize(with: folder)
            await folder.setPages()
            try await expectConflict(a, in: folder, keeping: pair, waitingFor: [third], dirty: false)
            let pending = try await a.review(day, cipher: folder.cipher)
            XCTAssertTrue(pending.canKeepAll)
            let earlier: JournalEntry
            do {
                let c = try JournalStore(folder: cPath)
                earlier = try await Sample.write(c, [Sample.note("前天", at: t - 172800)], at: t - 172800)
                do { try await c.synchronize(with: folder); XCTFail() }
                catch FolderFailure.writingConflict(let blocked) { XCTAssertEqual(blocked, day) }
                let received = try await c.entry(previous.day)
                XCTAssertEqual(received, previous)
                let dirty = try await c.pendingWriting(earlier.day, in: folder)
                XCTAssertFalse(dirty.dirty)
            }
            let c = try JournalStore(folder: cPath)
            let conflict = try await c.review(day, cipher: folder.cipher)
            XCTAssertTrue(conflict.canKeepAll)
            try await c.keepAll(conflict, with: folder, cipher: folder.cipher)
            let final = try await c.entry(day)
            let result = try XCTUnwrap(final)
            XCTAssertEqual((result.passages + result.late).map { $0.blocks[0].text }.sorted(), ["甲", "乙", "丙"].sorted())
            if sealed {
                XCTAssertEqual(result.passages.first { $0.id == base.id }, third.passages.first)
                XCTAssertEqual(result.fixedIDs, third.fixedIDs)
                XCTAssertEqual(result.late, [removed])
                XCTAssertEqual(result.unsealedLate, [base.id])
            }
            XCTAssertEqual(Set(result.media.map(\.id)).count, 2)
            if !sealed {
                // A second confirmation before either publication must choose the same copies.
                try await expectConflict(a, in: folder, keeping: pair, waitingFor: [third], dirty: false)
                let refreshed = try await a.review(day, cipher: folder.cipher)
                try await a.keepAll(refreshed, with: folder, cipher: folder.cipher)
                let independent = try await a.entry(day)
                XCTAssertEqual(independent, result)
            }
            try await c.synchronize(with: folder)
            let published = await folder.puts
            for store in [a, b, c, a] {
                try await store.synchronize(with: folder)
                try await store.prepareIndex()
                try await store.pruneMedia()
                let copy = try await store.entry(day), other = try await store.entry(earlier.day)
                XCTAssertEqual(copy, result)
                XCTAssertEqual(other, earlier)
                for photo in result.media { XCTAssertEqual(try store.media.load(photo), bytes) }
            }
            let replayed = await folder.puts
            XCTAssertEqual(replayed, published)
        }
    }

    func testLegacyDeletionCanRemoveObservedWritingButNotAnUnpublishedOriginal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root), folder = MemoryFolder()
        let base = Sample.note("旧版首稿"), untouched = Sample.note("旧版另一篇", at: t - 86400)
        let yesterday = Day(t - 86400, zone: .gmt)
        try await publishLegacy([JournalEntry(day: day, passages: [base]),
                                 JournalEntry(day: yesterday, passages: [untouched])], revision: 1, to: folder)
        try await store.enableTestFolder()
        try await store.synchronize(with: folder)
        let file = MediaFile(name: "本机独有.png"), bytes = Data([1, 8, 2])
        var draft = base
        draft.modifiedAt = t + 1
        draft.blocks.append(DiaryBlock(kind: .drawing, assets: [file]))
        try store.media.save(bytes, as: file)
        let local = try await Sample.write(store, [draft], at: t + 1)

        let conflicting = JournalEntry(day: day, removals: [base.id: t + 2])
        let ordinary = JournalEntry(day: yesterday, removals: [untouched.id: t + 2])
        try await publishLegacy([conflicting, ordinary], revision: 2, to: folder)
        try await expectConflict(store, in: folder, keeping: local, waitingFor: [conflicting], dirty: true)
        try await store.prepareIndex()
        try await store.pruneMedia()
        XCTAssertEqual(try store.media.load(file), bytes)
        let removed = try await store.entry(yesterday)
        XCTAssertEqual(removed, ordinary)
    }

    func testUpgradedLibraryAcceptsLegacyDeletionOfAcknowledgedUneditedWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder(), base = Sample.note("原地升级前确认的旧稿")
        try await publishLegacy([JournalEntry(day: day, passages: [base])], revision: 1, to: folder)
        do {
            let installed = try JournalStore(folder: root)
            try await installed.enableTestFolder()
            try await installed.synchronize(with: folder)
        }
        do {
            // A 1.14.8 installation knows the page and owns a clean local day, without per-passage clocks.
            let db = try JournalDatabase(folder: root)
            XCTAssertEqual(try db.knownPages().count, 1)
            XCTAssertTrue(try db.days(visibleOnly: false, changedOnly: true).isEmpty)
            try db.execute("DELETE FROM meta WHERE key GLOB 'folder.history.*'")
        }
        let deleted = JournalEntry(day: day, removals: [base.id: t + 1])
        try await publishLegacy([deleted], revision: 2, to: folder)
        let upgraded = try JournalStore(folder: root)
        try await upgraded.synchronize(with: folder)
        let result = try await upgraded.entry(day)
        XCTAssertEqual(result, deleted)
    }

    func testIndependentEditsIdenticalWritingAndObservedDeletionFromLegacyPage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MemoryFolder(), x = Sample.note("首段"), y = Sample.note("次段", at: t + 1)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let c = try JournalStore(folder: root.appending(path: "c"))
        try await publishLegacy([JournalEntry(day: day, passages: [x, y])], revision: 1, to: folder)
        for store in [a, b, c] { try await store.enableTestFolder() }
        for store in [a, b] { try await store.synchronize(with: folder) }
        let first = edited(x, "甲修改首段", at: t + 2), second = edited(y, "乙修改次段", at: t + 3)
        try await Sample.write(a, [first, y], at: t + 2)
        try await Sample.write(b, [x, second], at: t + 3)
        for store in [a, b, a, c] { try await store.synchronize(with: folder) }
        for store in [a, b, c] {
            let joined = try await store.entry(day)
            XCTAssertEqual(joined?.passages, [first, second])
        }

        let same = edited(first, "两边改成一样", at: t + 4)
        try await Sample.write(a, [same, second], at: t + 4)
        try await Sample.write(b, [edited(same, same.plainText, at: t + 5), second], at: t + 5)
        for store in [a, b, a] { try await store.synchronize(with: folder) }
        let final = edited(same, "读到上一版后再改", at: t + 6)
        try await Sample.write(b, [final, second], at: t + 6)
        for store in [b, a, c] {
            try await store.synchronize(with: folder)
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [final, second])
        }
        let ticket = try await a.begin(day, at: t + 7, zone: .gmt)
        try await a.remove(ticket, at: t + 7, zone: .gmt)
        for store in [a, b, c] {
            try await store.synchronize(with: folder)
            let result = try await store.entry(day)
            XCTAssertEqual(result?.removals, [x.id: t + 7, y.id: t + 7])
            XCTAssertEqual(result?.isEmpty, true)
        }
    }

    func testKeepAllPreservesConcurrentEditsAndRestoresSharedMedia() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let path = root.appending(path: "c"), access = VaultSession(.init(size: .bits256))
        let folder = MemoryFolder()
        let photo = MediaFile(name: "共同的照片.jpg"), audio = MediaFile(name: "新录音.m4a", duration: 2)
        let image = Data(repeating: 0xAF, count: FileFrames.chunk + 3), sound = Data([8, 9, 10])
        var base = Sample.note("已被两边改过的底稿")
        base.city = "苏州"
        base.offsetSeconds = 28800
        base.blocks.append(DiaryBlock(kind: .photo, text: "桥", assets: [photo]))
        var left = edited(base, "甲稿", at: t + 1), right = edited(base, "乙稿", at: t + 2)
        left.blocks[0].styles = [TextRun(start: 0, length: 1, bold: true)]
        left.blocks[1].text = "雨里的桥"
        right.blocks.append(DiaryBlock(kind: .audio, assets: [audio]))
        do {
            let c = try JournalStore(folder: path, access: access)
            try c.media.save(image, as: photo)
            try await share(base, from: c, with: a, in: folder)
            try await b.enableTestFolder()
            try await b.synchronize(with: folder)
            let first = try await Sample.write(a, [left], at: t + 1)
            try b.media.save(sound, as: audio)
            let second = try await Sample.write(b, [right], at: t + 2)
            try await a.synchronize(with: folder)
            await folder.delayNewestPageOnce()
            try await b.synchronize(with: folder)
            try await expectConflict(c, in: folder, keeping: JournalEntry(day: day, passages: [base]),
                                     waitingFor: [first, second], dirty: false)
        }

        let c = try JournalStore(folder: path, access: access)
        let days = try await c.conflictDays(cipher: folder.cipher)
        XCTAssertEqual(days, [day])
        let review = try await c.review(day, cipher: folder.cipher)
        XCTAssertTrue(review.canKeepAll)
        XCTAssertEqual(review.local?.passages, [base])
        XCTAssertEqual(review.incoming.flatMap(\.passages).sorted { $0.revision < $1.revision }, [left, right])
        let name = "media-" + audio.id.uuidString
        let available = await folder.fetchMedia([name: 0])
        let original = try XCTUnwrap(available[name]).get()
        await folder.removeMedia(audio)
        do { try await c.keepAll(review, with: folder, cipher: folder.cipher); XCTFail("缺件时不能提交") }
        catch JournalFailure.unavailableMedia {}
        let pending = try await c.pendingWriting(day, in: folder)
        XCTAssertEqual(pending.incoming.count, 2)
        _ = await folder.saveMedia([name: original])
        try c.media.save(Data(repeating: 0xBA, count: image.count), as: photo)
        do { try await c.keepAll(review, with: folder, cipher: folder.cipher); XCTFail("等长损坏原件不能通过") }
        catch JournalFailure.invalid {}
        try c.media.save(image, as: photo)
        try await c.keepAll(review, with: folder, cipher: folder.cipher)
        let stored = try await c.entry(day)
        let result = try XCTUnwrap(stored)
        try result.validate()
        XCTAssertEqual(result.passages.count, 2)
        XCTAssertEqual(result.media.count, 3)
        XCTAssertEqual(result.passages.first { $0.id == base.id }, right)
        let extra = try XCTUnwrap(result.passages.first { $0.id != base.id })
        XCTAssertEqual(extra.signature, left.signature)
        XCTAssertEqual(extra.modifiedAt, left.modifiedAt)
        XCTAssertEqual(extra.blocks.map(\.text), left.blocks.map(\.text))
        XCTAssertEqual(extra.blocks[0].styles, left.blocks[0].styles)
        XCTAssertTrue(extra.media[0].id != photo.id)

        try await c.synchronize(with: folder)
        let plan = try await c.agreement()
        let owner = try XCTUnwrap(plan).objectID(for: day)
        let pages = await folder.inventory().pages
        let last = try await folder.readPage(XCTUnwrap(pages.max()))
        let snapshot = try folder.cipher.readSnapshot(XCTUnwrap(last[owner]), id: owner)
        XCTAssertEqual(snapshot.entry, result)
        XCTAssertEqual(snapshot.proofs.count, 3)
        for file in result.media {
            XCTAssertEqual(snapshot.proofs[file.id.uuidString], try c.media.proof(file.fileName))
        }
        for store in [a, b, c] {
            try await store.synchronize(with: folder)
            try await store.prepareIndex()
            try await store.pruneMedia()
            let copy = try await store.entry(day)
            XCTAssertEqual(copy, result)
            for file in result.media {
                XCTAssertEqual(try store.media.load(file), file.id == audio.id ? sound : image)
            }
        }
        let archive = try await c.backup(password: "隔离备份")
        defer { archive.discard() }
        let fresh = try JournalStore(folder: root.appending(path: "restored"), access: VaultSession(.init(size: .bits256)))
        let report = try await fresh.restore(archive.file, password: "隔离备份")
        XCTAssertEqual(report.added, 1)
        let received = try await fresh.entry(day)
        XCTAssertEqual(received?.passages, result.passages)
        for file in result.media {
            XCTAssertEqual(try fresh.media.load(file), file.id == audio.id ? sound : image)
        }
    }

    func testEmptyReviewCannotHideAnEditCommittedByAnotherConnection() async throws {
        let root = Sample.root(), folder = MemoryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        try await store.enableTestFolder()
        let base = Sample.note("底稿")
        let peer = JournalEntry(day: day, passages: [edited(base, "另一端", at: t + 1)])
        let local = JournalEntry(day: day, passages: [edited(base, "本机", at: t + 2)])
        do {
            try await store.reviewWhileAnotherConnectionWrites(local, incoming: peer, cipher: folder.cipher)
            XCTFail("无冲突也要在返回前复查")
        } catch FolderFailure.reviewChanged {}
        let conflicts = try await store.conflictDays(cipher: folder.cipher)
        XCTAssertEqual(conflicts, [day])
        let review = try await store.review(day, cipher: folder.cipher)
        XCTAssertEqual(review.local, local)
        XCTAssertEqual(review.incoming, [peer])
    }

    func testKeepAllChecksAccessVersionsAndPendingPages() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), access = VaultSession(key)
        let a = try JournalStore(folder: root.appending(path: "a"), access: access)
        let b = try JournalStore(folder: root.appending(path: "b"))
        let folder = MemoryFolder(), base = Sample.note("原稿")
        try await share(base, from: a, with: b, in: folder)
        let local = try await Sample.write(a, [edited(base, "独有", at: t + 1)], at: t + 1)
        let other = try await Sample.write(b, [edited(base, "异稿", at: t + 2)], at: t + 2)
        try await b.synchronize(with: folder)
        try await expectConflict(a, in: folder, keeping: local, waitingFor: [other], dirty: true)
        let stale = try await a.review(day, cipher: folder.cipher)
        do { try await a.keepAll(stale, with: folder, cipher: SyncCipher(folderID: "A")); XCTFail("密钥不符") }
        catch FolderFailure.invalidObject {}
        await folder.interrupt(after: 1) // Listed, but no longer readable through the provider.
        do { try await a.keepAll(stale, with: folder, cipher: folder.cipher); XCTFail("须能重新核实来稿") }
        catch FolderFailure.unavailable {}
        access.lock()
        access.activate(key)
        do { try await a.keepAll(stale, with: folder, cipher: folder.cipher); XCTFail("上锁前的核对已失效") }
        catch FolderFailure.reviewChanged {}

        let writer = try JournalStore(folder: root.appending(path: "a"), access: VaultSession(key))
        let reviewed = try await a.review(day, cipher: folder.cipher)
        let date = t - 86400
        await folder.onVerificationAfterReading {
            try await Sample.write(writer, [Sample.note("另外一天", at: date)], at: date)
        }
        do { try await a.keepAll(reviewed, with: folder, cipher: folder.cipher); XCTFail("原件核对后库已变化") }
        catch FolderFailure.reviewChanged {}
        let stillPending = try await a.pendingWriting(day, in: folder)
        XCTAssertEqual(stillPending.incoming, [other])
        XCTAssertTrue(stillPending.dirty)
        let unchanged = try await a.entry(day)
        XCTAssertEqual(unchanged, local)

        let beforeEdit = try await a.review(day, cipher: folder.cipher)
        let newer = try await Sample.write(a, [edited(base, "核对时又写了一句", at: t + 3)], at: t + 3)
        do { try await a.keepAll(beforeEdit, with: folder, cipher: folder.cipher); XCTFail("本机稿已改") }
        catch FolderFailure.reviewChanged {}
        let beforeArrival = try await a.review(day, cipher: folder.cipher)
        let latest = try await Sample.write(b, [edited(base, "来稿也有更新", at: t + 4)], at: t + 4)
        try await b.synchronize(with: folder)
        do { try await a.keepAll(beforeArrival, with: folder, cipher: folder.cipher); XCTFail("目录有新页") }
        catch FolderFailure.reviewChanged {}
        try await expectConflict(a, in: folder, keeping: newer, waitingFor: [latest], dirty: true)
        do { try await a.keepAll(beforeArrival, with: folder, cipher: folder.cipher); XCTFail("来稿已换") }
        catch FolderFailure.reviewChanged {}
        let remaining = try await a.pendingWriting(day, in: folder)
        XCTAssertEqual(remaining.incoming, [latest])
    }

    func testInterruptedKeepAllReleasesCopiedMediaForCleanupByAnotherConnection() async throws {
        let root = Sample.root(), folder = MemoryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "a")
        let a = try JournalStore(folder: path)
        let b = try JournalStore(folder: root.appending(path: "b"))
        let photo = MediaFile(name: "共同的照片.jpg"), bytes = Data([1, 2, 3])
        var base = Sample.note("底稿")
        base.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        try a.media.save(bytes, as: photo)
        try await share(base, from: a, with: b, in: folder)
        let local = try await Sample.write(a, [edited(base, "本机", at: t + 1)], at: t + 1)
        let other = try await Sample.write(b, [edited(base, "异稿", at: t + 2)], at: t + 2)
        try await b.synchronize(with: folder)
        try await expectConflict(a, in: folder, keeping: local, waitingFor: [other], dirty: true)

        let writer = try JournalStore(folder: path)
        let review = try await a.review(day, cipher: folder.cipher)
        let unused = MediaFile(name: "放弃的照片.jpg"), date = t - 86400
        await folder.onVerificationAfterReading {
            XCTAssertEqual(try writer.media.storedFiles().count, 2, "保留各稿已复制共同的照片")
            try writer.media.save(Data([9]), as: unused)
            try await Sample.write(writer, [Sample.note("另外一天", at: date)], at: date)
        }
        do { try await a.keepAll(review, with: folder, cipher: folder.cipher); XCTFail("复制后库已变化") }
        catch FolderFailure.reviewChanged {}

        XCTAssertFalse(try writer.media.isMissing(unused.fileName))
        try await writer.prepareIndex()
        try await writer.pruneMedia()
        XCTAssertTrue(try writer.media.isMissing(unused.fileName))
        XCTAssertEqual(try a.media.load(photo), bytes)
        let retry = try await a.review(day, cipher: folder.cipher)
        await folder.onVerificationAfterReading {
            XCTAssertEqual(try writer.media.storedFiles().count, 2)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let cancelled = Task { try await a.keepAll(retry, with: folder, cipher: folder.cipher) }
        do { try await cancelled.value; XCTFail("取消后不能交稿") } catch is CancellationError {}
        try await writer.pruneMedia()
        XCTAssertEqual(try writer.media.storedFiles().map(\.lastPathComponent), [photo.fileName])
        let pending = try await a.pendingWriting(day, in: folder)
        XCTAssertEqual(pending.incoming, [other])
    }

    func testKeepAllPreservesDeletionIntentAndRechecksLateWriting() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let c = try JournalStore(folder: root.appending(path: "c"))
        let folder = MemoryFolder(), x = Sample.note("底稿"), y = Sample.note("确认删除", at: t + 1)
        try await Sample.write(a, [x, y], at: t + 1)
        for store in [a, b, c] {
            try await store.enableTestFolder()
            try await store.synchronize(with: folder)
        }
        try await Sample.write(a, [x], at: t + 2)
        for store in [a, b, c] { try await store.synchronize(with: folder) }
        let local = try await Sample.write(a, [edited(x, "甲改写", at: t + 3)], at: t + 3)
        let ticket = try await b.begin(day, at: t + 4, zone: .gmt)
        try await b.remove(ticket, at: t + 4, zone: .gmt)
        let removed = try await b.entry(day)
        let late = try await Sample.write(c, [edited(x, "丙迟到", at: t + 5)], at: t + 5)
        try await b.synchronize(with: folder)
        try await expectConflict(a, in: folder, keeping: local, waitingFor: [XCTUnwrap(removed)], dirty: true)
        let first = try await a.review(day, cipher: folder.cipher)
        try await a.keepAll(first, with: folder, cipher: folder.cipher)
        for store in [a, b] {
            try await store.synchronize(with: folder)
            let visible = try await store.entry(day)
            XCTAssertEqual(visible?.passages, local.passages)
            XCTAssertEqual(visible?.removals, [y.id: t + 2])
        }
        do { try await c.synchronize(with: folder); XCTFail("核对时未见的第三稿须单独确认") }
        catch FolderFailure.writingConflict(let pending) { XCTAssertEqual(pending, day) }
        let another = try await c.review(day, cipher: folder.cipher)
        XCTAssertEqual(another.local, late)
        try await c.keepAll(another, with: folder, cipher: folder.cipher)
        for store in [c, a, b] {
            try await store.synchronize(with: folder)
            let entry = try await store.entry(day)
            XCTAssertEqual(entry?.passages.map(\.plainText).sorted(), ["甲改写", "丙迟到"].sorted())
            XCTAssertEqual(entry?.removals, [y.id: t + 2])
        }
    }
}
