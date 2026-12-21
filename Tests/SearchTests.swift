import XCTest
@testable import Diary

@MainActor
final class SearchTests: XCTestCase {
    private func marked(_ hit: Match) -> String {
        String(hit.excerpt.enumerated().compactMap { hit.highlighted.contains($0.offset) ? $0.element : nil })
    }

    func testIntersectionIsPerDayAndExclusionsVetoLateBeforeTheFirstBatch() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let days = (0..<6).map { Day(Sample.midday - Double($0) * 86_400, zone: .gmt) }
        do {
            let db = try JournalDatabase(folder: root)
            for (i, day) in days.enumerated() {
                var note = Sample.note(i == 5 ? "大晴天" : "今晚的雨")
                if i != 4 { note.city = i == 1 || i == 3 ? "京城与都城" : "京都" }
                var entry = JournalEntry(day: day, passages: [note])
                entry.seal(at: Sample.midday)
                if i == 0 { entry.late = [Sample.note("还是要加班")] }
                if i == 2 { entry.late = [Sample.note("加了个班")] }
                if i == 3 { entry.late = [Sample.note("京城与都城"), Sample.note("京都")] }
                try db.put(entry)
            }
        }
        let store = try JournalStore(folder: root)
        let query = "  京都　雨\t-加班  京都  "
        let hits = try await store.matches(query)
        XCTAssertEqual(hits.map(\.id), [days[2], days[3], days[1]])
        XCTAssertEqual(hits.map { marked($0) }, ["雨京都", "雨京都", "雨京都"])
        XCTAssertEqual(hits[0].excerpt, "今晚的雨…京都")
        let reverse = try await store.matches("雨 京都 -加班", limit: 2)
        XCTAssertEqual(reverse.map(\.id), Array(hits.prefix(2)).map(\.id))
        let exact = try await store.matches("“京都” 雨 -加班")
        XCTAssertEqual(exact.map(\.id), [days[2], days[3]])
        let allButOne = try await store.matches("-加班")
        XCTAssertEqual(allButOne.map(\.id), Array(days.dropFirst()))
        var batches = [[Day]]()
        for try await rows in store.searchResults(query, dates: days[4]...days[0], first: 1) {
            batches.append(rows.map(\.id))
        }
        XCTAssertEqual(batches, [[days[2]], hits.map(\.id)])
        var single = [[Day]]()
        for try await rows in store.searchResults(query, dates: days[2]...days[0], first: 1) {
            single.append(rows.map(\.id))
        }
        XCTAssertEqual(single, [[days[2]], [days[2], days[1]]])
        var fixed = [[Day]]()
        for try await rows in store.searchResults(query, dates: days[2]...days[2], first: 1) {
            fixed.append(rows.map(\.id))
        }
        XCTAssertEqual(fixed, [[days[2]]])
    }

    func testInclusiveDatesAndMediaOnOldDraftAndCurrentIndexes() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let days = ["2025-01-01", "2024-12-31", "2024-02-29", "2024-01-01", "2023-12-31"].compactMap(Day.init)
        let year = try XCTUnwrap(SearchDatePicker.year(2024))
        XCTAssertEqual(year, days[3]...days[1])
        let options = SearchDatePicker.Options(days: days, selection: year)
        XCTAssertEqual(options.years, [2025, 2024, 2023])
        XCTAssertEqual(Day(options.first, zone: .gmt), days[3])
        XCTAssertEqual(Day(options.last, zone: .gmt), days[1])
        let photo = DiaryBlock(kind: .photo, text: "春雨", assets: [MediaFile(name: "无须读取.jpg")])
        let audio = DiaryBlock(kind: .audio, assets: [MediaFile(name: "无须读取.m4a")])
        let textless = JournalEntry(day: days[2], passages: [Passage(blocks: [audio])])
        try db.put(textless)
        for day in days where day != days[2] {
            var entry = JournalEntry(day: day, passages: [Passage(city: "京都", blocks: [photo])])
            entry.seal(at: Sample.midday)
            entry.late = [Passage(place: "Café", blocks: [audio])]
            try db.put(entry)
        }
        func check(_ line: UInt = #line) throws {
            let hits = try db.matches("", dates: year)
            XCTAssertEqual(hits.map(\.id), Array(days[1...3]), line: line)
            XCTAssertEqual(hits.map(\.excerpt), ["春雨", "录音", "春雨"], line: line)
            XCTAssertEqual(try db.matches("", media: .audio, dates: year).map(\.late), [true, false, true], line: line)
            XCTAssertEqual(try db.matches("雨", dates: year).map(\.id), [days[1], days[3]], line: line)
            XCTAssertEqual(try db.matches("京都 雨 CAFE", media: .photo, dates: year).map(\.id), [days[1], days[3]], line: line)
            XCTAssertEqual(try db.matches("-CAFE", dates: year).map(\.id), [days[2]], line: line)
            XCTAssertEqual(try db.matches("-雨", media: .audio, dates: year).map(\.id), [days[2]], line: line)
            XCTAssertEqual(try db.matches("CAFE -雪", dates: days[3]...days[3]).map(\.late), [true], line: line)
            XCTAssertTrue(try db.matches("京都 -CAFE", media: .photo, dates: year).isEmpty, line: line)
            XCTAssertTrue(try db.matches("雨京都", dates: year).isEmpty, line: line)
            XCTAssertTrue(try db.matches("京都 雨 CAFE", dates: days[2]...days[2]).isEmpty, line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Media").path), line: line)
        }
        try check()
        try db.execute("DELETE FROM search_media WHERE day >= '2024-12-31'; DELETE FROM search_text WHERE part % 3 != 0 AND day >= '2024-12-31'")
        try db.put(textless, draft: true)
        try check()
        XCTAssertFalse(try db.indexBatch())
        try check()
    }

    func testDatesCutOffOtherDaysBeforeReadingUnindexedEntries() throws {
        let db = try JournalDatabase(folder: Sample.root(), memoryOnly: true)
        let day = try XCTUnwrap(Day("2024-02-29"))
        let range = day...day
        try db.put(JournalEntry(day: day, passages: [Sample.note("雨天去京都")]), draft: true)
        try db.execute("INSERT INTO days VALUES('2024-02-28',X'FF',1,0,0), ('2024-03-01',X'FF',1,0,0)")
        XCTAssertThrowsError(try db.matches("雨"))
        for input in ["", "雨", "京都 雨", "京都 -雪", "-雪"] {
            XCTAssertEqual(try db.matches(input, dates: range).map(\.id), [day], input)
            XCTAssertTrue(try db.matches(input, media: .audio, dates: range).isEmpty, input)
        }
    }

    func testPhrasesWhitespaceExclusionsAndOnlyRealLettersAreMarked() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let day = Day(Sample.midday)
        let text = "🌧️在京都下雨，洗了个脚。"
        let long = "蓝山" + String(repeating: "水", count: 5_000) + "雪落"
        var entry = JournalEntry(day: day, passages: [Sample.note(text), Sample.note("New York 2026-06 -log"),
                                                      Sample.note("O'Brien 100%_ Café"), Sample.note(long)])
        entry.seal(at: Sample.midday)
        entry.late = [Sample.note("春风，春光")]
        try db.put(entry)
        for query in ["京都 雨 洗脚", "雨 京都 都下雨 洗脚", "京都\t洗脚　雨"] {
            let hit = try XCTUnwrap(db.matches(query).first)
            XCTAssertEqual(hit.excerpt, text)
            XCTAssertEqual(marked(hit), query.contains("都下雨") ? "京都下雨洗脚" : "京都雨洗脚")
        }
        let distant = try XCTUnwrap(db.matches("雪落 蓝山").first)
        XCTAssertEqual(marked(distant), "蓝山雪落")
        XCTAssertLessThanOrEqual(distant.excerpt.count, 66)
        let late = try XCTUnwrap(db.matches("春光 春风").first)
        XCTAssertTrue(late.late)
        XCTAssertEqual(marked(late), "春风春光")
        for input in ["\"New York\" -London", "“New York” 2026-06", "\"-log\" 100%_ O'Brien",
                      "CAFE 京都 -洗脚", "“New York", "京都 雨 2026-06 O'Brien 雪落"] {
            XCTAssertEqual(try db.matches(input).map(\.id), [day], input)
        }
        for input in ["京都 -\"New York\"", "京都 -“New York”", "“洗脚”", "\"New  York\"", "京都 -CAFÉ",
                      "京都 雨 2026-06 O'Brien 缺词", "京都 雨 -京都", "京都 雨 -雪落"] {
            XCTAssertTrue(try db.matches(input).isEmpty, input)
        }
    }
}
