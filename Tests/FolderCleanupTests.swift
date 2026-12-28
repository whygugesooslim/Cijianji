import DiaryDomain
import XCTest
@testable import Diary

extension FolderSyncTests {
    func testEqualSnapshotsKeepAllKnownLocationsWithoutReplayingHistory() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        for packedFirst in [true, false] {
            let remote = MemoryFolder()
            let folder = root.appending(path: UUID().uuidString)
            let store = try JournalStore(folder: folder)
            try await store.enableTestFolder()
            let db = try JournalDatabase(folder: folder)
            func payload(_ i: Int) throws -> Data {
                let t = Sample.midday + Double(i) * 86_400
                let entry = JournalEntry(day: Day(t, zone: .gmt), passages: [Sample.note("记 \(i)", at: t)])
                return try remote.cipher.snapshot(SyncSnapshot(entry: entry, proofs: [:], revision: 1), id: "entry-\(i)")
            }
            let one = ["entry-1": try payload(1)]
            let two = ["entry-2": try payload(2)]
            let pack = one.merging(two) { $1 }
            let pages = packedFirst ? [pack, one, two] : [one, two, pack]
            for page in pages { _ = try await remote.writePage(page) }
            _ = try await remote.writePage(["entry-3": payload(3)])
            try await store.synchronize(with: remote)
            let wide = packedFirst ? 0 : 2
            let narrow = packedFirst ? 1 : 0
            XCTAssertEqual(try db.sourcePage("entry-1"), String(format: "%08d", wide))
            let initialReads = await remote.offsets
            // The chosen page is temporarily evicted or disappears. No
            // other verified part of the reader's history needs downloading.
            await remote.setPages(missing: packedFirst ? narrow : wide, waiting: 3)
            try await store.synchronize(with: remote)
            let reads = await remote.offsets
            XCTAssertEqual(reads, initialReads)
            XCTAssertEqual(try db.sourcePage("entry-1"), String(format: "%08d", packedFirst ? wide : narrow))
            await remote.setPages()
            try await store.synchronize(with: remote)
            XCTAssertEqual(try db.sourcePage("entry-1"), String(format: "%08d", wide))
        }
    }

    func testEvictedReplacementWaitsWithoutReseeding() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let remote = MemoryFolder()
        let store = try JournalStore(folder: root)
        try await store.enableTestFolder()
        let entry = try await Sample.write(store, [Sample.note("等新批次到齐")])
        try await store.synchronize(with: remote)
        let page = try await remote.readPage("00000000")
        _ = try await remote.writePage(page)
        await remote.setPages(missing: 0, waiting: 1)
        do { try await store.synchronize(with: remote); XCTFail() }
        catch FolderFailure.waiting {}
        await remote.setPages(missing: 0)
        try await store.synchronize(with: remote)
        let stored = try await store.entry(entry.day)
        XCTAssertEqual(stored, entry)
        let puts = await remote.puts
        XCTAssertEqual(puts, 2)
    }

    func testCompactionDropsSupersededMembersOfPackedPages() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "a"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        let key = try await create(dir, using: sync)
        let vault = try await FolderVault.open(XCTUnwrap(sync.link))
        let db = try JournalDatabase(folder: root.appending(path: "a"))
        let day = Day(Sample.midday, zone: .gmt)
        var entries = [JournalEntry]()
        for i in 0..<32 {
            let t = Sample.midday + Double(i) * 86_400
            let entry = JournalEntry(day: Day(t, zone: .gmt), passages: [Sample.note("旧 \(i)", at: t)])
            entries.append(entry)
            try db.put(entry, dirty: true)
        }
        try await run(sync)
        let old = try await vault.inventory().pages
        XCTAssertEqual(old.count, 1)
        for var entry in entries.dropFirst() {
            try entry.setContent([], at: Sample.midday + 40 * 86_400)
            try db.put(entry, dirty: true)
        }
        try await run(sync)
        let result = try await store.tidy(vault, cipher: key, request: FolderCleanup(archive: nil))
        XCTAssertTrue(old.isSubset(of: result.removed))
        let now = try await vault.inventory()
        var count = 0
        for page in now.pages { count += try await vault.readPage(page).count }
        XCTAssertEqual(count, 32)
        let repeated = try await store.tidy(vault, cipher: key, request: FolderCleanup(archive: nil))
        XCTAssertTrue(repeated.added.isEmpty && repeated.removed.isEmpty)
        let receiver = try JournalStore(folder: root.appending(path: "b"))
        let other = FolderSync(store: receiver, keys: MemorySecrets())
        try await join(dir, using: other, secret: key)
        try await run(other)
        let days = try await receiver.days()
        XCTAssertEqual(days, [day])
    }

    func testPeerArchivingDoesNotLeaveGhostsOrBlockADifferentDestination() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let stores = try ["a", "b"].map { try JournalStore(folder: root.appending(path: $0)) }
        let a = FolderSync(store: stores[0], keys: MemorySecrets())
        let b = FolderSync(store: stores[1], keys: MemorySecrets())
        let key = try await create(dir, using: a)
        try await join(dir, using: b, secret: key)
        let vault = try await FolderVault.open(XCTUnwrap(a.link))
        let old = MediaFile(name: "旧图.png")
        let recent = (1...24).map { MediaFile(name: "后图\($0).png") }
        let time = Date.now + 31 * 86_400
        for (i, files) in [[old], recent].enumerated() {
            let t = Sample.midday + Double(i) * 86_400
            for (n, file) in files.enumerated() {
                try stores[0].media.save(Data([1, 2, UInt8(i), UInt8(n)]), as: file)
            }
            var part = Sample.note("雨", at: t)
            part.blocks.append(DiaryBlock(kind: .photo, assets: files))
            let day = try await Sample.write(stores[0], [part], at: t).day
            try await run(a)
            try await run(b)
            let ticket = try await stores[0].begin(day, at: t + 1, zone: .gmt)
            try await stores[0].remove(ticket, at: t + 2, zone: .gmt)
            try await run(a)
            try await run(b)
        }
        let peer = try JournalDatabase(folder: root.appending(path: "b"))
        let proof = try XCTUnwrap(peer.originalProof(old.fileName))
        try peer.execute("DELETE FROM original_proofs; UPDATE folder_files SET unused=0")
        let dirA = try makeFolder(root, name: "甲")
        let dirB = try makeFolder(root, name: "乙")
        _ = try await stores[0].tidy(vault, cipher: key, request: FolderCleanup(archive: nil))
        let known = try await vault.inventory().pages
        // The peer archived only the first file. Neither local checkpoint saw that move.
        let result = try await vault.tidy(known: known, candidates: [old.id: proof], cipher: key,
                                          request: FolderCleanup(archive: dirA)) {}
        XCTAssertEqual(result.archived, [old.id])
        await b.update(manual: true) {}
        let count = try await stores[1].agreement()?.candidates
        XCTAssertEqual(count, recent.count)
        let moved = try await stores[1].tidy(vault, cipher: key, request: FolderCleanup(archive: dirB), at: time)
        XCTAssertEqual(moved.archived, Set(recent.map(\.id)))
        XCTAssertEqual(try peer.originalProof(old.fileName), proof)
        XCTAssertNil(try peer.verified(old))
        for file in recent {
            XCTAssertNil(try peer.verified(file))
            XCTAssertTrue(fm.fileExists(atPath: dirB.appending(path: "media-" + file.id.uuidString + ".cij").path))
        }
        XCTAssertFalse(fm.fileExists(atPath: dirB.appending(path: "media-" + old.id.uuidString + ".cij").path))
        // Resume the interrupted operation in a third directory, without
        // an intervening synchronization to prune acknowledgements.
        let other = try makeFolder(root, name: "丙")
        let resumed = try await stores[0].tidy(vault, cipher: key, request: FolderCleanup(archive: other), at: time)
        XCTAssertTrue(resumed.archived.isEmpty)
        XCTAssertEqual(resumed.absent, Set(([old] + recent).map(\.id)))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
    }
}
