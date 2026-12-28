import CryptoKit
import DiaryDomain
import SQLCipher
import XCTest
@testable import Diary

actor MemorySecrets: SyncSecrets {
    private var keys = [String: SyncCipher]()
    private var interruptSave = false
    private var interruptLoad = false
    func interruptDuringLoad() { interruptLoad = true }
    private(set) var loads = 0
    func interruptAfterSaving() { interruptSave = true }
    func load(_ folderID: String) -> SyncCipher? {
        loads += 1
        if interruptLoad {
            interruptLoad = false
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return keys[folderID]
    }
    func save(_ cipher: SyncCipher) {
        keys[cipher.folderID] = cipher
        if interruptSave {
            interruptSave = false
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    func savedFolders() -> Set<String> { Set(keys.keys) }
    func remove(_ folderID: String) { keys[folderID] = nil }
}

private actor ArchiveBeforePage: SyncRepository {
    let vault: FolderVault
    let archive: @Sendable () async throws -> Void

    init(_ vault: FolderVault, archive: @escaping @Sendable () async throws -> Void) {
        self.vault = vault
        self.archive = archive
    }

    func verify(_ cipher: SyncCipher) async throws { try await vault.verify(cipher) }
    func inventory() async throws -> SyncInventory { try await vault.inventory() }
    func readPage(_ id: String) async throws -> [String: Data] { try await vault.readPage(id) }
    func writePage(_ records: [String: Data]) async throws -> String {
        try await archive()
        return try await vault.writePage(records)
    }
    func saveMedia(_ files: [String: SyncAsset]) async throws -> SyncResults<Void> {
        try await vault.saveMedia(files)
    }
    func fetchMedia(_ ids: [String: UInt64]) async throws -> SyncResults<SyncAsset> {
        try await vault.fetchMedia(ids)
    }
}

@MainActor
final class FolderSyncTests: XCTestCase {
    let fm = FileManager.default

    func makeFolder(_ root: URL, name: String = "共享目录") throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func create(_ url: URL, using sync: FolderSync) async throws -> SyncCipher {
        sync.active = true
        await sync.select(url, for: .create)
        let pairing = try XCTUnwrap(sync.pairing, sync.message ?? "")
        let cipher = try XCTUnwrap(pairing.creating)
        try await sync.confirm(pairing, input: cipher.groups[pairing.challenge])
        XCTAssertTrue(sync.enabled)
        XCTAssertNil(sync.pairing)
        return cipher
    }

    func join(_ url: URL, using sync: FolderSync, secret: SyncCipher) async throws {
        sync.active = true
        await sync.select(url, for: .join)
        let pairing = try XCTUnwrap(sync.pairing, sync.message ?? "")
        XCTAssertNil(pairing.creating)
        try await sync.confirm(pairing, input: secret.groups.joined(separator: " "))
    }

    func run(_ sync: FolderSync, manual: Bool = false, line: UInt = #line) async throws {
        await sync.update(manual: manual) {}
        XCTAssertNil(sync.message, line: line)
        XCTAssertNotNil(sync.lastCheck, line: line)
    }

    func testOfflineRoundTripBeforeAnEditArrivesDoesNotBecomeANewEdit() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let t = Sample.midday, window = WritingWindow(now: t, zone: .gmt)
        let initial = Sample.note("共享的初稿")
        for moverFirst in [false, true] {
            let dir = try makeFolder(root, name: UUID().uuidString)
            let stores = try (0..<3).map { _ in
                try JournalStore(folder: root.appending(path: UUID().uuidString), access: VaultSession(.init(size: .bits256)))
            }
            let sync = stores.map { FolderSync(store: $0, keys: MemorySecrets()) }
            let secret = try await create(dir, using: sync[0])
            try await Sample.write(stores[0], [initial])
            try await run(sync[0], manual: true)
            try await join(dir, using: sync[1], secret: secret)
            try await run(sync[1], manual: true)
            for (day, time) in [(window.today, t + 5), (window.yesterday, t + 20)] {
                let ticket = try await stores[0].begin(day, at: time, zone: .gmt)
                XCTAssertEqual(ticket.entry.passages, [initial])
                _ = try await stores[0].move(initial.id, in: ticket, at: time, zone: .gmt)
                _ = try await stores[0].save([], in: ticket, revision: 1, mode: .finish, at: time, zone: .gmt)
            }
            let photo = MediaFile(name: "后来.jpg"), bytes = Data([1, 4, 8])
            try stores[1].media.save(bytes, as: photo)
            var changed = initial
            changed.blocks.append(DiaryBlock(kind: .photo, text: "雨后", assets: [photo]))
            // Include an actual edit made after a wall-clock correction.
            changed.modifiedAt = moverFirst ? t - 3 : t + 10
            let updated = try await Sample.write(stores[1], [changed], at: changed.revision)
            let order = moverFirst ? [0, 1] : [1, 0]
            for i in order + order { try await run(sync[i], manual: true) }
            try await join(dir, using: sync[2], secret: secret)
            try await run(sync[2], manual: true)
            for store in stores {
                try await store.pruneMedia()
                let days = try await store.days()
                let result = try await store.entry(window.today)
                XCTAssertEqual(days, [window.today])
                XCTAssertEqual(result?.passages, updated.passages)
                XCTAssertEqual(try store.media.load(photo), bytes)
            }
        }
    }

    func testReplayingDeletionAndRestoreCannotUnlockAnOldAdditionalPage() async throws {
        let root = Sample.root(), t = Sample.midday, day = Day(t, zone: .gmt)
        defer { try? fm.removeItem(at: root) }
        var original = Sample.note("封存", at: t + 1)
        var late = Sample.note("旧版另存", at: t + 4)
        let photo = MediaFile(name: "两页同图.jpg"), bytes = Data([3, 8, 1])
        original.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        late.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        var old = JournalEntry(day: day, passages: [original])
        old.seal(at: t + 16)
        old.late = [late]
        let deleted = JournalEntry(day: day, removals: [late.id: t + 35])
        var restored = JournalEntry(day: day, passages: [late])
        restored.reinstating(over: deleted, at: t + 61)
        var previous: JournalEntry?

        for deletionFirst in [true, false] {
            let dir = try makeFolder(root, name: UUID().uuidString)
            let choice = try await FolderVault.inspect(dir, for: .create)
            let cipher = SyncCipher(folderID: choice.folderID)
            let link = try await FolderVault.connect(choice, cipher: cipher)
            let vault = try await FolderVault.open(link)
            let store = try JournalStore(folder: root.appending(path: UUID().uuidString))
            try await store.chooseSync(folderID: choice.folderID, link: link)
            // The inbox orders unsealed peers by source, regardless of file delivery order.
            let ids = (0..<3).map { _ in
                SyncAgreement(folderID: choice.folderID, installation: UUID(), link: nil).objectID(for: day)
            }.sorted()
            let a = ids[deletionFirst ? 0 : 1], b = ids[deletionFirst ? 1 : 0]
            try store.media.save(bytes, as: photo)
            let (payload, proof) = try await cipher.encrypt(photo, from: store.media)
            let name = "media-" + photo.id.uuidString
            let saved = try await vault.saveMedia([name: payload])
            try XCTUnwrap(saved[name]).get()
            let proofs = [photo.id.uuidString: proof]
            let legacy = SyncSnapshot(entry: old, proofs: proofs, revision: 1)
            _ = try await vault.writePage([ids[2]: cipher.snapshot(legacy, id: ids[2])])
            try await store.synchronize(with: vault, cipher: cipher)
            let removed = SyncSnapshot(entry: deleted, proofs: [:], revision: 1, clocks: [late.id: [a: 1]])
            let returned = SyncSnapshot(entry: restored, proofs: proofs, revision: 1, clocks: [late.id: [a: 1, b: 1]])
            _ = try await vault.writePage([a: cipher.snapshot(removed, id: a)])
            _ = try await vault.writePage([b: cipher.snapshot(returned, id: b)])
            try await store.synchronize(with: vault, cipher: cipher)
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [original])
            XCTAssertEqual(result?.late, [late])
            XCTAssertEqual(result?.restored, restored.restored)
            XCTAssertEqual(try store.media.load(photo), bytes)
            XCTAssertTrue(result?.draftProtection.locked.contains(late.id) == true)
            if let previous { XCTAssertEqual(result, previous) }
            previous = result

            let newer = JournalEntry(day: day, removals: [late.id: t + 80])
            let next = SyncSnapshot(entry: newer, proofs: [:], revision: 2, clocks: [late.id: [a: 2, b: 1]])
            _ = try await vault.writePage([a: cipher.snapshot(next, id: a)])
            do { try await store.synchronize(with: vault, cipher: cipher); XCTFail("不能删除受保护的另存稿") }
            catch FolderFailure.sealConflict(let held) { XCTAssertEqual(held, day) }
            catch FolderFailure.writingConflict { XCTFail("旧稿不能当作普通异稿改写") }
            let review = try await store.review(day, cipher: cipher)
            XCTAssertFalse(review.canKeepAll)
            let after = try await store.entry(day)
            XCTAssertEqual(after, result)
        }
    }

    func testIndependentSealSurvivesReplacementOfSharedDraftAndMediaPruning() async throws {
        // If B published the draft, an old head can accidentally rescue it.
        // When C published it, C's deletion replaces the last unsealed copy.
        for owner in [1, 2] { try await checkSealedDraft(owner: owner) }
    }

    private func checkSealedDraft(owner: Int) async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let stores = try ["a", "b", "c"].map { try JournalStore(folder: root.appending(path: $0)) }
        let sync = stores.map { FolderSync(store: $0, keys: MemorySecrets()) }
        let key = try await create(dir, using: sync[owner])
        try await join(dir, using: sync[3 - owner], secret: key)
        let t = Sample.midday
        let p0 = Sample.note("独立封存", at: t + 4)
        var p1 = Sample.note("一起写", at: t + 14)
        p1.modifiedAt = t + 19
        var p16 = Sample.note("雨声", at: t + 34)
        p16.blocks[0].styles = [TextRun(start: 0, length: 2, bold: true)]
        let file = MediaFile(name: "雨声.m4a")
        let sound = Data(repeating: 61, count: 4807)
        try stores[owner].media.save(sound, as: file)
        p16.blocks.append(DiaryBlock(kind: .audio, assets: [file]))
        try await Sample.write(stores[owner], [p1, p16], at: t + 34)
        try await run(sync[owner], manual: true)
        try await run(sync[3 - owner], manual: true)
        let original = try await Sample.write(stores[0], [p0], at: t + 16, mode: .seal)
        try await Sample.write(stores[1], [p1, p16], at: t + 60, mode: .seal)
        try await Sample.write(stores[2], [p1], at: t + 35)
        try await Sample.write(stores[2], [p1], at: t + 56, mode: .seal)
        try await run(sync[2], manual: true)
        try await run(sync[1], manual: true)
        let joined = try await stores[1].entry(original.day)
        XCTAssertEqual(joined?.late, [p16], "底稿来源 \(owner)")
        try await stores[1].pruneMedia()
        XCTAssertEqual(try stores[1].media.load(file), sound)
        try await join(dir, using: sync[0], secret: key)
        for i in [0, 1, 2, 0, 2, 1] { try await run(sync[i], manual: true) }
        let reference = try await stores[0].entry(original.day)
        XCTAssertEqual(reference?.passages, [p0])
        XCTAssertEqual(reference?.late, [p1, p16])
        XCTAssertEqual(reference?.manualSeal, t + 16)
        XCTAssertEqual(reference?.fixedLateAt, [p1.id: t + 56, p16.id: t + 60])
        for store in stores {
            try await store.pruneMedia()
            let item = try await store.entry(original.day)
            XCTAssertEqual(item, reference)
            XCTAssertEqual(try store.media.load(file), sound)
        }
        if owner == 2 {
            let backup = try await stores[0].backup(password: "落雨")
            defer { backup.discard() }
            let restored = try JournalStore(folder: root.appending(path: "restore"))
            let report = try await restored.restore(backup.file, password: "落雨")
            XCTAssertEqual(report.added, 1)
            let copy = try await restored.entry(original.day)
            XCTAssertEqual(copy, reference)
            XCTAssertEqual(try restored.media.load(file), sound)
        }
    }

    func testNoEchoSupersededGapAndExplicitReseedOfMissingHead() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let source = FolderSync(store: a, keys: MemorySecrets())
        let other = FolderSync(store: b, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        try await join(dir, using: other, secret: key)
        func pages() throws -> [URL] {
            try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("page-") }
        }
        var part = Sample.note("第一版")
        try await Sample.write(a, [part])
        try await run(source)
        try await run(other)
        let old = try XCTUnwrap(pages().first)
        part.blocks[0].text = "后来补的一句"
        let updated = try await Sample.write(a, [part], at: Sample.midday + 4)
        try await run(source)
        try await run(other)
        XCTAssertEqual(try pages().count, 2)
        let current = try XCTUnwrap(pages().first { $0 != old })

        // A pre-upgrade reader has digests but no per-head page locations.
        try JournalDatabase(folder: root.appending(path: "b")).execute("DROP TABLE folder_sources")
        try fm.removeItem(at: old)
        try await run(other)
        try await run(source)
        XCTAssertEqual(try pages(), [current])
        try fm.removeItem(at: current)
        try JournalDatabase(folder: root.appending(path: "b")).execute("DELETE FROM folder_sources")
        await other.update(manual: false) { XCTFail() }
        XCTAssertEqual(other.message, FolderFailure.missingPage.localizedDescription)
        XCTAssertTrue(try pages().isEmpty)
        try await join(dir, using: other, secret: key)
        try await run(other)
        XCTAssertEqual(try pages().count, 1)
        let c = try JournalStore(folder: root.appending(path: "c"))
        let newcomer = FolderSync(store: c, keys: MemorySecrets())
        try await join(dir, using: newcomer, secret: key)
        try await run(newcomer)
        let restored = try await c.entry(updated.day)
        XCTAssertEqual(restored, updated)
        let reseeded = try XCTUnwrap(pages().first)
        part.blocks[0].text = "重新接入后又写了一句"
        let changed = try await Sample.write(b, [part], at: Sample.midday + 8)
        try await run(other)
        try fm.removeItem(at: reseeded)
        try await run(other)
        try await run(newcomer)
        let final = try await c.entry(updated.day)
        XCTAssertEqual(final, changed)
    }

    func testTidyOnlyRetiresOldRecognizablePartials() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "手机"))
        let source = FolderSync(store: writer, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        let vault = try await FolderVault.open(XCTUnwrap(source.link))
        try await Sample.write(writer, [Sample.note("留在原处")])
        try await run(source)
        let page = try await vault.inventory().pages
        let original = dir.appending(path: "page-" + (try XCTUnwrap(page.first)) + ".cij")
        func hidden() -> URL { dir.appending(path: ".\(UUID().uuidString).partial") }
        let copy = hidden(), media = hidden(), foreign = hidden(), directory = hidden(), link = hidden()
        try fm.copyItem(at: original, to: copy)
        try FileFrames.magic.write(to: media)
        try Data("bplist00".utf8).write(to: foreign)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: original)
        let request = FolderCleanup(archive: nil)
        _ = try await writer.tidy(vault, cipher: key, request: request)
        XCTAssertTrue(fm.fileExists(atPath: copy.path))
        XCTAssertTrue(fm.fileExists(atPath: media.path))
        _ = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: nil),
                                  at: .now.addingTimeInterval(31 * 86_400))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertFalse(fm.fileExists(atPath: media.path))
        for url in [foreign, original, directory, link] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
    }

    func testManualCleanupResumesAndOfflineReplicaKeepsItsEdits() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "a"))
        let reader = try JournalStore(folder: root.appending(path: "b"))
        let source = FolderSync(store: writer, keys: MemorySecrets())
        let other = FolderSync(store: reader, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        let vault = try await FolderVault.open(XCTUnwrap(source.link))
        var first = Sample.note("初稿")
        let day = try await Sample.write(writer, [first]).day
        try await run(source)
        try await join(dir, using: other, secret: key)
        try await run(other)
        try await Sample.write(reader, [first, Sample.note("离线补写", at: Sample.midday + 2)], at: Sample.midday + 3)
        first.blocks[0].text = "定稿"
        try await Sample.write(writer, [first], at: Sample.midday + 4)
        try await run(source)
        let later = Sample.midday + 86_400
        let sealed = try await Sample.write(writer, [Sample.note("封存", at: later)], at: later, mode: .seal)
        try await run(source)
        let before = try await vault.inventory().pages
        XCTAssertGreaterThanOrEqual(before.count, 3)
        do {
            _ = try await vault.tidy(known: before, candidates: [:], cipher: key,
                                     request: FolderCleanup(archive: nil)) { throw CancellationError() }
            XCTFail()
        } catch is CancellationError {}
        let interrupted = try await vault.inventory().pages
        XCTAssertTrue(before.isSubset(of: interrupted))
        XCTAssertGreaterThan(interrupted.count, before.count)
        await source.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        let compact = try await vault.inventory().pages
        XCTAssertEqual(compact.count, 1)
        XCTAssertEqual(compact, interrupted.subtracting(before))
        XCTAssertEqual(source.message, "已整理 \(before.count) 个旧批次。")
        try await run(other)
        let withEdit = try await vault.inventory().pages
        XCTAssertEqual(withEdit.subtracting(compact).count, 1)
        // The folder picker can finish during an automatic merge.
        await source.update(manual: false) {
            await source.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        }
        let after = try await vault.inventory().pages
        XCTAssertEqual(after, withEdit, "完整的批次和离线设备的新稿无需重写")
        XCTAssertEqual(source.message, "整理完成。")
        let merged = try await writer.entry(day)
        let fromReader = try await reader.entry(day)
        XCTAssertEqual(merged, fromReader)
        XCTAssertEqual(merged?.passages.map { $0.blocks[0].text }, ["定稿", "离线补写"])
        let fresh = try JournalStore(folder: root.appending(path: "c"))
        let joining = FolderSync(store: fresh, keys: MemorySecrets())
        try await join(dir, using: joining, secret: key)
        try await run(joining)
        let restored = try await fresh.entry(day)
        let received = try await fresh.entry(sealed.day)
        XCTAssertEqual(restored, merged)
        XCTAssertEqual(received, sealed)
    }

    func testLatePageAfterReseedRestoresMediaProtectionWithoutRevivingDeletedDay() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let source = FolderSync(store: a, keys: MemorySecrets())
        let peer = FolderSync(store: b, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        let file = MediaFile(name: "曾有一张照片.jpg")
        try a.media.save(Data([4, 7]), as: file)
        var note = Sample.note("后来删除的记录")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let original = try await Sample.write(a, [note])
        try await run(source)
        let historical = try XCTUnwrap(fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("page-") })
        try await join(dir, using: peer, secret: key)
        try await run(peer)
        let ticket = try await b.begin(original.day, at: Sample.midday + 1, zone: .gmt)
        try await b.remove(ticket, at: Sample.midday + 2, zone: .gmt)
        try await run(peer)
        XCTAssertEqual(peer.lastChange?.changes, SyncChanges(deletions: 1))
        XCTAssertEqual(peer.changeSummary, "同步 1 条删除记录")

        let later = Date.now + 31 * 86_400
        let db = try JournalDatabase(folder: root.appending(path: "b"))
        let aside = root.appending(path: "迟到的批次")
        try fm.moveItem(at: historical, to: aside)
        try await join(dir, using: peer, secret: key)
        try await run(peer)
        XCTAssertEqual(try db.orphanCandidates(at: later), [file.id])
        try fm.moveItem(at: aside, to: historical)
        try await run(peer)
        let visible = try await b.days()
        XCTAssertTrue(visible.isEmpty)
        XCTAssertTrue(try db.orphanCandidates(at: later).isEmpty)
        let newcomer = try JournalStore(folder: root.appending(path: "c"))
        let joining = FolderSync(store: newcomer, keys: MemorySecrets())
        try await join(dir, using: joining, secret: key)
        try await run(joining)
        let fresh = try await newcomer.days()
        XCTAssertTrue(fresh.isEmpty)
    }

    func testPeerRemovalRetiresOnlyThePublishersObsoleteReferenceDuringCleanup() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let archive = try makeFolder(root, name: "留存")
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let source = FolderSync(store: a, keys: MemorySecrets())
        let peer = FolderSync(store: b, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        let vault = try await FolderVault.open(XCTUnwrap(source.link))
        let removed = MediaFile(name: "移除.jpg"), kept = MediaFile(name: "保留.jpg")
        try a.media.save(Data([1, 2]), as: removed)
        try a.media.save(Data([3, 4]), as: kept)
        var note = Sample.note("原图")
        note.blocks.append(DiaryBlock(kind: .photo, assets: [removed, kept]))
        let first = try await Sample.write(a, [note])
        try await run(source)
        try await join(dir, using: peer, secret: key)
        try await run(peer)
        note.blocks[1].assets = [kept]
        try await Sample.write(b, [note], at: Sample.midday + 1)
        try await run(peer)
        let before = try await vault.inventory().pages
        try await run(source)
        let received = try await vault.inventory().pages
        XCTAssertEqual(received, before)
        // A peer must never publish under the original writer's identity.
        await peer.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        let later = Date.now + 31 * 86_400
        let untouched = try await b.tidy(vault, cipher: key, request: FolderCleanup(archive: archive), at: later)
        XCTAssertTrue(untouched.archived.isEmpty)
        let db = try JournalDatabase(folder: root.appending(path: "a"))
        try db.execute("DELETE FROM folder_sources") // upgrade from a page-only index
        let prior = try await vault.inventory().pages
        await source.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        // Retire the obsolete reference, then repack the surviving version
        // with the publisher's update. File count alone cannot show this.
        let current = try await vault.inventory().pages
        XCTAssertEqual(prior.count, 1)
        XCTAssertEqual(current.count, 1)
        XCTAssertTrue(current.isDisjoint(with: prior))
        XCTAssertEqual(source.message, "已整理 2 个旧批次。")
        XCTAssertFalse(try db.hasUnknownSources)
        let now = try await a.tidy(vault, cipher: key, request: FolderCleanup(archive: archive))
        XCTAssertTrue(now.archived.isEmpty)
        let result = try await a.tidy(vault, cipher: key, request: FolderCleanup(archive: archive), at: later)
        XCTAssertEqual(result.archived, [removed.id])
        let fresh = try JournalStore(folder: root.appending(path: "c"))
        let joining = FolderSync(store: fresh, keys: MemorySecrets())
        try await join(dir, using: joining, secret: key)
        try await run(joining)
        let receivedDay = try await fresh.entry(first.day)
        XCTAssertEqual(receivedDay?.media, [kept])
        XCTAssertEqual(try fresh.media.load(kept), Data([3, 4]))
    }

    func testManualArchiveHonorsGraceTombstonesAndVerifiedCopy() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let archive = try makeFolder(root, name: "单独留存")
        let writer = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: writer, keys: MemorySecrets())
        let key = try await create(dir, using: sync)
        let vault = try await FolderVault.open(XCTUnwrap(sync.link))
        let file = MediaFile(name: "照片.jpg")
        let name = "media-" + file.id.uuidString + ".cij"
        try writer.media.save(Data(repeating: 0x2D, count: FileFrames.chunk + 73), as: file)
        var part = Sample.note("待删除")
        part.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let day = try await Sample.write(writer, [part]).day
        try await run(sync)
        let bytes = try Data(contentsOf: dir.appending(path: name))
        let ticket = try await writer.begin(day, at: Sample.midday + 1, zone: .gmt)
        try await writer.remove(ticket, at: Sample.midday + 2, zone: .gmt)
        try await run(sync)
        let early = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: archive))
        XCTAssertTrue(early.archived.isEmpty)
        XCTAssertEqual(try Data(contentsOf: dir.appending(path: name)), bytes)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: archive.path).isEmpty)
        let later = Date.now + 31 * 86_400
        for overlap in [dir, try makeFolder(dir, name: "子目录"), root] {
            do {
                _ = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: overlap), at: later)
                XCTFail()
            } catch FolderFailure.occupied {}
        }
        let copy = archive.appending(path: name)
        try fm.copyItem(at: dir.appending(path: FolderVault.marker), to: archive.appending(path: "Cijian.retired"))
        try Data(bytes.dropLast()).write(to: copy)
        do {
            _ = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: archive), at: later)
            XCTFail()
        } catch {}
        XCTAssertEqual(try Data(contentsOf: dir.appending(path: name)), bytes)
        XCTAssertEqual(try Data(contentsOf: copy), bytes.dropLast())
        try fm.removeItem(at: copy)
        let db = try JournalDatabase(folder: root.appending(path: "a"))
        let candidates = try db.proofs(for: [file.id])
        // Simulate a pre-upgrade library where only the sync acknowledgement
        // contains the original's proof.
        try db.execute("DELETE FROM original_proofs")
        let known = try await vault.inventory().pages
        // Stop after the move but before JournalStore can clear the local candidate.
        let moved = try await vault.tidy(known: known, candidates: candidates, cipher: key,
                                         request: FolderCleanup(archive: archive)) {}
        XCTAssertEqual(moved.archived, [file.id])
        let final = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: archive), at: later)
        XCTAssertEqual(final.archived, [file.id])
        XCTAssertNil(try db.verified(file))
        XCTAssertEqual(try db.originalProof(file.fileName), try XCTUnwrap(candidates[file.id]))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertFalse(fm.fileExists(atPath: dir.appending(path: name).path))
        let newStore = try JournalStore(folder: root.appending(path: "b"))
        let newcomer = FolderSync(store: newStore, keys: MemorySecrets())
        try await join(dir, using: newcomer, secret: key)
        try await run(newcomer)
        let tombstone = try await newStore.entry(day)
        XCTAssertTrue(tombstone?.passages.isEmpty == true)
    }

    func testCleanupPreservesLiveOriginalAndStopsWhenLatePageArrives() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let archive = try makeFolder(root, name: "另存")
        let writer = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: writer, keys: MemorySecrets())
        let key = try await create(dir, using: sync)
        let vault = try await FolderVault.open(XCTUnwrap(sync.link))
        let file = MediaFile(name: "画.png")
        try writer.media.save(Data([7, 12]), as: file)
        var part = Sample.note("今天")
        part.blocks.append(DiaryBlock(kind: .drawing, assets: [file]))
        let day = try await Sample.write(writer, [part]).day
        try await run(sync)
        let initial = try await vault.inventory().pages
        let page = try XCTUnwrap(initial.first)
        let payload = try await vault.readPage(page)
        let db = try JournalDatabase(folder: root.appending(path: "a"))
        let candidates = try db.proofs(for: [file.id])
        let kept = try await vault.tidy(known: initial, candidates: candidates, cipher: key,
                                        request: FolderCleanup(archive: archive)) {}
        XCTAssertTrue(kept.archived.isEmpty)
        let ticket = try await writer.begin(day, at: Sample.midday + 1, zone: .gmt)
        try await writer.remove(ticket, at: Sample.midday + 2, zone: .gmt)
        try await run(sync)
        _ = try await writer.tidy(vault, cipher: key, request: FolderCleanup(archive: nil))
        let ready = try await vault.inventory().pages
        XCTAssertFalse(ready.contains(page))
        do {
            _ = try await vault.tidy(known: ready, candidates: candidates, cipher: key,
                                     request: FolderCleanup(archive: archive)) {
                // A late page lands after the copy has been verified, at
                // the boundary between preparing and removing originals.
                let copy = archive.appending(path: "media-" + file.id.uuidString + ".cij")
                if FileManager.default.fileExists(atPath: copy.path) { _ = try await vault.writePage(payload) }
            }
            XCTFail()
        } catch FolderFailure.waiting {}
        let live = try await vault.inventory()
        XCTAssertTrue(live.originals.contains("media-" + file.id.uuidString))
        XCTAssertTrue(live.pages.isSuperset(of: ready.union(initial)))
    }

    func testReusedOriginalArchivedJustBeforePublicationIsRepaired() async throws {
        let root = Sample.root(), t = Sample.midday
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root), archive = try makeFolder(root, name: "留存")
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let source = FolderSync(store: a, keys: MemorySecrets())
        let peer = FolderSync(store: b, keys: MemorySecrets())
        let key = try await create(dir, using: source)
        let vault = try await FolderVault.open(XCTUnwrap(source.link))
        let photo = MediaFile(name: "旧照片.jpg"), bytes = Data([7, 4, 1])
        let name = "media-" + photo.id.uuidString + ".cij"
        try a.media.save(bytes, as: photo)
        let text = Sample.note("旧照")
        var illustrated = text
        illustrated.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        try await Sample.write(a, [illustrated])
        try await run(source)
        try await join(dir, using: peer, secret: key)
        try await run(peer)
        try await Sample.write(a, [text], at: t + 1)
        try await run(source)
        try await run(peer)

        let latest = try await Sample.write(b, [illustrated], at: t + 2)
        let db = try JournalDatabase(folder: root.appending(path: "b"))
        XCTAssertNotNil(try db.verified(photo))
        let publishing = ArchiveBeforePage(vault) {
            // B has checked the original, but its new reference is not visible to A yet.
            let result = try await a.tidy(vault, cipher: key, request: FolderCleanup(archive: archive),
                                          at: .now + 31 * 86_400)
            XCTAssertEqual(result.archived, [photo.id])
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: name).path))
        }
        try await b.synchronize(with: publishing, cipher: key)
        XCTAssertTrue(fm.fileExists(atPath: archive.appending(path: name).path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appending(path: name).path), "不能把缺少原件的批次报为完成")
        XCTAssertFalse(try db.needsUpload(latest.day))
        let c = try JournalStore(folder: root.appending(path: "c"))
        let joining = FolderSync(store: c, keys: MemorySecrets())
        try await join(dir, using: joining, secret: key)
        try await run(joining)
        let received = try await c.entry(latest.day)
        XCTAssertEqual(received, latest)
        XCTAssertEqual(try c.media.load(photo), bytes)
    }

    func testEvictedOriginalCannotBePublishedOverItsPlaceholder() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: writer, keys: MemorySecrets())
        _ = try await create(dir, using: sync)
        let file = MediaFile(name: "图.jpg")
        try writer.media.save(Data([3, 7]), as: file)
        var part = Sample.note("文字")
        part.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        try await Sample.write(writer, [part])
        let name = "media-" + file.id.uuidString + ".cij"
        let placeholder = dir.appending(path: "." + name + ".icloud")
        let marker = Data([1, 2, 3])
        try marker.write(to: placeholder)
        await sync.update(manual: false) {}
        XCTAssertNotNil(sync.message)
        XCTAssertEqual(try Data(contentsOf: placeholder), marker)
        XCTAssertFalse(fm.fileExists(atPath: dir.appending(path: name).path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("page-") })
        try fm.removeItem(at: placeholder)
        try await run(sync)
        XCTAssertTrue(fm.fileExists(atPath: dir.appending(path: name).path))
    }

    func testDirtyIndexOnlyExistsForSyncAndCoversBothProbes() throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let db = try JournalDatabase(folder: root, key: .init(size: .bits256))
        XCTAssertEqual(try db.query("SELECT 1 FROM sqlite_master WHERE name='dirty_days'"), 0)
        try db.prepareSync(reset: true)
        for sql in ["SELECT day FROM days WHERE 1 AND dirty=1 ORDER BY day DESC",
                    "SELECT 1 FROM days WHERE dirty=1 LIMIT 1"] {
            var details = [String]()
            try db.query("EXPLAIN QUERY PLAN " + sql) { row in
                details.append(String(cString: try XCTUnwrap(sqlite3_column_text(row, 3))))
            }
            XCTAssertTrue(details.contains { $0.contains("dirty_days") }, details.description)
        }
    }

    func testJoiningAnEmptyFolderNeverCreatesAKeyAndCreatingNeverReusesOne() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let keys = MemorySecrets()
        let store = try JournalStore(folder: root.appending(path: "本机"))
        let sync = FolderSync(store: store, keys: keys)
        sync.active = true
        await sync.select(dir, for: .join)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(sync.message, FolderFailure.notInitialized.localizedDescription)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        let peer = FolderSync(store: try JournalStore(folder: root.appending(path: "首台")), keys: MemorySecrets())
        let key = try await create(dir, using: peer)
        await sync.select(dir, for: .create)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(sync.message, FolderFailure.alreadyConnected.localizedDescription)
        let saved = await keys.savedFolders()
        XCTAssertTrue(saved.isEmpty)
        let prior = try await store.agreement()
        XCTAssertNil(prior)
        try await join(dir, using: sync, secret: key)
        let joined = try await store.agreement()
        XCTAssertEqual(joined?.folderID, key.folderID)
        XCTAssertEqual(peer.destination?.number, sync.destination?.number)
        XCTAssertEqual(sync.destination?.number.count, 8)
        try await run(sync, manual: true)
        XCTAssertNil(sync.changeSummary)
        XCTAssertTrue(try XCTUnwrap(sync.checkSummary).contains("无新变化"))
    }

    func testSwitchKeepsBothLibrariesThroughCancellationWrongKeyAndRollback() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let first = try makeFolder(root, name: "甲/此间集")
        let second = try makeFolder(root, name: "乙/此间集")
        let local = root.appending(path: "本机")
        let store = try JournalStore(folder: local)
        let other = try JournalStore(folder: root.appending(path: "另一台"))
        let keys = MemorySecrets()
        let client = FolderSync(store: store, keys: keys)
        let host = FolderSync(store: other, keys: MemorySecrets())
        let oldKey = try await create(first, using: client)
        let key = try await create(second, using: host)
        let sent = try await Sample.write(store, [Sample.note("本机原文")])
        let later = Sample.midday + 86_400
        let arrived = try await Sample.write(other, [Sample.note("另一台", at: later)], at: later)
        try await run(client)
        try await run(host)
        let old = try await store.agreement()
        let contents = try fm.contentsOfDirectory(atPath: first.path).sorted()
        let sql = try JournalDatabase(folder: local)
        let pages = try sql.knownPages()
        await client.select(second, for: .renew)
        XCTAssertEqual(client.message, FolderFailure.wrongSelection.localizedDescription)
        XCTAssertNil(client.pairing)
        await client.select(second, for: .join)
        let choice = try XCTUnwrap(client.pairing)
        XCTAssertTrue(choice.changing)
        XCTAssertEqual(choice.origin, client.destination)
        XCTAssertEqual(choice.destination, host.destination)
        XCTAssertNotEqual(choice.origin?.number, choice.destination.number)
        XCTAssertFalse(choice.destination.title.contains(root.path))
        XCTAssertEqual(choice.action, "更换并同步")
        do { try await client.confirm(choice, input: oldKey.groups.joined()); XCTFail() }
        catch FolderFailure.invalidSecret {}
        let beforeCancel = await keys.loads
        var recovery: Task<Void, Never>?
        client.onCheckReady = { [weak client] in
            XCTAssertNil(recovery)
            recovery = Task {
                guard let client, client.needsCheck else { return }
                await client.update(manual: false) {}
            }
        }
        client.limited = true
        client.limited = false
        XCTAssertTrue(client.needsCheck)
        XCTAssertNil(recovery)
        client.cancelPairing()
        await recovery?.value
        client.onCheckReady = nil
        let afterCancel = await keys.loads
        XCTAssertEqual(afterCancel - beforeCancel, 1)
        XCTAssertFalse(client.needsCheck)
        XCTAssertEqual(client.link, old?.link)
        XCTAssertNil(client.message)
        await client.select(second, for: .join)
        let pending = try XCTUnwrap(client.pairing)
        try sql.execute("""
            CREATE TRIGGER reject_change BEFORE INSERT ON meta WHEN NEW.key='folder.sync.v1'
            BEGIN SELECT RAISE(ABORT,'simulated'); END
            """)
        do { try await client.confirm(pending, input: key.groups.joined()); XCTFail() }
        catch { XCTAssertFalse(error is CancellationError) }
        try sql.execute("DROP TRIGGER reject_change")
        let afterFailure = try await store.agreement()
        XCTAssertEqual(afterFailure, old)
        XCTAssertEqual(client.link, old?.link)
        XCTAssertEqual(try sql.knownPages(), pages)
        try await client.confirm(pending, input: key.groups.joined())
        XCTAssertEqual(client.link?.name, old?.link?.name)
        XCTAssertNil(client.lastCheck)
        XCTAssertNil(client.lastChange)
        await client.update(manual: true) {
            // The user returns from the picker during the observer's pass.
            XCTAssertTrue(client.running)
            await client.select(first, for: .join)
        }
        XCTAssertNil(client.message)
        XCTAssertEqual(client.pairing?.destination.id, oldKey.folderID)
        client.cancelPairing()
        XCTAssertEqual(client.lastChange?.changes, SyncChanges(received: 1, written: 1))
        XCTAssertEqual(client.changeSummary, "收到 1 篇 · 写入文件夹 1 篇")
        try await run(client)
        XCTAssertTrue(try XCTUnwrap(client.checkSummary).contains("无新变化"))
        XCTAssertTrue(try XCTUnwrap(client.changeSummary).contains("最近变更"))
        XCTAssertEqual(client.lastChange?.changes, SyncChanges(received: 1, written: 1))
        try await run(host)
        XCTAssertEqual(host.lastChange?.changes, SyncChanges(received: 1))
        let phone = try await store.entry(arrived.day), mac = try await other.entry(sent.day)
        XCTAssertEqual(phone, arrived)
        XCTAssertEqual(mac, sent)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: first.path).sorted(), contents)
        await client.select(first, for: .join)
        let back = try XCTUnwrap(client.pairing)
        XCTAssertTrue(back.returning && back.changing)
        try await client.confirm(back, input: "")
        try await run(client)
        let retained = try await store.entry(arrived.day)
        XCTAssertEqual(retained, arrived)
    }

    func testNewFolderMustStillMatchTheSourceOfItsConfirmation() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let old = try makeFolder(root), new = try makeFolder(root, name: "新目录")
        let store = try JournalStore(folder: root.appending(path: "本机"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        let key = try await create(old, using: sync)
        await sync.select(new, for: .create)
        let request = try XCTUnwrap(sync.pairing)
        XCTAssertTrue(request.changing)
        let challenge = try XCTUnwrap(request.creating).groups[request.challenge]
        try await store.chooseSync(folderID: key.folderID, link: nil)
        do { try await sync.confirm(request, input: challenge); XCTFail() }
        catch FolderFailure.changedFolder {}
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: new.path).isEmpty)
        let stopped = try await store.agreement()
        XCTAssertNil(stopped?.link)
    }

    func testPairingWhileEditingLeavesTheFolderAndSecretsUntouched() async throws {
        let root = Sample.root(), keys = MemorySecrets()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: store, keys: keys)
        sync.active = true
        await sync.select(dir, for: .create)
        let request = try XCTUnwrap(sync.pairing)
        let key = try XCTUnwrap(request.creating)
        let ticket = try await store.begin()
        do {
            try await sync.confirm(request, input: key.groups[request.challenge])
            XCTFail("书写中不能授权目录")
        } catch JournalFailure.busy {}
        let saved = await keys.savedFolders(), plan = try await store.agreement()
        XCTAssertTrue(saved.isEmpty)
        XCTAssertNil(plan)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), [])
        try await store.abandonOpening(ticket)
        try await sync.confirm(request, input: key.groups[request.challenge])
        XCTAssertTrue(sync.enabled)
    }

    func testResourceLimitPreservesManualSyncButInterruptStillCancelsCleanup() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "来源"))
        let reader = try JournalStore(folder: root.appending(path: "接收"))
        let source = FolderSync(store: writer, keys: MemorySecrets())
        let keys = MemorySecrets()
        let sync = FolderSync(store: reader, keys: keys)
        let secret = try await create(dir, using: source)
        try await join(dir, using: sync, secret: secret)
        try await Sample.write(writer, [Sample.note("初晴")])
        try await run(source)
        let initial = await keys.loads
        let next = Sample.midday + 86_400
        let later = Sample.note("傍晚", at: next)
        var recovery: Task<Void, Never>?
        sync.onCheckReady = { [weak sync] in
            XCTAssertNil(recovery)
            recovery = Task {
                guard let sync, sync.needsCheck, !sync.limited, sync.active else { return }
                await sync.update(manual: false) { XCTAssertNotNil(sync.lastCheck, "手动同步应先完成") }
            }
        }
        await sync.update(manual: true) {
            sync.limited = true
            // The manual pass already read its inventory. This page can
            // only be found by checking again when the limit is lifted.
            do {
                try await Sample.write(writer, [later], at: next)
                try await self.run(source)
            } catch { XCTFail("第二批来稿未能写入") }
            sync.limited = false
            XCTAssertTrue(sync.needsCheck)
            sync.limited = false
            await recovery?.value
            XCTAssertFalse(sync.needsCheck)
            XCTAssertFalse(Task.isCancelled)
        }
        let received = try await reader.entry(Day(next, zone: .gmt))
        let loads = await keys.loads
        XCTAssertEqual(received?.passages, [later])
        XCTAssertEqual(loads - initial, 2)
        XCTAssertNotNil(sync.lastCheck)
        let checked = sync.lastCheck
        // The observer can be cancelled while retrieving the saved grant.
        // No new check has completed, so the previous receipt still applies.
        XCTAssertEqual(sync.changeSummary, "收到 1 篇")
        await keys.interruptDuringLoad()
        await sync.update(manual: false) { XCTFail() }
        XCTAssertEqual(sync.lastCheck, checked)
        XCTAssertEqual(sync.changeSummary, "收到 1 篇")
        XCTAssertFalse(try XCTUnwrap(sync.checkSummary).contains("无新变化"))
        let earlyStop = Task { sync.interrupt() }
        await sync.update(manual: true) { XCTFail() }
        await earlyStop.value
        XCTAssertEqual(sync.lastCheck, checked)
        XCTAssertEqual(sync.message, "本次同步已暂停。")
        XCTAssertEqual(sync.changeSummary, "收到 1 篇")
        try await Sample.write(writer, [later, Sample.note("入夜", at: next + 1)], at: next + 1)
        try await run(source)
        let cleanup = FolderCleanup(archive: nil)
        await sync.update(manual: false) {
            await sync.update(manual: true, cleanup: cleanup) {}
            sync.limited = true
            XCTAssertFalse(Task.isCancelled, "已提交的批次仍须完成刷新")
            XCTAssertFalse(cleanup.progress.isCancelled)
            sync.limited = false
            XCTAssertFalse(sync.needsCheck, "尚未开始的手动核对可接收新来稿")
            sync.interrupt()
        }
        XCTAssertTrue(cleanup.progress.isCancelled)
        XCTAssertEqual(sync.lastCheck, checked)
        XCTAssertEqual(sync.lastChange?.changes, SyncChanges(received: 1))
        XCTAssertEqual(sync.changeSummary, "已暂停 · 收到 1 篇")
        XCTAssertFalse(try XCTUnwrap(sync.checkSummary).contains("无新变化"))
        XCTAssertFalse(sync.running)
        try await run(sync)
        XCTAssertTrue(try XCTUnwrap(sync.changeSummary).hasPrefix("最近变更"))

        // Stop before a single batch arrives. Do not report the previous
        // empty check as the result of this manual attempt.
        let successful = sync.lastCheck
        let stop = Task { sync.interrupt() }
        await sync.update(manual: true) { XCTFail() }
        await stop.value
        XCTAssertEqual(sync.lastCheck, successful)
        XCTAssertEqual(sync.message, "本次同步已暂停。")
        XCTAssertFalse(try XCTUnwrap(sync.checkSummary).contains("无新变化"))
        XCTAssertTrue(try XCTUnwrap(sync.changeSummary).hasPrefix("最近变更"))
    }

    func testCommittedCountsStayWithTheOriginalAccessAndFolder() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "来源"))
        let source = FolderSync(store: writer, keys: MemorySecrets())
        let secret = try await create(dir, using: source)
        let entry = try await Sample.write(writer, [Sample.note("小雨")])
        try await run(source)
        for disconnect in [false, true] {
            let path = root.appending(path: UUID().uuidString)
            let reader = try JournalStore(folder: path)
            let sync = FolderSync(store: reader, keys: MemorySecrets())
            try await join(dir, using: sync, secret: secret)
            await sync.update(manual: true) {
                if disconnect {
                    // Simulate a different connection changing the saved link after commit.
                    do {
                        let other = try JournalStore(folder: path)
                        try await other.chooseSync(folderID: secret.folderID, link: nil)
                    } catch { XCTFail("未能断开原目录") }
                } else {
                    reader.media.session.activate(nil)
                }
            }
            let saved = try await reader.entry(entry.day)
            XCTAssertEqual(saved, entry)
            XCTAssertNil(sync.lastCheck)
            XCTAssertNil(sync.lastChange)
            XCTAssertNil(sync.message)
        }
    }

    func testCancelledObserverHandsOffToManualOrOneRecoveryPass() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let writer = try JournalStore(folder: root.appending(path: "来源"))
        let source = FolderSync(store: writer, keys: MemorySecrets())
        let secret = try await create(dir, using: source)
        try await Sample.write(writer, [Sample.note("雨声")])
        try await run(source)
        for manual in [true, false] {
            let keys = MemorySecrets()
            let reader = try JournalStore(folder: root.appending(path: UUID().uuidString))
            let sync = FolderSync(store: reader, keys: keys)
            try await join(dir, using: sync, secret: secret)
            let initial = await keys.loads
            // Hold the observer after one commit. Its caller is cancelled
            // when the window stops watching, before the pass can unwind.
            let (release, gate) = AsyncStream<Void>.makeStream()
            defer { gate.finish() }
            let hold = Task { for await _ in release { break } }
            let (entered, notice) = AsyncStream<Void>.makeStream()
            let observer = Task {
                defer { notice.finish() }
                await sync.update(manual: false) { notice.yield(); await hold.value }
            }
            for await _ in entered { break }
            XCTAssertTrue(sync.running)
            sync.limited = true
            observer.cancel()
            let time = Sample.midday + (manual ? 86_400 : 172_800)
            let new = try await Sample.write(writer, [Sample.note("雨停了", at: time)], at: time)
            try await run(source)
            if !manual {
                sync.limited = false
                XCTAssertTrue(sync.needsCheck)
            }
            var refreshed = 0
            await sync.update(manual: manual) { refreshed += 1 }
            XCTAssertFalse(sync.needsCheck)
            await sync.update(manual: false) {
                if manual { XCTFail("目录通知不能替换手动请求") }
                refreshed += 1
            }
            gate.finish()
            await observer.value
            let loads = await keys.loads
            let received = try await reader.entry(new.day)
            XCTAssertEqual(loads - initial, 2)
            XCTAssertEqual(received, new)
            XCTAssertEqual(refreshed, 1)
            XCTAssertNotNil(sync.lastCheck)
            XCTAssertFalse(sync.running)
        }
    }

    func testLimitedReopenCanReviewLocalConflictWithFolderOffline() async throws {
        let root = Sample.root(), keys = MemorySecrets()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let first = FolderSync(store: a, keys: MemorySecrets()), second = FolderSync(store: b, keys: keys)
        let secret = try await create(dir, using: first)
        let t = Sample.midday, note = Sample.note("屋檐")
        let original = try await Sample.write(a, [note])
        try await run(first)
        try await join(dir, using: second, secret: secret)
        try await run(second)
        var east = note, west = note
        east.blocks[0].text = "东边有雨"
        east.modifiedAt = t + 1
        west.blocks[0].text = "西边放晴"
        west.modifiedAt = t + 2
        try await Sample.write(a, [east], at: t + 1)
        try await Sample.write(b, [west], at: t + 2)
        try await run(first)
        await second.update(manual: true) {}
        XCTAssertTrue(second.hasConflicts)
        second.active = false
        try fm.moveItem(at: dir, to: root.appending(path: "离线"))
        let resumed = FolderSync(store: b, keys: keys)
        resumed.active = true
        resumed.limited = true
        await resumed.update(manual: false) { XCTFail("低电时只读本机来稿") }
        XCTAssertTrue(resumed.hasConflicts)
        XCTAssertNil(resumed.message)
        XCTAssertNil(resumed.lastCheck)
        let review = try await resumed.review(original.day)
        XCTAssertEqual(review.local?.passages, [west])
        XCTAssertEqual(review.incoming.flatMap(\.passages), [east])
        resumed.active = false
        XCTAssertFalse(resumed.hasConflicts)
    }

    func testRetryAfterPublishingOnlyTheFolderIdentity() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        sync.active = true
        await sync.select(dir, for: .create)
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
                await sync.select(dir, for: .renew)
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

    func testRestoreCoalescesFolderNoticesOnSuccessFailureAndCancellation() async throws {
        enum Outcome: CaseIterable { case quietSuccess, success, failure, cancellation }
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "接收"))
        let keys = MemorySecrets()
        let sync = FolderSync(store: store, keys: keys)
        _ = try await create(dir, using: sync)
        var recovery: Task<Void, Never>?
        sync.onCheckReady = { [weak sync] in
            XCTAssertNil(recovery)
            recovery = Task {
                guard let sync, sync.needsCheck else { return XCTFail() }
                await sync.update(manual: false) {}
            }
        }
        for outcome in Outcome.allCases {
            let before = await keys.loads
            do {
                try await sync.whileRestoring {
                    // Even a quiet successful restore can create local changes.
                    if outcome == .quietSuccess { return }
                    for _ in 0..<3 { await sync.update(manual: false) { XCTFail() } }
                    XCTAssertTrue(sync.needsCheck)
                    XCTAssertNil(recovery)
                    if outcome == .success { return }
                    if outcome == .failure { throw JournalFailure.invalid }
                    sync.limited = true
                    throw CancellationError()
                }
                XCTAssertTrue(outcome == .success || outcome == .quietSuccess)
            } catch JournalFailure.invalid { XCTAssertEqual(outcome, .failure) }
            catch is CancellationError { XCTAssertEqual(outcome, .cancellation) }
            if sync.limited {
                XCTAssertNil(recovery)
                sync.limited = false
            }
            let task = try XCTUnwrap(recovery)
            await task.value
            recovery = nil
            let after = await keys.loads
            XCTAssertEqual(after - before, 1)
            XCTAssertFalse(sync.needsCheck)
            XCTAssertNotNil(sync.lastCheck)
        }
    }

    func testKeychainForgetsOnlyTheRequestedFolderAndAllowsRetry() async throws {
        let keys = SyncKeychain()
        let a = SyncCipher(folderID: UUID().uuidString)
        let b = SyncCipher(folderID: UUID().uuidString)
        do {
            try await keys.save(a)
            try await keys.save(b)
            let saved = try await keys.savedFolders()
            XCTAssertTrue(saved.isSuperset(of: [a.folderID, b.folderID]))
            try await keys.remove(a.folderID)
            try await keys.remove(a.folderID)
            let removed = try await keys.load(a.folderID)
            let retained = try await keys.load(b.folderID)
            XCTAssertNil(removed)
            XCTAssertEqual(retained?.groups, b.groups)
            try await keys.remove(b.folderID)
        } catch {
            try? await keys.remove(a.folderID)
            try? await keys.remove(b.folderID)
            throw error
        }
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
        await first.select(dir, for: .create)
        let discarded = try XCTUnwrap(first.pairing, first.message ?? "")
        do { try await first.confirm(discarded, input: "BAD"); XCTFail() } catch LockIssue.wrongGroup {}
        first.cancelPairing()
        do { try await first.confirm(discarded, input: "BAD"); XCTFail() } catch is CancellationError {}
        XCTAssertFalse(first.enabled)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        let secret = try await create(dir, using: first)
        let link = try XCTUnwrap(first.link)
        try await run(first)
        XCTAssertEqual(first.lastChange?.changes, SyncChanges(written: 1, originals: 3))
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
        await second.select(dir, for: .join)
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
        // Reading a result or lighting a day is private to this device.
        // A check must neither publish a new page nor light up the other book.
        let visit = try XCTUnwrap(Day(String(format: "%04d-%02d-%02d", source.day.year + 4,
                                             source.day.month, source.day.number)))
        try await reopened.remember(lights: [source.day], visit: visit, access: XCTUnwrap(reopened.media.session.openID))
        let read = try await reopened.matches("手写图注")
        XCTAssertEqual(read.map(\.id), [source.day])
        let local = try await reopened.skyHistory(today: visit)
        XCTAssertEqual(local.0, [source.day])
        XCTAssertEqual(local.1, visit)
        try await run(again)
        try await run(second)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), settled)
        let remote = try await b.skyHistory(today: visit)
        XCTAssertTrue(remote.0.isEmpty)
        XCTAssertNil(remote.1)

        await again.stop()
        XCTAssertFalse(again.enabled)
        XCTAssertNil(again.changeSummary)
        XCTAssertNil(again.checkSummary)
        let stopped = try await reopened.agreement()
        XCTAssertNil(stopped?.link)
        let later = Sample.midday + 86_400
        try await Sample.write(reopened, [Sample.note("关闭后只在本机", at: later)], at: later)
        await again.update(manual: true) { XCTFail() }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), settled)
        for file in files { XCTAssertEqual(try reopened.media.load(file), bytes) }
        await again.select(dir, for: .join)
        let known = try XCTUnwrap(again.pairing)
        XCTAssertTrue(known.returning)
        try await again.confirm(known, input: "")
        try await run(again)
        try await run(second)
        let days = try await b.days()
        XCTAssertEqual(days.count, 2)
        await again.forget([secret.folderID])
        let activeKey = await keys.load(secret.folderID)
        XCTAssertNotNil(activeKey)
        await again.stop()
        let confirmed = again.savedFolders
        XCTAssertEqual(confirmed, [secret.folderID])
        let otherFolder = SyncCipher(folderID: UUID().uuidString)
        await keys.save(otherFolder)
        await again.forget(confirmed)
        await again.forget(confirmed)
        let remaining = await keys.savedFolders()
        XCTAssertEqual(remaining, [otherFolder.folderID])
        await again.prepareKeyOptions()
        XCTAssertEqual(again.savedFolders, remaining)
        await again.select(dir, for: .join)
        let rejoin = try XCTUnwrap(again.pairing)
        XCTAssertFalse(rejoin.returning)
        try await again.confirm(rejoin, input: secret.groups.joined())
        let returned = try await reopened.agreement()
        XCTAssertEqual(returned?.installation, stopped?.installation, "本机主动遗忘密钥后仍有写入回执")
        for file in files { XCTAssertEqual(try reopened.media.load(file), bytes) }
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
        try await run(first)
        XCTAssertTrue(fm.fileExists(atPath: media.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, 3)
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
        await sync.select(occupied, for: .create)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(sync.message, FolderFailure.occupied.localizedDescription)
        XCTAssertEqual(try Data(contentsOf: doc), Data([1, 2, 3]))
        let alias = try makeFolder(root, name: "链接目录")
        try fm.createSymbolicLink(at: alias.appending(path: "Cijian.sync"), withDestinationURL: doc)
        await sync.select(alias, for: .join)
        XCTAssertNil(sync.pairing)
        XCTAssertEqual(try Data(contentsOf: doc), Data([1, 2, 3]))

        let dir = try makeFolder(root)
        let entry = try await Sample.write(a, [Sample.note("只给指定的目录")])
        await sync.select(dir, for: .create)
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
        await sync.select(own, for: .renew)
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

    func testDamagedPageDefersCleanupButHealthyDaysTravelBothWays() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let a = try JournalStore(folder: root.appending(path: "a"))
        let b = try JournalStore(folder: root.appending(path: "b"))
        let first = FolderSync(store: a, keys: MemorySecrets())
        let second = FolderSync(store: b, keys: MemorySecrets())
        let key = try await create(dir, using: first)
        try await join(dir, using: second, secret: key)
        func pages() throws -> [String] {
            try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("page-") }.sorted()
        }
        let t = Sample.midday
        let old = try await Sample.write(a, [Sample.note("待修复")], at: t - 2 * 86400)
        try await run(first)
        let page = dir.appending(path: try XCTUnwrap(pages().first))
        let saved = try Data(contentsOf: page)
        let incoming = try await Sample.write(a, [Sample.note("发给乙")], at: t - 86400)
        try await run(first)
        let local = try await Sample.write(b, [Sample.note("发给甲")], at: t)
        try Data([0]).write(to: page)
        await second.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        XCTAssertEqual(second.message, FolderFailure.invalidObject.localizedDescription)
        XCTAssertEqual(second.lastChange?.changes, SyncChanges(received: 1, written: 1))
        XCTAssertTrue(try XCTUnwrap(second.changeSummary).hasPrefix("部分完成"))
        let partial = try await b.days()
        XCTAssertEqual(partial, [local.day, incoming.day])
        let after = try pages()
        XCTAssertEqual(after.count, 3)
        XCTAssertEqual(try Data(contentsOf: page), Data([0]))
        try await run(first)
        let received = try await a.entry(local.day)
        XCTAssertEqual(received, local)
        await second.update(manual: true) { XCTFail() }
        XCTAssertEqual(try pages(), after)
        try saved.write(to: page)
        let conflict = dir.appending(path: "page-冲突副本.cij")
        try Data([1]).write(to: conflict)
        await second.update(manual: true, cleanup: FolderCleanup(archive: nil)) {}
        XCTAssertEqual(second.message, FolderFailure.invalidObject.localizedDescription)
        let repaired = try await b.entry(old.day)
        XCTAssertEqual(repaired?.passages, old.passages)
        XCTAssertEqual(try pages().count, 4)
        try fm.removeItem(at: conflict)
        try await run(second)
        XCTAssertEqual(try pages(), after)

        // A damaged copy must not turn a known missing current page into
        // implicit permission to reconstruct or retire it.
        try fm.moveItem(at: page, to: conflict)
        await second.update(manual: true) { XCTFail() }
        XCTAssertEqual(second.message, FolderFailure.missingPage.localizedDescription)
        XCTAssertEqual(try Data(contentsOf: conflict), saved)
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
        XCTAssertEqual(resumed.message, FolderFailure.missingPage.localizedDescription)
        let after = try await b.entry(original.day)
        XCTAssertEqual(after, final)
    }
}
