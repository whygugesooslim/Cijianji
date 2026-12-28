import DiaryDomain
import XCTest
@testable import Diary

@MainActor
final class CloudHoursTests: XCTestCase {
    func testFirstKnownTimeUsesItsOriginalOffsetEvenWhenFiledYesterday() throws {
        let day = try XCTUnwrap(Day("2026-12-14"))
        var imported = Sample.note("只记得日期", at: day.date(in: .gmt))
        imported.dateOnly = true
        var earlier = Sample.note("凌晨补写", at: Sample.time("2026-12-15T00:13:00+05:45"))
        earlier.offsetSeconds = 20700
        earlier.modifiedAt = Sample.time("2026-12-15T15:00:00Z")
        var later = Sample.note("另一笔", at: Sample.time("2026-12-14T21:00:00Z"))
        later.offsetSeconds = -12600
        var entry = JournalEntry(day: day, passages: [imported, later, earlier])
        XCTAssertEqual(entry.cloudHour, 0)
        entry.passages = [imported]
        entry.late = [later]
        XCTAssertNil(entry.cloudHour)
        entry.passages = []
        XCTAssertEqual(entry.cloudHour, 17)
        entry.passages = [Sample.note("确实是中午", at: day.date(in: .gmt))]
        XCTAssertEqual(entry.cloudHour, 12)
    }

    func testFirstLoadAppendEditAndRemoveWithoutChangingDay() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let day = WritingWindow().today
        let noon = day.date(in: .gmt)
        var imported = Sample.note("旧文", at: noon)
        imported.dateOnly = true
        try await Sample.write(store, [imported], at: noon)
        let book = Notebook(store: store, locate: false)
        try await book.load()
        XCTAssertNil(book.cloudHours)
        try await book.loadCloudHours()
        XCTAssertEqual(book.cloudHours, [:])
        try await book.start(day)
        var parts = book.passages
        parts[1].blocks[0].text = "新的一笔"
        parts[1].beganAt = noon
        book.markStart(parts[1].id, at: noon, zone: .gmt)
        book.replace(parts)
        try await book.finish()
        XCTAssertEqual(book.days, [day])
        XCTAssertEqual(book.cloudHours, [day: 12])
        try await book.start(day)
        parts = book.passages
        parts[1].blocks[0].text += "改过"
        parts[1].beganAt = noon + 3600
        book.replace(parts)
        try await book.finish()
        XCTAssertEqual(book.cloudHours, [day: 12])
        try await book.start(day)
        try await book.remove()
        XCTAssertEqual(book.cloudHours, [:])
    }

    func testMergeUpdatesLightAndRollbackCannotLeaveAFictitiousTime() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root)
        let day = Day(Sample.midday, zone: .gmt)
        let local = JournalEntry(day: day, passages: [Sample.note("正午")])
        try db.put(local)
        XCTAssertEqual(try db.loadCloudHours(), [day: 12])
        let remote = JournalEntry(day: day, passages: [Sample.note("更早", at: Sample.midday - 7200)])
        try db.transaction { try db.put(local.merging(remote)) }
        XCTAssertEqual(db.cloudHours, [day: 10])
        XCTAssertThrowsError(try db.transaction { () -> Void in
            try db.put(local)
            throw JournalFailure.invalid
        })
        XCTAssertEqual(try db.loadCloudHours(), [day: 10])
    }
}
