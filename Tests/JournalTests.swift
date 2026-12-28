import CryptoKit
import DiaryDomain
import SQLCipher
import XCTest
@testable import Diary

enum Sample {
    static let utc = TimeZone.gmt
    static let midday = Date(timeIntervalSince1970: 1_781_611_200) // 2026-06-16 12:00 UTC
    static func time(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
    static func root() -> URL {
        URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }
    static func note(_ text: String, at time: Date = midday) -> Passage {
        Passage(beganAt: time, modifiedAt: time, blocks: [DiaryBlock(text: text)])
    }
    @discardableResult
    static func write(_ store: JournalStore, _ notes: [Passage], at date: Date = midday,
                      mode: SaveMode = .finish) async throws -> JournalEntry {
        let ticket = try await store.begin(Day(date, zone: utc), at: date, zone: utc)
        return try await store.save(notes, in: ticket, revision: 1, mode: mode, at: date, zone: utc)
    }
}

@MainActor
final class JournalTests: XCTestCase {
    func testRevisitLimitsReadingAndPreloadingAndRestoresOrdinaryOrder() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let today = Day(.now)
        let years = (1...12).compactMap { Day(String(today.year - $0) + today.description.suffix(6)) }
        let recent = years[0], old = years[2]
        let dates = [old, recent].flatMap { day in
            [day.date(in: .gmt), day.date(in: .gmt).addingTimeInterval(86_400)]
        }
        for time in dates {
            try await Sample.write(store, [Sample.note("往事", at: time)], at: time, mode: .seal)
        }
        let book = Notebook(store: store, locate: false)
        try await book.load()
        XCTAssertEqual(book.pastYears, [recent, old])
        let original = try XCTUnwrap(book.focus)
        let bookmark = SkyBookmark(day: original, offset: 0.12, time: 9)
        let visit = Notebook.Revisit(source: .home, today: today, bookmark: bookmark)
        do {
            try await book.read(original, revisit: visit)
            XCTFail("无关日期不应进入那年今日")
        } catch is CancellationError {}
        XCTAssertNil(book.revisit)
        book.requestRead(recent, revisit: visit)
        book.cancelRead()
        await Task.yield()
        XCTAssertNil(book.revisit)
        try await book.read(recent, revisit: visit)
        for _ in 0..<100 where book.entryCache[old] == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(book.entryCache.keys), [recent, old])
        XCTAssertNil(book.neighbor(of: recent, older: false))
        try await book.step(older: true)
        XCTAssertEqual(book.page?.day, old)
        XCTAssertNil(book.neighbor(of: old, older: true))
        XCTAssertEqual(book.focus, original)
        XCTAssertEqual(book.skyOrigin?.offset, bookmark.offset)
        book.requestClose()
        book.close()
        XCTAssertNil(book.revisit)
        try await book.read(recent)
        XCTAssertEqual(book.neighbor(of: recent, older: true), book.days[2])
        let stored = try await store.days()
        XCTAssertEqual(stored, book.days)
    }

    func testActualTimeSurvivesEditingTravelAndRestart() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let zone = try XCTUnwrap(TimeZone(identifier: "Africa/Johannesburg"))
        let opening = Sample.time("2026-12-15T00:33:00+02:00")
        let ink = opening.addingTimeInterval(600)
        let ticket = try await store.begin(at: opening, zone: zone)
        XCTAssertEqual(ticket.day.description, "2026-12-14")
        let blank = try await store.save([Passage()], in: ticket, revision: 0, mode: .draft, at: opening, zone: zone)
        XCTAssertTrue(blank.isEmpty)
        let days = try await store.days()
        XCTAssertTrue(days.isEmpty)

        let memo = Passage(city: "开普敦", place: "码头", blocks: [DiaryBlock(text: "傍晚")])
        let first = try await store.save([memo], in: ticket, revision: 1, mode: .draft, at: ink, zone: zone)
        let draftHits = try await store.matches("傍晚")
        XCTAssertEqual(draftHits.map(\.id), [ticket.day])
        var changed = first.passages[0]
        changed.beganAt = opening
        changed.offsetSeconds = 0
        changed.blocks[0].text = "晚风吹过"
        changed.modifiedAt = ink.addingTimeInterval(180)
        let done = try await store.save([changed], in: ticket, revision: 2, mode: .finish, at: ink, zone: zone)
        XCTAssertEqual(done.passages[0].signature, "12 月 15 日　00:43　开普敦")
        let reopened = try JournalStore(folder: root)
        let entry = try await reopened.entry(ticket.day)
        XCTAssertEqual(entry, done)
        let stale = try await reopened.matches("傍晚")
        XCTAssertTrue(stale.isEmpty)
        let hits = try await reopened.matches("风吹")
        XCTAssertEqual(hits.map(\.id), [ticket.day])
        XCTAssertEqual(hits.first?.excerpt, "晚风吹过")
        XCTAssertEqual(hits.first?.late, false)
    }

    func testSaveKeepsAnExistingPageWithDuplicatePassageIDsIntact() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let part = Sample.note("旧页")
        let old = JournalEntry(day: Day(Sample.midday, zone: .gmt), passages: [part, part])
        try db.put(old)
        db.close()
        let store = try JournalStore(folder: root)
        do {
            try await Sample.write(store, [part])
            XCTFail("旧页的段号重复时不能覆盖原文")
        } catch JournalFailure.invalid {}
        let saved = try await store.entry(old.day)
        XCTAssertEqual(saved, old)
    }

    func testSearchPreservesShortWordsOriginalExcerptsAndPassageOrder() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let window = WritingWindow(now: Sample.midday, zone: .gmt)
        let caption = "西湖" + String(repeating: "雨", count: 70)
        var note = Sample.note("旧甲乙丙丁戊己庚")
        note.blocks.append(DiaryBlock(kind: .photo, text: caption, assets: [MediaFile(name: "湖.jpg")]))
        let original = "Cafe\u{301} 100%_"
        var today = JournalEntry(day: window.today, passages: [note, Sample.note(original), Sample.note("CAFE"),
            Sample.note("神奇"), Sample.note("神话"), Sample.note("神真秘。洗\u{FE0F}了个脚")])
        today.seal(at: Sample.midday)
        today.late = [Sample.note("又到西湖", at: Sample.midday + 1)]
        var yesterday = JournalEntry(day: window.yesterday, passages: [Sample.note("100元")])
        yesterday.seal(at: Sample.midday)
        yesterday.late = [Sample.note("西湖边", at: Sample.midday + 1)]
        do {
            let db = try JournalDatabase(folder: root)
            try db.put(today)
            try db.put(yesterday)
            XCTAssertThrowsError(try db.transaction { () -> Void in
                try db.put(JournalEntry(day: window.today))
                throw JournalFailure.invalid
            })
        }

        let store = try JournalStore(folder: root)
        let hits = try await store.matches(" 西湖\n")
        XCTAssertEqual(hits.map(\.id), [window.today, window.yesterday])
        XCTAssertEqual(hits.map(\.late), [false, true])
        XCTAssertEqual(hits.map(\.excerpt), ["甲乙丙丁戊己庚 " + String(caption.prefix(58)), "西湖边"])
        let folded = try await store.matches("CAFE")
        XCTAssertEqual(folded.map { Array($0.excerpt.utf8) }, [Array(original.utf8)])
        for (query, days) in [("湖", [window.today, window.yesterday]), ("庚\n西", [window.today]),
                              ("“庚\n西”", [window.today]), ("100%_", [window.today]), ("神奇", [window.today]),
                              ("神话", [window.today]), ("神秘", [window.today]), ("洗脚", [window.today]),
                              ("雨\nCafe", [window.today]), ("“雨\nCafe”", []), (" \n ", [])] {
            let results = try await store.matches(query)
            XCTAssertEqual(results.map(\.id), days, query)
        }
    }

    func testChineseSearchRanksExactDaysBeforeNearbyWords() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let days = (0..<5).map { Day(Sample.midday - Double($0) * 86_400, zone: .gmt) }
        let newest = "☀️回来洗了个脚。想了又想。去杭州看大雪。"
        do {
            let db = try JournalDatabase(folder: root)
            try db.put(JournalEntry(day: days[0], passages: [Sample.note(newest)]))
            let photo = DiaryBlock(kind: .photo, text: "洗了个热脚", assets: [MediaFile(name: "浴室.jpg")])
            try db.put(JournalEntry(day: days[1], passages: [Passage(blocks: [photo])]))
            var sealed = JournalEntry(day: days[2], passages: [Sample.note("洗过脚")])
            sealed.seal(at: Sample.midday)
            sealed.late = [Sample.note("洗脚", at: Sample.midday + 1)]
            try db.put(sealed)
            try db.put(JournalEntry(day: days[3], passages: [Sample.note("洗脚盆")]))
            // A complex non-match still enters the Swift matcher after the exact prefix is complete.
            let excluded = "洗了小猫的脚。洗，脚。洗\n脚。洗A脚。脚要洗。想去杭州看场大雪。洗\u{FE0F}"
            try db.put(JournalEntry(day: days[4], passages: [Sample.note(excluded), Sample.note("脚")]))
        }
        let store = try JournalStore(folder: root)
        let hits = try await store.matches("洗脚")
        XCTAssertEqual(hits.map(\.id), [days[2], days[3], days[0], days[1]])
        XCTAssertEqual(hits.map(\.excerpt), ["洗脚", "洗脚盆", newest, "洗了个热脚"])
        XCTAssertEqual(hits.map(\.late), [true, false, false, false])
        XCTAssertEqual(hits.map { hit in
            String(hit.excerpt.enumerated().compactMap { hit.highlighted.contains($0.offset) ? $0.element : nil })
        }, Array(repeating: "洗脚", count: hits.count))
        var batches = [[Day]]()
        for try await rows in store.searchResults("洗脚", first: 2) { batches.append(rows.map(\.id)) }
        XCTAssertEqual(batches, [[days[2], days[3]], hits.map(\.id)])
        for word in ["想想", "去看雪"] {
            let results = try await store.matches(word)
            XCTAssertEqual(results.map(\.id), [days[0]], word)
        }
    }

    func testPlacesAndMediaCoverOldIndexesDraftsAndTextlessPages() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let one = Day(Sample.midday), two = Day(Sample.midday - 86400)
        let audio = DiaryBlock(kind: .audio, assets: [MediaFile(name: "长录音.m4a")])
        let sketch = DiaryBlock(kind: .drawing, assets: [MediaFile(name: "画.png")])
        let photo = DiaryBlock(kind: .photo, text: "春雨", assets: [MediaFile(name: "未下载.jpg")])
        var first = JournalEntry(day: one, passages: [Passage(city: "杭州", place: "咖啡馆", blocks: [audio]),
                                                      Passage(blocks: [photo])])
        first.seal(at: Sample.midday)
        first.late = [Passage(city: "苏州", place: "Café", blocks: [sketch])]
        let second = JournalEntry(day: two, passages: [Passage(blocks: [audio])])
        try db.put(first)
        try db.put(second)
        func check(_ line: UInt = #line) throws {
            XCTAssertEqual(try db.matches("杭州", media: .photo).map(\.id), [one], line: line)
            XCTAssertEqual(try db.matches("咖啡", media: .audio).map(\.excerpt), ["咖啡馆"], line: line)
            XCTAssertEqual(try db.matches("苏州", media: .drawing).map(\.late), [true], line: line)
            XCTAssertEqual(try db.matches("", media: .drawing).map(\.late), [true], line: line)
            XCTAssertEqual(try db.matches("", media: .audio).map(\.id), [one, two], line: line)
            XCTAssertEqual(try db.matches("", media: .photo).map(\.id), [one], line: line)
            XCTAssertEqual(try db.matches("春雨", media: .audio).map(\.id), [one], line: line)
            XCTAssertTrue(try db.matches("州咖").isEmpty, line: line)
            XCTAssertTrue(try db.matches("").isEmpty, line: line)
            let folded = try XCTUnwrap(db.matches("CAFE").first)
            XCTAssertEqual(folded.excerpt, "Café", line: line)
            XCTAssertEqual(Array(folded.highlighted), [0, 1, 2, 3], line: line)
        }
        try check()
        // 1.9 has day_info, partial search_text, and no media mask.
        try db.execute("DELETE FROM search_media; DELETE FROM search_text WHERE part % 3 != 0")
        try check()
        XCTAssertFalse(try db.indexBatch())
        try check()
        try db.put(first, draft: true)
        try check()
        try db.finishIndex(first)
        try check()
        try db.put(JournalEntry(day: one, passages: [Sample.note("改写")]))
        XCTAssertEqual(try db.matches("", media: .audio).map(\.id), [two])
        XCTAssertTrue(try db.matches("杭州").isEmpty)
        XCTAssertTrue(try db.matches("改写", media: .photo).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Media").path))
    }

    func testDeferredIndexAndPruningResumeAfterTheLastOwnerLeaves() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let day = try await Sample.write(store, [Sample.note("没有索引的旧稿")]).day
        let probe = try JournalDatabase(folder: root)
        let vault = MediaVault(directory: store.media.directory)
        for writing in [true, false] {
            let orphan = MediaFile(name: "旧文件.png")
            try vault.save(Data([1]), as: orphan)
            vault.endEditing()
            let ticket = writing ? try await store.begin(at: Sample.midday + 86400, zone: .gmt) : nil
            if !writing { await store.beginTransfer() }
            try probe.execute("DELETE FROM search_media; DELETE FROM day_info")
            let indexed = try await store.prepareIndex()
            let pruned = try await store.pruneMedia()
            XCTAssertFalse(indexed || pruned)
            let pass = Task { try await store.maintainLibrary() }
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertNil(try probe.mediaReferences())
            XCTAssertEqual(try vault.load(orphan), Data([1]))
            if let ticket { try await store.abandonOpening(ticket) }
            else { await store.endTransfer() }
            let completed = try await pass.value
            XCTAssertTrue(completed)
            XCTAssertEqual(try probe.query("SELECT 1 FROM search_media WHERE day=?", key: day.description), 1)
            XCTAssertNotNil(try probe.mediaReferences())
            XCTAssertTrue(try vault.isMissing(orphan.fileName))
        }
    }

    func testDraftRetainsReferencesAndFinishOnlyBuildsMissingIndex() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let date = Sample.midday
        let day = Day(date, zone: .gmt)
        let image = MediaFile(name: "伞.jpg")
        var note = Sample.note("洗了个脚")
        note.blocks.append(DiaryBlock(kind: .photo, text: "雨天", assets: [image]))
        try store.media.save(Data([2]), as: image)
        let ticket = try await store.begin(day, at: date, zone: .gmt)
        let first = try await store.save([note], in: ticket, revision: 1, mode: .draft, at: date, zone: .gmt)
        note.blocks[0].text += "。还有一把伞"
        let next = try await store.save([note], in: ticket, revision: 2, mode: .draft, at: date, zone: .gmt)
        let probe = try JournalDatabase(folder: root)
        XCTAssertEqual(try probe.mediaReferences(), Set([image.fileName]))
        XCTAssertEqual(try probe.loadCloudHours(), [day: 12])
        let older = Day(date - 86_400, zone: .gmt)
        try probe.put(JournalEntry(day: older, passages: [Sample.note("洗脚")]))
        XCTAssertEqual(try probe.daysWithPossibleMedia(changedOnly: true), [day])
        let results = try await store.matches("洗脚")
        XCTAssertEqual(results.map(\.id), [older, day])
        let one = try await store.matches("洗脚", limit: 1)
        XCTAssertEqual(one.map(\.id), [older])
        let caption = try await store.matches("雨天")
        XCTAssertEqual(caption.map(\.id), [day])

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(root.appending(path: "Journal.sqlite").path, &db), SQLITE_OK)
        func count(_ table: String) throws -> Int32 {
            var cursor: OpaquePointer?
            defer { sqlite3_finalize(cursor) }
            let sql = "SELECT count(*) FROM \(table) WHERE day='\(day)'"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &cursor, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(cursor), SQLITE_ROW)
            return sqlite3_column_int(cursor, 0)
        }
        XCTAssertEqual(try count("draft_info"), 1)
        XCTAssertEqual(try count("day_info"), 0)
        XCTAssertEqual(try count("search_text"), 0)
        let stop = "CREATE TRIGGER stop_rewrite BEFORE INSERT ON days BEGIN SELECT RAISE(ABORT,'rewrite'); END"
        XCTAssertEqual(sqlite3_exec(db, stop, nil, nil, nil), SQLITE_OK)
        _ = try await store.save([note], in: ticket, revision: 3, mode: .draft, at: date, zone: .gmt)
        let finished = try await store.save([note], in: ticket, revision: 4, mode: .finish, at: date, zone: .gmt)
        XCTAssertEqual(finished, next)
        XCTAssertEqual(try count("draft_info"), 0)
        XCTAssertEqual(try count("day_info"), 1)
        XCTAssertEqual(try count("search_text"), 1)
        try probe.acknowledge(first)
        XCTAssertTrue(try probe.days(changedOnly: true).contains(day))
        try probe.acknowledge(next)
        XCTAssertFalse(try probe.days(changedOnly: true).contains(day))
        XCTAssertEqual(try count("search_text"), 1)
        XCTAssertEqual(try probe.mediaReferences(), Set([image.fileName]))
    }

    func testDraftReorderingRollbackAndLargeIndexBatches() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let day = Day(Sample.midday, zone: .gmt)
        var note = Sample.note(#"原文含 "passages":[]、反斜线 \ 和 👨‍👧"#)
        note.blocks.append(DiaryBlock(kind: .audio, assets: [MediaFile(name: "歌.m4a", waveform: [0.1, 0.7])]))
        var entry = JournalEntry(day: day, passages: [note, Sample.note("乙"), Sample.note("丙")])
        try db.put(entry, draft: true)
        entry.passages.swapAt(0, 1)
        entry.passages[0].blocks[0].text += "修改"
        try db.put(entry, draft: true)
        XCTAssertEqual(db.reusedPassages, 2)
        XCTAssertEqual(try db.entry(day), entry)
        // Editing only the style must invalidate that passage's cached JSON.
        entry.passages[1].blocks[0].styles = [TextRun(start: 0, length: 2, tone: .celadon)]
        try db.put(entry, draft: true)
        XCTAssertEqual(db.reusedPassages, 2)
        XCTAssertEqual(try db.entry(day), entry)
        let version = db.contentVersion
        XCTAssertThrowsError(try db.transaction {
            try db.put(JournalEntry(day: day))
            throw JournalFailure.busy
        })
        XCTAssertEqual(db.contentVersion, version)
        XCTAssertEqual(try db.entry(day), entry)
        entry.passages.removeLast()
        entry.passages[1].blocks[1].assets[0].waveform[0] = 0.6
        try db.put(entry, draft: true)
        XCTAssertEqual(try db.entry(day), entry)
        for offset in 1...3 {
            let day = Day(Sample.midday - Double(offset) * 86_400, zone: .gmt)
            var large = Sample.note("分批补建")
            large.blocks[0].legacyRTF = Data(repeating: 13, count: 900_000)
            try db.put(JournalEntry(day: day, passages: [large]), draft: true)
        }
        XCTAssertTrue(try db.indexBatch())
        XCTAssertEqual(try db.query("SELECT day FROM day_info"), 2)
        XCTAssertEqual(try db.matches("分批").count, 3)
        XCTAssertTrue(try db.indexBatch())
        XCTAssertFalse(try db.indexBatch())
        XCTAssertEqual(try db.query("SELECT day FROM day_info"), 4)
        XCTAssertEqual(try db.matches("分批").count, 3)
    }

    func testAutomaticAndEarlySealsCannotBeReopened() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let am = Sample.time("2026-12-14T02:40:00Z")
        let first = try await store.begin(at: am, zone: .gmt)
        do {
            _ = try await store.save([], in: first, revision: 1, mode: .seal, at: am, zone: .gmt)
            XCTFail("空白被封存")
        } catch JournalFailure.empty { }
        let sealed = try await store.save([Sample.note("一", at: am)], in: first, revision: 2,
                                          mode: .seal, at: am, zone: .gmt)
        XCTAssertNotNil(sealed.sealedAt)
        do { try await store.remove(first, at: am, zone: .gmt); XCTFail() } catch JournalFailure.expired { }
        do { _ = try await store.begin(first.day, at: am, zone: .gmt); XCTFail() } catch JournalFailure.sealed { }
        let second = try await store.begin(at: am, zone: .gmt)
        XCTAssertEqual(second.day.description, "2026-12-14")
        _ = try await store.save([Sample.note("二", at: am)], in: second, revision: 1, mode: .finish, at: am, zone: .gmt)
        try await store.settle(at: am.addingTimeInterval(172_800), zone: .gmt)
        let reopened = try JournalStore(folder: root)
        do { _ = try await reopened.begin(second.day, at: am, zone: .gmt); XCTFail() } catch JournalFailure.sealed { }
        let original = try await reopened.entry(first.day)
        XCTAssertEqual(original, sealed)
    }

    func testAbandonedOpeningAfterMidnightCannotSealNextDay() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let last = Sample.time("2026-05-02T23:59:50Z")
        let later = last + 15
        let previous = Day(last - 86400, zone: .gmt)
        let today = Day(later, zone: .gmt)
        let original = Sample.note("昨天", at: last - 86400)
        let note = Sample.note("今天", at: later)
        do {
            let store = try JournalStore(folder: root)
            try await Sample.write(store, [original], at: last - 86400)
            let opening = try await store.begin(previous, at: last, zone: .gmt)
            try await store.settle(at: later, zone: .gmt)
            try await store.abandonOpening(opening)
            let old = try await store.entry(previous)
            XCTAssertEqual(old?.passages, [original])
            XCTAssertNotNil(old?.sealedAt)
            let next = try await store.begin(today, at: later, zone: .gmt)
            try await store.abandonOpening(opening) // A late cancellation must not affect the new ticket.
            let draft = try await store.save([note], in: next, revision: 1, mode: .draft, at: later, zone: .gmt)
            XCTAssertNil(draft.sealedAt)
            let saved = try await store.save([note], in: next, revision: 2, mode: .finish, at: later, zone: .gmt)
            XCTAssertNil(saved.sealedAt)
        }
        let reopened = try JournalStore(folder: root)
        let editable = try await reopened.begin(today, at: later, zone: .gmt)
        XCTAssertEqual(editable.entry.passages, [note])
        _ = try await reopened.move(note.id, in: editable, at: later, zone: .gmt)
        try await reopened.remove(editable, at: later, zone: .gmt)
    }

    func testInterruptedClosingRetriesOnlyOriginalDayAfterUnlock() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = VaultSession()
        let store = try JournalStore(folder: root, access: access)
        let last = Sample.time("2026-05-02T23:59:50Z")
        let old = try await Sample.write(store, [Sample.note("原稿", at: last - 86400)], at: last - 86400)
        let ticket = try await store.begin(old.day, at: last, zone: .gmt)
        try await store.settle(at: last + 15, zone: .gmt)
        access.lock()
        do { try await store.abandonOpening(ticket); XCTFail() } catch JournalFailure.storage { }
        access.activate(nil)
        let west = try XCTUnwrap(TimeZone(secondsFromGMT: -3600))
        do { _ = try await store.begin(old.day, at: last + 15, zone: west); XCTFail() } catch JournalFailure.sealed {}
        let entry = try await store.entry(old.day)
        XCTAssertEqual(entry?.passages, old.passages)
        XCTAssertEqual(entry?.sealedAt, last + 15)
        let new = try await Sample.write(store, [Sample.note("稍后", at: last)], at: last)
        XCTAssertNil(new.sealedAt)
    }

    func testYesterdayAcrossMidnightOnlyLiveSessionMayFinish() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let now = Sample.time("2026-12-14T23:59:30Z")
        let later = now.addingTimeInterval(1000)
        let day = try XCTUnwrap(Day("2026-12-13"))
        let ticket = try await store.begin(day, at: now, zone: .gmt)
        let part = Sample.note("凌晨", at: now)
        _ = try await store.save([part], in: ticket, revision: 1, mode: .draft, at: now, zone: .gmt)
        try await store.settle(at: later, zone: .gmt)
        let draft = try await store.entry(day)
        XCTAssertNil(draft?.sealedAt)
        do { try await store.remove(ticket, at: later, zone: .gmt); XCTFail() } catch JournalFailure.sealed { }
        let result = try await store.save([part, Sample.note("仍在写", at: later)], in: ticket,
                                          revision: 2, mode: .finish, at: later, zone: .gmt)
        XCTAssertNotNil(result.sealedAt)
        XCTAssertEqual(result.passages.count, 2)
        do { _ = try await store.begin(day, at: later, zone: .gmt); XCTFail() } catch JournalFailure.sealed { }
        let untouched = try XCTUnwrap(Day("2026-12-12"))
        do { _ = try await store.begin(untouched, at: later, zone: .gmt); XCTFail() } catch JournalFailure.sealed { }
    }

    func testInterruptedDraftSealsOnNextProcess() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Sample.time("2026-12-14T23:50:30Z")
        let day = try XCTUnwrap(Day("2026-12-13"))
        do {
            let first = try JournalStore(folder: root)
            let session = try await first.begin(day, at: now, zone: .gmt)
            _ = try await first.save([Sample.note("保存草稿", at: now)], in: session, revision: 1, mode: .draft, at: now, zone: .gmt)
        }
        let second = try JournalStore(folder: root)
        try await second.settle(at: now.addingTimeInterval(900), zone: .gmt)
        let recovered = try await second.entry(day)
        XCTAssertNotNil(recovered?.sealedAt)
        XCTAssertEqual(recovered?.passages.first?.plainText, "保存草稿")
    }

    func testCrossingMidnightCannotBlankPriorEntryOrReopenWhenTravellingWest() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let last = Sample.time("2026-12-14T23:59:00+08:00")
        let after = last + 120
        let day = try XCTUnwrap(Day("2026-12-13"))
        let part = Sample.note("还没有写完", at: last)
        do {
            let store = try JournalStore(folder: root)
            let ticket = try await store.begin(day, at: last, zone: zone)
            _ = try await store.save([part], in: ticket, revision: 1, mode: .draft, at: last, zone: zone)
            let draft = try await store.save([], in: ticket, revision: 2, mode: .draft, at: after, zone: zone)
            XCTAssertEqual(draft.passages, [part])
            XCTAssertNil(draft.sealedAt)
        }
        let restarted = try JournalStore(folder: root)
        XCTAssertTrue(WritingWindow(now: after, zone: .gmt).includes(day))
        do { _ = try await restarted.begin(day, at: after, zone: .gmt); XCTFail() } catch JournalFailure.sealed {}
        let kept = try await restarted.entry(day)
        XCTAssertEqual(kept?.passages, [part])
        XCTAssertNotNil(kept?.sealedAt)

        // A date menu opened just before midnight can still deliver a
        // selection after expiry. Switching must report the retained draft.
        let live = try JournalStore(folder: root.appendingPathComponent("change-day", isDirectory: true))
        let book = Notebook(store: live, locate: false)
        let window = WritingWindow()
        try await book.start(window.yesterday)
        book.replace([Sample.note("午夜前最后一笔", at: .now)])
        await book.flush()
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        try await live.settle(at: tomorrow)
        book.replace([Passage()])
        try await book.switchTo(window.today)
        XCTAssertEqual(book.session?.day, window.today)
        XCTAssertTrue(book.notice?.contains("保留并封存") == true)
        let saved = try await live.entry(window.yesterday)
        XCTAssertEqual(saved?.passages.first?.plainText, "午夜前最后一笔")
        XCTAssertNotNil(saved?.sealedAt)
        try await book.finish()
    }

    func testSecondWriterCannotReplaceDraftOrIndexStaleText() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let a = try JournalStore(folder: root, access: VaultSession(key))
        let b = try JournalStore(folder: root, access: VaultSession(key))
        let now = Sample.midday, day = Day(now, zone: .gmt)
        let first = try await a.begin(day, at: now, zone: .gmt)
        let stale = try await b.begin(day, at: now, zone: .gmt)
        let note = Sample.note("松林")
        let draft = try await a.save([note], in: first, revision: 1, mode: .draft, at: now, zone: .gmt)
        let read = try await b.entry(day)
        XCTAssertEqual(read, draft) // A separate read must not refresh the active edit ticket.
        do {
            _ = try await b.save([Sample.note("海风")], in: stale, revision: 1, mode: .finish, at: now, zone: .gmt)
            XCTFail("旧窗口覆盖了刚存的草稿")
        } catch is EditConflict {}
        let retained = await b.session
        XCTAssertEqual(retained?.id, stale.id)
        try await b.discardConflictedEdit(stale)
        let fresh = try await b.begin(day, at: now, zone: .gmt)
        XCTAssertEqual(fresh.entry, draft)
        var changed = note
        changed.blocks[0].text = "海风"
        let newest = try await b.save([changed], in: fresh, revision: 1, mode: .draft, at: now, zone: .gmt)
        do {
            _ = try await a.save([note], in: first, revision: 2, mode: .finish, at: now, zone: .gmt)
            XCTFail("旧稿不能替新稿完成索引")
        } catch is EditConflict {}
        let reopened = try JournalDatabase(folder: root, key: key)
        XCTAssertEqual(try reopened.entry(day), newest)
        XCTAssertEqual(try reopened.query("SELECT 1 FROM draft_info"), 1)
        XCTAssertEqual(try reopened.query("SELECT 1 FROM search_text"), 0)
        XCTAssertEqual(try reopened.matches("海风").map(\.id), [day])
        XCTAssertTrue(try reopened.matches("松林").isEmpty)
    }

    func testStaleMoveDeleteAndResumedSavePreserveNewerEditsAndRemoval() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = VaultSession(), writer = try JournalStore(folder: root)
        let deleting = try JournalStore(folder: root, access: access)
        let moving = try JournalStore(folder: root)
        let now = Sample.midday, window = WritingWindow(now: now, zone: .gmt)
        var note = Sample.note("一棵树")
        let old = try await Sample.write(writer, [note])
        let deletion = try await deleting.begin(old.day, at: now, zone: .gmt)
        let move = try await moving.begin(old.day, at: now, zone: .gmt)
        note.blocks[0].text = "一片林"
        let latest = try await Sample.write(writer, [note])
        let probe = try JournalDatabase(folder: root)
        try probe.acknowledge(latest)
        do { try await deleting.remove(deletion, at: now, zone: .gmt); XCTFail() } catch is EditConflict {}
        do { _ = try await moving.move(note.id, in: move, at: now, zone: .gmt); XCTFail() } catch is EditConflict {}
        XCTAssertEqual(try probe.entry(old.day), latest)
        XCTAssertNil(try probe.entry(window.yesterday))
        XCTAssertTrue(try probe.days(changedOnly: true).isEmpty)

        try await deleting.discardConflictedEdit(deletion)
        let resume = try await deleting.begin(old.day, at: now, zone: .gmt)
        _ = try await deleting.save([note], in: resume, revision: 1, mode: .draft, at: now, zone: .gmt)
        access.lock()
        await deleting.closeIfLocked()
        let current = try await writer.begin(old.day, at: now, zone: .gmt)
        try await writer.remove(current, at: now, zone: .gmt)
        let removed = try XCTUnwrap(probe.entry(old.day))
        XCTAssertNotNil(removed.removals[note.id])
        access.activate(nil)
        try await deleting.resume()
        do {
            _ = try await deleting.save([note], in: resume, revision: 2, mode: .finish, at: now + 172800, zone: .gmt)
            XCTFail("解锁后用旧稿复活了已删除的日记")
        } catch is EditConflict {}
        XCTAssertEqual(try probe.entry(old.day), removed)
        XCTAssertEqual(try probe.query("SELECT 1 FROM meta WHERE key='closing'"), 0)
    }

    func testChangeDayChecksDestinationWithoutLosingCurrentTicket() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try JournalStore(folder: root), other = try JournalStore(folder: root)
        let now = Sample.midday, window = WritingWindow(now: now, zone: .gmt)
        let current = try await writer.begin(window.today, at: now, zone: .gmt)
        let target = JournalEntry(day: window.yesterday)
        let latest = try await Sample.write(other, [Sample.note("昨天")], at: now - 86400)
        let parts = [Sample.note("今天")]
        do {
            _ = try await writer.changeDay(to: target, from: current, parts: parts, revision: 1, at: now, zone: .gmt)
            XCTFail("换日不能沿用旧预览")
        } catch JournalFailure.busy {}
        let untouched = try await other.entry(window.today)
        XCTAssertNil(untouched)
        let change = try await writer.changeDay(to: latest, from: current, parts: parts, revision: 1, at: now, zone: .gmt)
        XCTAssertEqual(change.previous.passages, parts)
        XCTAssertEqual(change.next.entry, latest)
    }

    func testMoveRejectsReplayAndDeleteAllowsNewEntry() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let now = Sample.midday
        let window = WritingWindow(now: now, zone: .gmt)
        let ticket = try await store.begin(window.today, at: now, zone: .gmt)
        let note = Sample.note("海鸥")
        _ = try await store.save([note], in: ticket, revision: 3, mode: .draft, at: now, zone: .gmt)
        let left = try await store.move(note.id, in: ticket, at: now.addingTimeInterval(1), zone: .gmt)
        XCTAssertTrue(left.isEmpty)
        let moved = try await store.matches("海鸥")
        XCTAssertEqual(moved.map(\.id), [window.yesterday])
        for number in [2, 3] {
            do {
                _ = try await store.save([note], in: ticket, revision: number, mode: .draft, at: now, zone: .gmt)
                XCTFail("过期草稿覆盖移动结果")
            } catch JournalFailure.expired { }
        }
        _ = try await store.save([], in: ticket, revision: 4, mode: .finish, at: now, zone: .gmt)
        let target = try await store.begin(window.yesterday, at: now, zone: .gmt)
        XCTAssertEqual(target.entry.passages.first?.beganAt, note.beganAt)
        try await store.remove(target, at: now.addingTimeInterval(10), zone: .gmt)
        let empty = try await store.days()
        XCTAssertEqual(empty, [])
        let deleted = try await JournalStore(folder: root).matches("海鸥")
        XCTAssertTrue(deleted.isEmpty)
        let next = try await store.begin(window.yesterday, at: now, zone: .gmt)
        XCTAssertTrue(next.entry.isEmpty)
    }

    func testPredictionsFollowVisibleDaysWithoutTouchAndStopUnderPressure() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        for offset in (0..<14).reversed() {
            let time = Sample.midday.addingTimeInterval(-Double(offset) * 86_400)
            try await Sample.write(store, [Sample.note("第 \(offset) 篇", at: time)], at: time, mode: .seal)
        }
        let book = Notebook(store: store, locate: false)
        try await book.load()
        let days = book.days
        XCTAssertEqual(days.count, 14)
        let camera = Array(days[4...12])
        book.updateVisibleDays(camera)
        for _ in 0..<100 where book.entryCache.count < 7 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(book.entryCache.keys), Set(camera.prefix(7)))
        try await book.read(days[8])
        for _ in 0..<100 where book.entryCache.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(book.entryCache.keys), Set(days[7...9]))
        book.pausePredictions(true)
        for day in days.prefix(6) {
            try await book.read(day)
            XCTAssertEqual(book.page?.day, day)
            XCTAssertTrue(book.entryCache.isEmpty)
        }
        book.pausePredictions(false)
        for _ in 0..<100 where book.entryCache.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(book.entryCache.keys), [days[4], days[6]])
        book.requestRead(days[8])
        book.cancelRead()
        await Task.yield()
        XCTAssertEqual(book.page?.day, days[5])
    }

    func testDebouncedSaveAndPageRelease() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        var book: Notebook? = Notebook(store: store, locate: false)
        weak var reference: Notebook?
        reference = book
        try await book?.load()
        try await book?.start()
        let day = try XCTUnwrap(book?.session?.day)
        var text = try XCTUnwrap(book?.passages)
        XCTAssertNil(text.first?.beganAt)
        for number in 1...40 {
            text[0].blocks[0].text = "记到 \(number)"
            book?.replace(text)
        }
        for _ in 0..<20 {
            if try await store.entry(day) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let stored = try await store.entry(day)
        XCTAssertEqual(stored?.passages.first?.plainText, "记到 40")
        XCTAssertNotNil(stored?.passages.first?.beganAt)
        try await book?.finish()
        book = nil
        XCTAssertNil(reference)
    }

    func testBackgroundDraftKeepsLateRecordingAndRemainsEditable() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        try await book.start()
        let day = try XCTUnwrap(book.session?.day)
        var parts = book.passages
        parts[0].blocks[0].text = "街边"
        book.replace(parts)
        book.preserveDraft()
        await Task.yield()
        let source = try RecordingDraft(store: store, day: day)
        let audio = source.file(duration: 3)
        let input = source.input
        let bytes = Data(repeating: 42, count: 4137)
        try bytes.write(to: input, options: .completeFileProtection)
        let point = InsertionPoint(passageID: parts[0].id, blockID: parts[0].blocks[0].id, offset: 2)
        let clip = Notebook.Recording(source: source, file: audio, anchor: point,
                                      ticket: try XCTUnwrap(book.session?.id))
        let write = try book.saveRecording(clip)
        let duplicate = try book.saveRecording(clip)
        book.preserveDraft()
        book.preserveDraft()
        await book.flush()
        let first = try await write.value, second = try await duplicate.value
        XCTAssertEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        XCTAssertEqual(try store.media.load(audio), bytes)
        parts = book.passages
        XCTAssertEqual(parts[0].blocks.last?.id, first)
        let draft = try await store.entry(day)
        XCTAssertEqual(draft?.passages.first?.plainText, "街边")
        XCTAssertEqual(draft?.media, [audio])
        XCTAssertTrue(try RecordingDraft.pending(in: root).isEmpty)
        XCTAssertTrue(book.writing)
        XCTAssertNil(book.notice)
        parts[0].blocks[0].text += "的风"
        book.replace(parts)
        try await book.finish()
        XCTAssertEqual(book.page?.passages.first?.plainText, "街边的风")
        XCTAssertEqual(book.page?.media, [audio])
    }

    func testLockedRecordingRetainsProtectedInputAndCommitsOnceBeforeReview() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let access = VaultSession(key)
        let store = try JournalStore(folder: root, access: access)
        let book = Notebook(store: store, locate: false)
        try await book.start()
        let ticket = try XCTUnwrap(book.session)
        let part = try XCTUnwrap(book.passages.first)
        let anchor = InsertionPoint(passageID: part.id, blockID: part.blocks[0].id, offset: 0)
        let began = Date().addingTimeInterval(-1_800)
        let source = try RecordingDraft(store: store, day: ticket.day, began: began, zone: .gmt)
        let input = source.input
        let audio = source.file(duration: 1_800)
        let bytes = Data(repeating: 143, count: 2 * FileFrames.chunk + 157)
        try bytes.write(to: input, options: .completeFileProtection)
        book.markStart(part.id, at: began, zone: .gmt)
        let clip = Notebook.Recording(source: source, file: audio, anchor: anchor, ticket: ticket.id)
        let other = try RecordingDraft(store: store, day: ticket.day)
        let cancelled = Notebook.Recording(source: other, file: other.file(duration: 1), anchor: anchor, ticket: ticket.id)
        try bytes.write(to: other.input, options: .completeFileProtection)
        let abandoned = try book.saveRecording(cancelled)
        abandoned.cancel()
        do { _ = try await abandoned.value; XCTFail("取消后不应发布录音") } catch is CancellationError {}
        book.discardRecording(cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.folder.path))
        XCTAssertFalse(book.hasContent)
        let operation = try book.saveRecording(clip)
        access.lock()
        await store.closeIfLocked()
        do { _ = try await operation.value; XCTFail("锁定期间不能发布录音") } catch {}
        await book.flush()
        XCTAssertFalse(book.hasContent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        let staged = source.folder.appending(path: audio.fileName)
        XCTAssertEqual(try FileFrames.regularSize(staged), try FileFrames.encryptedSize(UInt64(bytes.count)))
        XCTAssertFalse(store.media.hasActiveWrites)
        XCTAssertEqual(try store.media.storedFiles(includingPartial: true), [])
        access.activate(key)
        try await store.resume()
        try await book.commitBeforeReview()
        let entry = try await store.entry(ticket.day)
        XCTAssertEqual(entry?.media, [audio])
        XCTAssertEqual(entry?.passages.first?.beganAt, began)
        XCTAssertEqual(entry?.passages.first?.offsetSeconds, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        XCTAssertEqual(try store.media.load(audio), bytes)
        XCTAssertEqual(try store.media.storedFiles(includingPartial: true).count, 1)
        XCTAssertFalse(book.writing)
        XCTAssertThrowsError(try book.saveRecording(clip))
    }

    func testRecordingRecoveryAfterLockRelaunchAndPublicationBeforeDraft() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = Day(Sample.midday, zone: .gmt)
        let key = SymmetricKey(size: .bits256)
        let bytes = Data(repeating: 173, count: FileFrames.chunk + 91)
        let files: [MediaFile]
        do {
            let store = try JournalStore(folder: root, access: VaultSession(key))
            let source = try RecordingDraft(store: store, day: day, began: Sample.midday, zone: .gmt)
            let next = try RecordingDraft(store: store, day: day, began: Sample.midday + 10, zone: .gmt)
            files = [source.file(duration: 8), next.file(duration: 15, waveform: [0.1, 0.5])]
            try bytes.write(to: source.input)
            try bytes.write(to: next.input)
            try await source.commit(files[0], to: store.media)
            try await store.pruneMedia()
            store.media.session.lock()
            await store.closeIfLocked()
            do { try await next.commit(files[1], to: store.media); XCTFail("锁定时不应发布") } catch {}
            XCTAssertEqual(try RecordingDraft.pending(in: root).count, 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: next.input.path))
        }
        let store = try JournalStore(folder: root, access: VaultSession(key))
        let received = try await store.receiveWriting() == nil
        let again = try await store.receiveWriting() == nil
        XCTAssertTrue(received && again)
        let restored = try await store.entry(day)
        XCTAssertEqual(restored?.media, files)
        XCTAssertEqual(restored?.passages.first?.beganAt, Sample.midday)
        for file in files { XCTAssertEqual(try store.media.load(file), bytes) }
        XCTAssertTrue(try RecordingDraft.pending(in: root).isEmpty)
    }

    func testPendingClipKeepsSavedPositionAndIsolatesDamagedReceipts() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let day = Day(Sample.midday, zone: .gmt)
        let bytes = Data(repeating: 76, count: 700)
        let audio: MediaFile, published: URL
        do {
            let staged = try RecordingDraft(store: store, day: day)
            audio = staged.file(duration: 2)
            published = staged.folder
            try bytes.write(to: staged.input)
            try await staged.commit(audio, to: store.media)
        }
        var note = Sample.note("原处")
        note.blocks.append(DiaryBlock(kind: .audio, assets: [audio]))
        let saved = try await Sample.write(store, [note], mode: .seal)

        let input: URL, stem: String
        do {
            let other = try RecordingDraft(store: store, day: day)
            input = other.input
            let id = other.file(duration: 2).id.uuidString
            stem = "Interrupted-" + id
            try bytes.write(to: input)
            try Data([0]).write(to: other.folder.appending(path: id + ".info"))
            let reader = try JournalStore(folder: root, access: VaultSession(store.media.session.read()))
            let waiting = try await reader.receiveWriting()
            XCTAssertEqual(waiting, JournalStore.pendingNotice)
            XCTAssertEqual(try Data(contentsOf: input), bytes)
            withExtendedLifetime(other) {}
        }
        // A full disk can interrupt isolation after preserving the tiny receipt.
        let received = try await FileFrames.$writeLimit.withValue(150) { try await store.receiveWriting() }
        XCTAssertEqual(received, JournalStore.pendingNotice)
        let actual = try await store.entry(day)
        XCTAssertEqual(actual, saved)
        XCTAssertEqual(try store.media.load(audio), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))
        XCTAssertEqual(try Data(contentsOf: input), bytes)
        do { try await store.removeProtection { XCTFail() }; XCTFail() } catch {}
        let recovered = try await store.receiveWriting()
        XCTAssertEqual(recovered, JournalStore.interruptedNotice)
        let repeated = try await store.receiveWriting()
        XCTAssertNil(repeated)
        XCTAssertTrue(try RecordingDraft.pending(in: root).isEmpty)
        let clip = store.media.directory.appending(path: stem + ".m4a")
        let receipt = store.media.directory.appending(path: stem + ".info")
        XCTAssertNotEqual(try Data(contentsOf: clip), bytes)
        try await store.pruneMedia()
        try await store.removeProtection {}
        XCTAssertEqual(try Data(contentsOf: clip), bytes)
        XCTAssertEqual(try Data(contentsOf: receipt), Data([0]))
        let stillSealed = try await store.entry(day)
        XCTAssertEqual(stillSealed, saved)
    }

    func testLongMediaKeepsStartingOffsetAndCancelledStrokeLeavesNoStamp() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        try await book.start()
        var parts = book.passages
        let id = try XCTUnwrap(parts.first?.id)
        let start = Sample.time("2026-12-13T09:36:00+02:00")
        book.markStart(id, at: start - 500, zone: .gmt)
        book.discardMark()
        XCTAssertNil(book.passages[0].beganAt)
        XCTAssertFalse(book.hasContent)
        let zone = try XCTUnwrap(TimeZone(identifier: "Africa/Johannesburg"))
        book.markStart(id, at: start, zone: zone)
        let audio = MediaFile(name: "声音.m4a", duration: 600)
        parts[0].blocks = [DiaryBlock(kind: .audio, assets: [audio])]
        parts[0].beganAt = start
        book.replace(parts)
        book.discardMark()
        try await book.finish()
        let record = try XCTUnwrap(book.page?.passages.first)
        XCTAssertEqual(record.signature, "12 月 13 日　09:36")
        XCTAssertEqual(record.offsetSeconds, 7200)
        XCTAssertEqual(record.beganAt, start)
    }

    func testCityBelongsToOneStrokeAndManualClearingWins() throws {
        var stamp = PassageStamp()
        let ticket = UUID(), time = Sample.midday
        let blank = Passage()
        let cancelled = try XCTUnwrap(stamp.begin(blank.id, in: ticket, at: time, zone: .gmt))
        XCTAssertNil(stamp.receive("青岛", for: cancelled, in: ticket, passages: [blank]))
        XCTAssertTrue(stamp.discard())

        let start = try XCTUnwrap(stamp.begin(blank.id, in: ticket, at: time, zone: .gmt))
        XCTAssertNil(stamp.receive("厦门", for: cancelled, in: ticket, passages: [blank]))
        var part = blank
        part.blocks[0].text = "雨"
        part.beganAt = time
        XCTAssertNil(stamp.apply(to: &part, previous: blank, in: ticket, at: time + 600))
        XCTAssertNil(part.city)
        XCTAssertFalse(stamp.discard())
        XCTAssertNil(stamp.receive("青岛", for: start, in: UUID(), passages: [part]))
        XCTAssertNil(stamp.receive("青岛", for: start, in: ticket, passages: [Sample.note("另一段")]))
        var changed = part
        changed.beganAt = time + 1
        XCTAssertNil(stamp.receive("青岛", for: start, in: ticket, passages: [changed]))
        var sheet = PassageStamp.LocationEdit(part)
        XCTAssertEqual(stamp.receive("青岛", for: start, in: ticket, passages: [part]), 0)
        part.city = "青岛"
        sheet.save { _, city, place in stamp.specify(&part, city: city, place: place) }
        XCTAssertEqual(part.city, "青岛")
        var refreshed = sheet
        refreshed.refresh(part)
        XCTAssertEqual(refreshed.city, "青岛")
        refreshed.save { _, _, _ in XCTFail("定位更新不算手动修改") }
        sheet.city = "海口"
        sheet.city = ""
        sheet.refresh(part)
        sheet.save { _, city, place in stamp.specify(&part, city: city, place: place) }
        XCTAssertNil(part.city)
        XCTAssertNil(part.place)
        XCTAssertNil(stamp.receive("青岛", for: start, in: ticket, passages: [part]))

        let next = try XCTUnwrap(stamp.begin(blank.id, in: ticket, at: time + 1, zone: .gmt))
        XCTAssertNil(stamp.receive("厦门", for: next, in: ticket, passages: [blank]))
        XCTAssertNil(stamp.apply(to: &changed, previous: blank, in: ticket, at: time + 600))
        XCTAssertEqual(changed.city, "厦门")
        stamp.specify(&changed, city: " ", place: "码头")
        XCTAssertNil(changed.place)
    }
}
