import DiaryDomain
import XCTest
@testable import Diary

@MainActor
final class SearchTests: XCTestCase {
    func testPreviewBoundariesMatchDraftsAndIndexesForWholeCharacters() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let endings = ["👩‍👩‍👧‍👦", "e\u{301}", "1️⃣", "🇨🇳", "𠀀\u{E0100}", "a" + String(repeating: "\u{301}", count: 220)]
        let samples = endings.map { String(repeating: "字", count: 65) + $0 }
        for (n, sample) in samples.enumerated() {
            let time = Sample.midday - Double(n) * 86_400
            let part = Sample.note(sample + "末尾", at: time)
            var entry = JournalEntry(day: Day(time, zone: .gmt), passages: [part])
            if n.isMultiple(of: 2) {
                entry.passages = []
                entry.seal(at: time)
                entry.late = [part]
            }
            try db.put(entry, draft: true)
        }
        let dates = Day(Sample.midday - Double(samples.count) * 86_400, zone: .gmt)...Day(Sample.midday, zone: .gmt)
        for indexed in [false, true] {
            if indexed { while try db.indexBatch() {} }
            for query in ["", "-没有这个词"] {
                let results = try db.matches(query, dates: dates)
                XCTAssertEqual(results.map(\.excerpt), samples)
                XCTAssertEqual(results.map(\.late), samples.indices.map { $0.isMultiple(of: 2) })
            }
        }
    }

    private func marked(_ hit: Match) -> String {
        String(hit.excerpt.enumerated().compactMap { hit.highlighted.contains($0.offset) ? $0.element : nil })
    }

    func testCaptionExcerptSkipsOnlyStrandedPunctuationBeforeALineBreak() throws {
        func match(_ text: String, _ term: String = "长椅", media: MediaFilter = .all, simple: Bool = false) throws -> Match {
            var day = SearchDay(key: "2026-12-26", query: JournalQuery(term), media: media,
                                ordinary: MediaFilter.photo.rawValue, additional: 0)
            try day.consider(text, part: 0, late: false, simple: simple)
            return try XCTUnwrap(day.result())
        }
        for simple in [true, false] {
            for media in [MediaFilter.all, .photo] {
                let hit = try match("雨停了。\n公园门口那张长椅", media: media, simple: simple)
                XCTAssertEqual(hit.excerpt, "公园门口那张长椅")
                XCTAssertEqual(hit.highlighted, IndexSet([6, 7]))
            }
        }
        let multi = try match("雨停了。\r\n那长椅在河边", "长椅 河边")
        XCTAssertEqual(multi.excerpt, "那长椅在河边")
        XCTAssertEqual(marked(multi), "长椅河边")
        let quoted = try match("雨停了！”\n「公园门口的长椅」")
        XCTAssertEqual(quoted.excerpt, "「公园门口的长椅」")
        XCTAssertEqual(marked(quoted), "长椅")
        XCTAssertEqual(try match("雨停了。\n公园门口那张长椅", "。").highlighted, IndexSet(integer: 3))
        XCTAssertEqual(try match("收起伞🪶\n公园那张长椅").excerpt, "起伞🪶 公园那张长椅")
    }

    func testSearchLocatesTheMatchedPassageOnItsOwnPage() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let day = try XCTUnwrap(Day("2026-12-26"))
        let first = Sample.note("木桥"), last = Sample.note("朝北的小山")
        var entry = JournalEntry(day: day, passages: [first, last])
        entry.seal(at: Sample.midday)
        var copy = last
        copy.blocks = [DiaryBlock(text: "傍晚的渡船")]
        copy.place = "旧码头"
        entry.late = [Sample.note("最靠海的那张长椅"), copy]
        for draft in [true, false] {
            try db.put(entry, draft: draft)
            let hit = try XCTUnwrap(db.matches("旧码头").first)
            XCTAssertEqual(hit.passageIndex, 3)
            XCTAssertEqual(hit.source?.part, 11)
            XCTAssertTrue(hit.late)
            XCTAssertEqual(hit.passage(in: entry), copy)
            var shorter = entry
            shorter.late.removeLast()
            XCTAssertNil(hit.passage(in: shorter))
            let multi = try XCTUnwrap(db.matches("渡船 小山").first)
            XCTAssertFalse(multi.late)
            XCTAssertEqual(multi.passage(in: entry), last)
            XCTAssertEqual(multi.source?.part, 3)
            XCTAssertNil(try db.matches("-下雪", dates: day...day).first?.passageIndex)
        }

        let session = VaultSession()
        let store = try JournalStore(folder: root, access: session)
        func request() -> SearchRequest? {
            SearchRequest(term: "  旧码头\n", filter: .all, dates: day...day, revision: 1, access: session.openID)
        }
        let initial = try XCTUnwrap(request())
        let hits = try await store.matches(initial.term, dates: initial.dates)
        let hit = try XCTUnwrap(hits.first)
        let preview = try await store.previewEntry(for: hit, request: initial)
        XCTAssertEqual(hit.passage(in: try XCTUnwrap(preview)), copy)

        session.lock()
        XCTAssertNil(request())
        session.activate(nil)
        do {
            _ = try await store.previewEntry(for: hit, request: initial)
            XCTFail("重新解锁后不能接收上次的检索预览")
        } catch is CancellationError {}
        let reopened = try XCTUnwrap(request())
        XCTAssertNotEqual(reopened, initial)
        let fresh = try await store.matches(reopened.term, dates: reopened.dates)
        let current = try await store.previewEntry(for: try XCTUnwrap(fresh.first), request: reopened)
        XCTAssertEqual(current, preview)
    }

    func testExcerptFindsNearbySentenceStartAndKeepsItsOriginalOffset() throws {
        let opening = "刚按下快门，等的那班车也进站了。"
        let sentence = "就记得公共汽车开到坡顶，底下有一排浅黄色的房子。"
        let samples = [
            ("拍得下整座塔。\n", opening), ("", opening),
            ("书里别的事我都记得不太清了。", sentence),
            ("🌙 Café\u{301}，终于到了。\r\n", "「等末班车。」"),
            ("今天不骑了。」", "「换一辆公共汽车。」")
        ]
        for simple in [true, false] {
            for (prefix, body) in samples {
                var day = SearchDay(key: "2026-05-07", query: JournalQuery("车"), media: .all,
                                    ordinary: 0, additional: 0)
                try day.consider(prefix + body, part: 6, late: false, simple: simple)
                let hit = try XCTUnwrap(day.result())
                XCTAssertEqual(hit.excerpt, body)
                XCTAssertEqual(hit.source?.offset, prefix.utf8.count)
                XCTAssertEqual(marked(hit), "车")
                XCTAssertLessThanOrEqual(try XCTUnwrap(hit.highlighted.first), 10)
            }
        }
        var day = SearchDay(key: "2026-05-07", query: JournalQuery("车"), media: .all, ordinary: 0, additional: 0)
        try day.consider(sentence + "\n\n我读这本书那年刚上班。", part: 0, late: false, simple: true)
        XCTAssertEqual(try day.result()?.excerpt, sentence)
    }

    func testHighlightsKeepCharacterOffsetsAcrossLineEndings() throws {
        for end in ["\n", "\r\n", "\r", "\u{2028}"] {
            let text = "前🪶" + end + "京与都" + end + "命中"
            for term in ["命中", "京 都", "京都"] {
                var day = SearchDay(key: "2026-12-01", query: JournalQuery(term), media: .all,
                                    ordinary: 0, additional: 0)
                try day.consider(text, part: 0, late: false, simple: false)
                let hit = try XCTUnwrap(day.result())
                XCTAssertFalse(hit.excerpt.contains(where: \.isNewline))
                XCTAssertEqual(marked(hit), term == "命中" ? term : "京都")
            }
        }
    }

    func testYearSpellingAndMultilingualPrefiltersKeepOriginalHits() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let samples = ["二〇二六 Café naïve", "二〇年二六 CAFE NAIVE", "二〇二七", "洗脚", "洗了个脚",
                       "洗\u{FE00}脚", "ありがとう", "안녕", "Привет", "𠀀野外", "𠀀的野外", "Cafe\u{301} Москва",
                       "二\u{FE00}〇二六", "が か\u{3099}", "Е\u{308}ж", "〇", "神社", "神社"]
        for i in 0..<100 {
            let day = Day(Sample.midday - Double(i) * 86400, zone: .gmt)
            let text = i < samples.count ? samples[i] : "四点半下过雨。"
            try db.put(JournalEntry(day: day, passages: [Sample.note(text)]))
        }
        let filtered = ["二〇二六", "〇", "洗\u{FE00}脚", "café", "naïve", "ありがとう", "안녕", "привет", "𠀀野外"]
        for word in filtered {
            let plan = JournalQuery(word).statement(media: .all, dates: nil, missing: "0")
            XCTAssertLessThanOrEqual(try db.query(plan.sql, parameters: plan.values), samples.count, word)
            XCTAssertFalse(try db.matches(word).isEmpty, word)
        }
        let terms = filtered + ["“二〇二六”", "二〇二六 café", "二〇二六 -naïve", "-café", "-ありがとう", "Ёж",
                                "“洗\u{FE00}脚”", "が", "神社", "神社", "𠀀", "“𠀀野外”", "〇 -二〇二六", "cafe\u{483}"]
        func results(_ word: String) throws -> [String] {
            try db.matches(word).map { "\($0.id)|\($0.excerpt)|\(marked($0))" }
        }
        let hits = try terms.map(results)
        try db.execute("UPDATE search_text SET simple=0")
        for (i, term) in terms.enumerated() { XCTAssertEqual(try results(term), hits[i], term) }
    }

    func testSearchWindowsDoNotSplitDaysOrPromoteNearbyOverLaterExactHits() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let days = (0..<260).map { Day(Sample.midday - Double($0 * 2) * 86400, zone: .gmt) }
        do {
            let db = try JournalDatabase(folder: root)
            try db.transaction {
                for (i, day) in days.enumerated() {
                    var p = Sample.note(i % 2 == 0 ? "二〇年二六" : "二〇二六")
                    p.city = "杭州"
                    var e = JournalEntry(day: day, passages: [p])
                    e.seal(at: Sample.midday)
                    if i % 7 == 0 { e.late = [Sample.note("出差")] }
                    try db.put(e)
                }
            }
        }
        let store = try JournalStore(folder: root)
        let range = days[252]...days[3]
        for text in ["二〇二六 杭州 -出差", "“二〇年二六”", "ありがとう", "-出差", ""] {
            let expected = try await store.matches(text, dates: range).map(\.id)
            var batches = [[Day]]()
            for try await batch in store.searchResults(text, dates: range, first: 65) {
                batches.append(batch.map(\.id))
            }
            XCTAssertEqual(batches.last, expected, text)
            if expected.count > 65 { XCTAssertEqual(batches.first, Array(expected.prefix(65)), text) }
            else { XCTAssertEqual(batches.count, 1) }
        }
    }

    func testSymbolsKeycapsAndExclusionsMatchUnicodeAfterResumableUpgrade() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let samples = ["加西亚·马尔克斯 37.5°C 27℃ ￥8 ¥7 × → ① ！？ 😊 哈哈",
                       "跑了1️⃣2公里，天晴☀️，#️⃣ *️⃣", "12公里，天晴☀", "Cafe\u{301}馆 𠀀 雨",
                       String(repeating: "👨‍👩‍👧", count: 100) + " 走路", "１２公里", "中午 加班",
                       "去京\u{FE00}都", "1\u{20E3}2公里", "1\u{FE0F}2公里", "温度15℃ 晴朗"]
        let db = try JournalDatabase(folder: root)
        for i in 0..<75 {
            let day = Day(Sample.midday - Double(i) * 86400, zone: .gmt)
            var entry = JournalEntry(day: day, passages: [Sample.note(i < samples.count ? samples[i] : "多云 26℃")])
            if i == 65 { entry.seal(at: Sample.midday); entry.late = [Sample.note("加班")] }
            try db.put(entry, dirty: false)
        }
        func rows(_ input: String) throws -> Int {
            let statement = JournalQuery(input).statement(media: .all, dates: nil, missing: "0")
            return try db.query(statement.sql, parameters: statement.values)
        }
        let terms = ["·", "°", "℃", "￥", "¥", "×", "→", "①", "！？", "😊", "☀", "☀️", "👨", "1️⃣2公里",
                     "12公里", "12", "1", "１２公里", "温度15℃", "café馆", "京城", "京都", "-12公里",
                     "-加班", "-1️⃣2公里", "-☀", "-加班 -走路", "走路 -加班", "-cafe", "雨", "跑了 12",
                     "-😊", "-！？", "-👨", "-℃", "-走路 -😊", "-café -😊", "-👨‍👩‍👧"]
        func results() throws -> [[String]] {
            try terms.map { term in
                try db.matches(term).map { "\($0.id) \($0.late) \($0.excerpt) \($0.highlighted)" }
            }
        }
        let fresh = try results()
        XCTAssertEqual(try db.query("SELECT 1 FROM search_text WHERE simple=2"), 3)
        XCTAssertEqual(try db.query("SELECT 1 FROM search_text WHERE simple=0"), 2)
        for word in ["！？", "😊", "→", "哈哈"] { XCTAssertEqual(try rows(word), 3, word) }
        let filter = JournalQuery("-😊").statement(media: .all, dates: nil, missing: "0")
        XCTAssertEqual(try db.query("SELECT 1 FROM (\(filter.sql)) WHERE spelling>=0", parameters: filter.values), 3)
        XCTAssertEqual(try rows("-加班"), 73)
        XCTAssertEqual(try db.matches("-加班").count, 73)
        XCTAssertEqual(try db.matches("12公里").count, 4)
        try db.execute("UPDATE search_text SET simple=0; DELETE FROM meta WHERE key='search.spelling.2'")
        let unfiltered = try results()
        for i in terms.indices { XCTAssertEqual(unfiltered[i], fresh[i], terms[i]) }
        XCTAssertTrue(try db.upgradeSpelling())
        XCTAssertEqual(try db.query("SELECT 1 FROM search_text WHERE simple<>0"), 62)
        db.close()
        let reopened = try JournalDatabase(folder: root)
        XCTAssertFalse(try reopened.upgradeSpelling())
        XCTAssertEqual(try reopened.query("SELECT 1 FROM search_text WHERE simple=0"), 2)
        XCTAssertEqual(try reopened.matches("12公里").count, 4)
        XCTAssertEqual(try reopened.query("SELECT 1 FROM days WHERE dirty=1"), 0)
        XCTAssertEqual(try reopened.query("SELECT 1 FROM search_media"), 75)
    }

    func testLongRepetitionsRespectThreeGapsBoundariesAndCancellation() async throws {
        let word = String(repeating: "哈", count: 1000) + "嗯"
        let body = String(repeating: "哈", count: 5_000) + "。嗯"
        let db = try JournalDatabase(folder: Sample.root(), memoryOnly: true)
        let day = Day(Sample.midday, zone: .gmt)
        try db.put(JournalEntry(day: day, passages: [Sample.note(body)]))
        let start = ContinuousClock.now
        XCTAssertTrue(try db.matches(word).isEmpty)
        print("[BENCH] 重复汉字 5002×1001 含首尾字 \(ContinuousClock.now - start)")
        XCTAssertTrue(try db.matches("“\(word)”").isEmpty)
        XCTAssertEqual(try db.matches("-\(word)").map(\.id), [day])
        let prefix = String(repeating: "哈", count: 1000)
        XCTAssertEqual(try db.matches("“\(prefix)”").map(\.id), [day])
        XCTAssertTrue(try db.matches("-\(prefix)").isEmpty)
        let query = JournalQuery.Word(word, exact: false)
        for count in 0...4 {
            let suffix = String(repeating: "甲", count: count)
            let text = body + String(repeating: "哈", count: 1000) + suffix + "嗯"
            let hit = try query.nearbyStart(in: text, simple: true)
            XCTAssertEqual(hit.map { text.distance(from: text.startIndex, to: $0) }, count <= 3 ? body.count : nil)
            XCTAssertEqual(try query.range(in: text, simple: true) != nil, count == 0)
        }
        let long = String(repeating: "哈", count: 250_000)
        let cancelled = Task.detached {
            try withUnsafeCurrentTask { task in
                task?.cancel()
                return try query.nearbyStart(in: long, simple: true)
            }
        }
        do { _ = try await cancelled.value; XCTFail() } catch is CancellationError {}
    }

    func testLongMixedSearchKeepsOriginalCharacterRangesAndCancels() async throws {
        let db = try JournalDatabase(folder: Sample.root(), memoryOnly: true)
        let day = Day(Sample.midday, zone: .gmt)
        let ascii = String(repeating: "a", count: 2_000) + "b"
        let mixed = String(repeating: "啊", count: 1_000) + "，的"
        let text = String(repeating: "A", count: 8_192) + String(repeating: "啊", count: 4_000)
        try db.put(JournalEntry(day: day, passages: [Sample.note(text)]))
        let plan = JournalQuery(ascii).statement(media: .all, dates: nil, missing: "0")
        XCTAssertEqual(try db.query(plan.sql, parameters: plan.values), 0)
        XCTAssertEqual(try db.matches("-b" + String(repeating: "a", count: 2_000)).map(\.id), [day])
        for input in [ascii, mixed] {
            XCTAssertTrue(try db.matches(input).isEmpty)
            XCTAssertEqual(try db.matches("-" + input).map(\.id), [day])
            let word = JournalQuery.Word(input, exact: true)
            let end = text + input.uppercased()
            for simple in [true, false] {
                let range = try XCTUnwrap(word.range(in: end, simple: simple))
                XCTAssertEqual(end[range], input.uppercased()[...])
                let cancelled = Task.detached {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try word.range(in: text, simple: simple)
                }
                do { _ = try await cancelled.value; XCTFail("取消后仍返回结果") } catch is CancellationError {}
            }
        }
        let term = String(repeating: "CAFÉ京☀12ß👨‍👩‍👧", count: 3) + "\r\nＡＢＣ，𠀀甲"
        let field = String(repeating: "Cafe\u{301}京\u{FE00}☀️1️⃣2SS👨‍👩‍👧", count: 3) + "\r\nａｂｃ，𠀀甲"
        for draft in [true, false] {
            try db.put(JournalEntry(day: day, passages: [Sample.note("在这🪶" + field + "！")]), draft: draft)
            let hit = try XCTUnwrap(db.matches("“\(term)”").first)
            let expected = field.replacingOccurrences(of: "\r\n", with: " ")
            XCTAssertTrue(marked(hit).utf8.elementsEqual(expected.utf8))
            XCTAssertTrue(try db.matches("-“\(term)”").isEmpty)
        }
    }

    func testBlockedProximityAgreesWithScalarScanAcrossWindows() throws {
        var seed: UInt64 = 7129
        func roll(_ stop: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % stop
        }
        // Small direct reference implementation, including the original indices.
        func reference(_ letters: [Unicode.Scalar], _ text: String) -> String.Index? {
            let chars = text.unicodeScalars
            for start in chars.indices where Character(chars[start]) == Character(letters[0]) {
                var next = 0, gap = 0
                for letter in chars[start...] where letter.properties.generalCategory != .nonspacingMark {
                    if Character(letter) == Character(letters[next]) {
                        next += 1
                        if next == letters.count { return start }
                    } else {
                        if gap == 3 || !letter.properties.isIdeographic { break }
                        gap += 1
                    }
                }
            }
            return nil
        }
        let alphabet = Array("海雨天海山海")
        for i in 0..<100 {
            let literal = i.isMultiple(of: 2)
            let count = [33, 63, 64, 65, 130, 256, 257][i % 7]
            let word = (0..<count).map { _ in alphabet[roll(alphabet.count)] }
            let query = Array(String(word).unicodeScalars)
            var candidate = word
            for _ in 0..<roll(6) { candidate.insert(roll(8) == 0 ? "。" : "风", at: 1 + roll(count - 1)) }
            let body = String(repeating: "天雨海", count: 335 + roll(20))
                + (literal ? String(candidate) : candidate.map { String($0) + "\u{FE00}" }.joined())
            let hit = try HanProximity(query, literal: literal).first(in: body)
            XCTAssertEqual(hit, reference(query, body), "case \(i)")
        }
    }

    func testMixedWordsMatchTheUnfilteredSearchIncludingComplexSpelling() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let days = (0..<6).map { Day(Sample.midday - Double($0) * 86_400, zone: .gmt) }
        let samples = ["b站 iPhone拍照 2026年3月 5公里 Cafe馆 洗了个脚",
                       "B 站 iPhone去拍照 2026过年 Café馆", "B站 Cafe\u{301}馆 𠀀野外",
                       "洗脚 100%_天 🚶‍♀️走了5公里", "Ｂ站 2026年", "B站 3月"]
        for (i, text) in samples.enumerated() {
            var passage = Sample.note(text)
            passage.city = "京都"
            passage.blocks.append(DiaryBlock(kind: .photo, text: "第3站", assets: [MediaFile(name: "a.jpg")]))
            var entry = JournalEntry(day: days[i], passages: [passage])
            if i == 2 { entry.seal(at: Sample.midday); entry.late = [Sample.note("加班2次")] }
            try db.put(entry, draft: i == 5)
        }
        XCTAssertEqual(try db.matches("B站").map(\.id), [days[0], days[2], days[5]])
        XCTAssertEqual(try db.matches("IPHONE拍照").map(marked), ["iPhone拍照"])
        XCTAssertEqual(try db.matches("Café馆").map(\.id), Array(days.prefix(3)))
        let inputs = ["B站", "“b站”", "3月 京都 -加班2次", "2026年 第3站", "5公里", "Café馆",
                      "CAFE馆", "Cafe\u{301}馆", "𠀀野外", "100%_天", "洗\u{FE00}脚", "洗脚", "🚶‍♀️走",
                      "B站 -加班2次", "-B站", "-🚶‍♀️", "-B站 -🚶", "第3站 京都 b站 3月 2026年", "iPhone拍照 B站"]
        func results() throws -> [[String]] {
            try inputs.map { input in
                try db.matches(input, media: .photo, dates: days[5]...days[0]).map {
                    "\($0.id)|\($0.late)|\($0.excerpt)|\(marked($0))"
                }
            }
        }
        let filtered = try results()
        // Force all indexed rows through the Unicode matcher, bypassing both fast paths.
        try db.execute("UPDATE search_text SET simple=0")
        XCTAssertEqual(try results(), filtered)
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

    func testMediaPreviewsFollowTheRightCaptionAcrossUpgradeAndEdits() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = Day(Sample.midday)
        let plain = DiaryBlock(kind: .photo, text: " \n ", assets: [MediaFile(name: "a.jpg")])
        let sketch = DiaryBlock(kind: .drawing, text: "  码头速写 ", assets: [MediaFile(name: "a.png")])
        let group = DiaryBlock(kind: .photo, text: "  风起\n归帆 ", assets: [MediaFile(name: "b.jpg"), MediaFile(name: "c.jpg")])
        var entry = JournalEntry(day: day, passages: [Passage(blocks: [DiaryBlock(text: "靠岸"), plain, sketch])])
        entry.seal(at: Sample.midday)
        entry.late = [Passage(blocks: [group])]
        let previous = try JournalDatabase(folder: root)
        try previous.put(entry, dirty: false)
        try previous.execute("DROP TRIGGER forget_caption; DROP TABLE search_caption")
        previous.close()
        let db = try JournalDatabase(folder: root)
        func check(_ line: UInt = #line) throws {
            let photos = try db.matches("", media: .photo, dates: day...day)
            XCTAssertEqual(photos.map(\.excerpt), ["风起 归帆"], line: line)
            XCTAssertEqual(photos.map(\.late), [true], line: line)
            let drawings = try db.matches("-离岸", media: .drawing)
            XCTAssertEqual(drawings.map(\.excerpt), ["码头速写"], line: line)
            XCTAssertEqual(drawings.map(\.late), [false], line: line)
            XCTAssertTrue(try db.matches("-归帆", media: .drawing).isEmpty, line: line)
            XCTAssertEqual(try db.matches("靠岸", media: .photo).map(marked), ["靠岸"], line: line)
        }
        try check()
        XCTAssertFalse(try db.indexBatch())
        try check()
        XCTAssertEqual(try db.entry(day), entry)
        XCTAssertTrue(try db.days(changedOnly: true).isEmpty)
        XCTAssertEqual(try db.query("SELECT 1 FROM search_caption"), 2)
        entry.late = []
        entry.passages[0].blocks[2].text = "桥"
        try db.put(entry, draft: true)
        XCTAssertEqual(try db.query("SELECT 1 FROM search_caption"), 0)
        XCTAssertEqual(try db.matches("", media: .drawing).map(\.excerpt), ["桥"])
        try db.finishIndex(entry)
        XCTAssertEqual(try db.matches("", media: .photo).map(\.excerpt), ["照片"])
        XCTAssertEqual(try db.matches("", media: .drawing).map(\.excerpt), ["桥"])
        XCTAssertTrue(try db.matches("速写").isEmpty)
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
