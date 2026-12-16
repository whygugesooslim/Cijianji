import XCTest
@testable import Diary

@MainActor
final class PerformanceTests: XCTestCase {
    func testTenYearStartupAndSearch() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let count = 3_650
        let image = MediaFile(name: "雨后.jpg")
        let media = MediaVault(directory: root.appendingPathComponent("Media", isDirectory: true))
        try media.save(Data([1, 2, 3]), as: image)
        let paragraph = String(repeating: "四点半下过一场雨，晾的衬衫又得明天再收了。\n", count: 18)
        do {
            let database = try JournalDatabase(folder: root)
            try database.transaction {
                for i in 0..<count {
                    let time = Sample.midday - Double(i) * 86_400
                    var note = Sample.note(paragraph, at: time)
                    if i == count - 1 {
                        note.blocks.append(DiaryBlock(kind: .photo, text: "屋檐", assets: [image]))
                    }
                    var entry = JournalEntry(day: Day(time, zone: .gmt), passages: [note])
                    entry.seal(at: time + 172_800, automatic: true)
                    try database.put(entry)
                }
            }
        }

        let start = ContinuousClock.now
        let store = try JournalStore(folder: root)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        let loaded = ContinuousClock.now
        let timeline = SkyTimeline(days: book.days)
        XCTAssertEqual(timeline.entries.count, count)
        XCTAssertEqual(book.focus, Day(Sample.midday, zone: .gmt))

        let search = ContinuousClock.now
        let none = try await store.matches("落雪")
        let scanned = ContinuousClock.now
        let hits = try await store.matches("衬衫")
        let done = ContinuousClock.now
        print("3650 天，加载 \(loaded - start)，未命中 \(scanned - search)，全命中 \(done - scanned)")
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(hits.map(\.id), book.days)
        let captions = try await store.matches("屋檐")
        XCTAssertEqual(captions.map(\.id), Array(book.days.suffix(1)))
        XCTAssertEqual(try store.media.load(image), Data([1, 2, 3]))
    }
}
