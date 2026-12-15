import XCTest
@testable import Diary

private actor MemoryCloud: JournalCloud {
    private var id = "A"
    private var entries = [(key: String, bytes: Data)]()
    private var objects = [String: Data]()
    private(set) var puts = 0
    private(set) var fetches = 0

    func accountID() -> String { id }
    func switchAccount() { id = "B" }
    func changes(since token: Data?) -> CloudBatch {
        let offset = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        var changes = [String: Data]()
        for element in entries.dropFirst(offset) { changes[element.key] = element.bytes }
        return CloudBatch(records: changes, token: Data(String(entries.count).utf8))
    }
    func put(_ data: Data, id: String) {
        puts += 1
        objects[id] = data
        if id.hasPrefix("entry-") { entries.append((id, data)) }
    }
    func fetch(id: String) -> Data? {
        fetches += 1
        return objects[id]
    }
}

@MainActor
final class SynchronizationTests: XCTestCase {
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
        let note = Sample.note("留在备份里的那段话")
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
        let report = try await a.restore(archive.file, password: "恢复")
        XCTAssertEqual(report.added, 1)
        for store in [a, b, a, b, a] { try await store.synchronize(with: cloud) }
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
            let cloud = MemoryCloud()
            var fixed = JournalEntry(day: base.day, passages: [second])
            fixed.seal(at: Sample.midday + 10)
            let removed = JournalEntry(day: base.day, removals: [first.id: Sample.midday + 20])
            try await store.chooseSync(enabled: true, account: "A")
            await cloud.put(try JSONEncoder().encode(fixed), id: "entry-\(order)")
            await cloud.put(try JSONEncoder().encode(removed), id: "entry-\(1 - order)")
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
        await cloud.switchAccount()
        do { try await b.synchronize(with: cloud); XCTFail() } catch CloudVault.Failure.changedAccount {}
        let after = await cloud.puts
        XCTAssertEqual(writes, after)
        let retained = try await b.days()
        XCTAssertEqual(retained.count, 1)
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
        await cloud.put(try JSONEncoder().encode(entry), id: "entry-missing")
        do { try await store.synchronize(with: cloud); XCTFail() } catch JournalFailure.unavailableMedia {}
        let pending = try await store.agreement()
        XCTAssertEqual(pending, original)
        let absent = try await store.days()
        XCTAssertTrue(absent.isEmpty)
        let invalid = JournalEntry(day: entry.day, passages: [audio, audio])
        await cloud.put(try JSONEncoder().encode(invalid), id: "entry-missing")
        do { try await store.synchronize(with: cloud); XCTFail() } catch JournalFailure.invalid {}
        let retry = try await store.agreement()
        XCTAssertEqual(retry, original)
    }
}
