import XCTest
@testable import Diary

final class PerformanceTests: XCTestCase {
    func testOneYearIndexAndReadback() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try JournalDatabase(folder: root)
        let paragraph = String(repeating: "四点半下过一场雨，晾的衬衫又得明天再收了。\n", count: 18)
        try database.transaction {
            for i in 0..<365 {
                let time = Sample.midday - Double(i) * 86_400
                let entry = JournalEntry(day: Day(time, zone: .gmt), passages: [Sample.note(paragraph, at: time)])
                try database.put(entry)
            }
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: options) {
            do {
                let days = try database.days()
                let timeline = SkyTimeline(days.map { $0.date(in: .gmt) })
                XCTAssertEqual(timeline.entries.count, 365)
                var matches = 0
                for day in days {
                    try autoreleasepool {
                        if try database.entry(day)?.passages.first?.plainText.contains("衬衫") == true {
                            matches += 1
                        }
                    }
                }
                XCTAssertEqual(matches, 365)
            } catch { XCTFail(error.localizedDescription) }
        }
    }
}
