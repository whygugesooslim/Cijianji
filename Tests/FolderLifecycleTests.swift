import DiaryDomain
import XCTest
@testable import Diary

extension FolderSyncTests {
    func testRestoringLegacyWriterWhenStoppedOrInterruptedAfterRecoveringTheKey() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root), original = root.appending(path: "出发前")
        let old = try JournalStore(folder: original)
        let first = FolderSync(store: old, keys: MemorySecrets())
        let key = try await create(dir, using: first)
        let day = try await Sample.write(old, [Sample.note("出发前的晚霞")]).day
        try await run(first)
        let previous = try await old.agreement()
        for stopped in [false, true] {
            if stopped { await first.stop() }
            let copy = root.appending(path: UUID().uuidString)
            try fm.copyItem(at: original, to: copy)
            try fm.removeItem(at: copy.appending(path: FolderWriter.name))
            try JournalDatabase(folder: copy).execute("DELETE FROM meta WHERE key='folder.writer'")
            let keys = MemorySecrets()
            if !stopped {
                let recovering = FolderSync(store: try JournalStore(folder: copy), keys: keys)
                await keys.interruptAfterSaving()
                do { try await join(dir, using: recovering, secret: key); XCTFail() }
                catch is CancellationError {}
                let saved = await keys.load(key.folderID)
                XCTAssertNotNil(saved)
            }
            let restored = try JournalStore(folder: copy)
            let sync = FolderSync(store: restored, keys: keys)
            try await join(dir, using: sync, secret: key)
            try await run(sync)
            let recovered = try await restored.agreement()
            XCTAssertNotEqual(recovered?.installation, previous?.installation, "stopped=\(stopped)")
            XCTAssertNil(sync.lastChange)
            let item = try await restored.entry(day)
            XCTAssertEqual(item?.passages.first?.plainText, "出发前的晚霞")
        }
    }

    func testMigratedLibraryRejoinsAsIndependentWriterWithoutForgettingHistory() async throws {
        try await checkMigratedWriter(legacy: false)
        try await checkMigratedWriter(legacy: true)
    }

    private func checkMigratedWriter(legacy: Bool) async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let original = root.appending(path: "旧机"), copy = root.appending(path: "新机")
        let old = try JournalStore(folder: original)
        let first = FolderSync(store: old, keys: MemorySecrets())
        let key = try await create(dir, using: first)
        let t = Sample.midday, draft = Sample.note("两台都已读到")
        let day = try await Sample.write(old, [draft]).day
        try await run(first)
        let receipt = original.appending(path: FolderWriter.name)
        XCTAssertEqual(try receipt.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try fm.copyItem(at: original, to: copy)
        if legacy {
            try fm.removeItem(at: copy.appending(path: FolderWriter.name))
            try JournalDatabase(folder: copy).execute("DELETE FROM meta WHERE key='folder.writer'")
        }
        let previous = try await old.agreement()
        let new = try JournalStore(folder: copy)
        let second = FolderSync(store: new, keys: MemorySecrets())
        try await join(dir, using: second, secret: key)
        let joined = try await new.agreement()
        XCTAssertNotEqual(previous?.installation, joined?.installation)
        try await run(second)
        XCTAssertNil(second.lastChange, "换机不应重传已确认的整库")

        // Both connections publish without seeing the other's changes.
        let vault = try await FolderVault.open(XCTUnwrap(first.link))
        let prior = try await vault.inventory().pages
        let one = Sample.note("在旧机上补写", at: t + 1)
        var two = Sample.note("在新机上补写", at: t + 2)
        try await Sample.write(old, [draft, one], at: t + 1)
        try await Sample.write(new, [draft, two], at: t + 2)
        try await run(first)
        let pages = try await vault.inventory().pages
        let delayed = try XCTUnwrap(pages.subtracting(prior).first)
        let file = dir.appending(path: "page-\(delayed).cij")
        let data = try Data(contentsOf: file)
        try fm.removeItem(at: file)
        try await run(second)
        if legacy {
            // The later revision on the new device must not suppress the
            // missing earlier revision from the other physical writer.
            two.blocks[0].text = "新机第二次补写"
            two.modifiedAt = t + 3
            try await Sample.write(new, [draft, two], at: t + 3)
            try await run(second)
        }
        try data.write(to: file, options: .withoutOverwriting)
        let third = try JournalStore(folder: root.appending(path: "空库"))
        let receiver = FolderSync(store: third, keys: MemorySecrets())
        try await join(dir, using: receiver, secret: key)
        for client in [receiver, first, second, receiver] { try await run(client) }
        for store in [old, new, third] {
            let result = try await store.entry(day)
            XCTAssertEqual(result?.passages, [draft, one, two])
        }
    }

    func testRevertingOnlyTheDatabaseCannotReuseOfflineRevision() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let folder = MemoryFolder()
        let source = root.appending(path: "原库")
        let database = source.appending(path: "Journal.sqlite")
        let backup = root.appending(path: "还原点")
        let draft = Sample.note("出发前"), one = Sample.note("到车站", at: Sample.midday + 1)
        let two = Sample.note("重新开机以后", at: Sample.midday + 2)
        let day = Day(Sample.midday, zone: .gmt)
        let writer: UUID?
        do {
            let store = try JournalStore(folder: source)
            try await store.enableTestFolder()
            try await Sample.write(store, [draft])
            try await store.synchronize(with: folder)
            writer = try await store.agreement()?.installation
            try fm.copyItem(at: database, to: backup)
            try await Sample.write(store, [draft, one], at: Sample.midday + 1)
            try await store.synchronize(with: folder)
        }
        try fm.removeItem(at: database)
        try fm.copyItem(at: backup, to: database)
        let recovered = try JournalStore(folder: source)
        try await Sample.write(recovered, [draft, two], at: Sample.midday + 2)
        await folder.delayNewestPageOnce()
        try await recovered.synchronize(with: folder)
        let newID = try await recovered.agreement()?.installation
        XCTAssertNotEqual(writer, newID)
        let reader = try JournalStore(folder: root.appending(path: "接收"))
        try await reader.enableTestFolder()
        for store in [reader, recovered, reader] {
            try await store.synchronize(with: folder)
            let entry = try await store.entry(day)
            XCTAssertEqual(entry?.passages, [draft, one, two])
        }
    }

    func testStopCancelsPendingFileCoordinationAndDrainsTheTransfer() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "writer"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        _ = try await create(dir, using: sync)
        let marker = dir.appending(path: FolderVault.marker)
        let release = DispatchSemaphore(value: 0)
        let (started, ready) = AsyncStream<Void>.makeStream()
        let holder = Task.detached {
            try await withCheckedThrowingContinuation { (exit: CheckedContinuation<Void, Error>) in
                DispatchQueue.global().async {
                    var error: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: marker, options: .forReplacing, error: &error) { _ in
                        ready.yield()
                        if release.wait(timeout: .now() + 5) == .timedOut { XCTFail("取消没有解除读等待") }
                    }
                    ready.finish()
                    if let error { exit.resume(throwing: error) } else { exit.resume() }
                }
            }
        }
        defer { release.signal() }
        for await _ in started { break }
        let pass = Task { await sync.update(manual: true) {} }
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(sync.running)
        await sync.stop()
        XCTAssertFalse(sync.enabled)
        let stopped = try await store.agreement()
        XCTAssertNil(stopped?.link)
        await pass.value
        XCTAssertFalse(sync.running)
        release.signal()
        try await holder.value
        XCTAssertNil(sync.message)
        XCTAssertNil(sync.lastCheck)
    }

    func testStopWaitsForAnAlreadyCommittedDayAndRejectsStaleRenewal() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let source = try JournalStore(folder: root.appending(path: "source"))
        let first = FolderSync(store: source, keys: MemorySecrets())
        let key = try await create(dir, using: first)
        let day = try await Sample.write(source, [Sample.note("已经落盘")])
        try await run(first)
        let store = try JournalStore(folder: root.appending(path: "receiver"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        try await join(dir, using: sync, secret: key)
        let expected = try await SyncAgreement.Connection(store.agreement())
        let (released, gate) = AsyncStream<Void>.makeStream()
        let refresh = Task { for await _ in released { break } }
        defer { gate.finish() }
        let (committed, notice) = AsyncStream<Void>.makeStream()
        let pass = Task {
            defer { notice.finish() }
            await sync.update(manual: true) { notice.yield(); await refresh.value }
        }
        var entered = false
        for await _ in committed { entered = true; break }
        XCTAssertTrue(entered)
        let stop = Task { await sync.stop() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(sync.configuring && sync.enabled)
        gate.finish()
        await stop.value
        await pass.value
        XCTAssertFalse(sync.enabled || sync.running || sync.configuring)
        let kept = try await store.entry(day.day)
        XCTAssertEqual(kept, day)
        do {
            try await store.chooseSync(folderID: key.folderID, link: expected.link, replacing: expected)
            XCTFail("过期的续权不能恢复已关闭的连接")
        } catch FolderFailure.changedFolder {}
        let final = try await store.agreement()
        XCTAssertNil(final?.link)
        XCTAssertNil(sync.lastChange)
    }

    func testPresenterReconnectsAfterDirectoryIsTemporarilyMissing() async throws {
        let root = Sample.root()
        defer { try? fm.removeItem(at: root) }
        let dir = try makeFolder(root)
        let store = try JournalStore(folder: root.appending(path: "receiver"))
        let sync = FolderSync(store: store, keys: MemorySecrets())
        _ = try await create(dir, using: sync)
        let link = try XCTUnwrap(sync.link)
        let marker = dir.appending(path: FolderVault.marker)
        let data = try Data(contentsOf: marker)
        try fm.removeItem(at: dir)
        let watch = Task {
            try await FolderAccess.observe(link, observer: sync.observer) {
                await sync.update(manual: false) {}
            }
        }
        defer { watch.cancel() }
        try await Task.sleep(for: .milliseconds(180))
        _ = try makeFolder(root)
        try data.write(to: marker)
        let deadline = ContinuousClock.now + .seconds(4)
        while sync.lastCheck == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertNotNil(sync.lastCheck, sync.message ?? "")
        watch.cancel()
        do { try await watch.value } catch is CancellationError {}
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
        let ownLink = try XCTUnwrap(first.link)
        let own = Task {
            try await FolderAccess.observe(ownLink, observer: first.observer) {
                XCTFail("发布本机批次不应唤起第二次同步")
            }
        }
        let observer = Task {
            try await FolderAccess.observe(link, observer: second.observer) {
                await second.update(manual: false) {}
            }
        }
        defer { observer.cancel(); own.cancel() }
        func listening() -> Bool {
            NSFileCoordinator.filePresenters.filter { $0.presentedItemURL?.lastPathComponent == dir.lastPathComponent
                && $0.presentedItemURL?.deletingLastPathComponent().lastPathComponent == root.lastPathComponent }.count == 2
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
        own.cancel()
        do { try await own.value } catch is CancellationError {}
        do { try await observer.value } catch is CancellationError {}
        XCTAssertFalse(listening())
    }
}
