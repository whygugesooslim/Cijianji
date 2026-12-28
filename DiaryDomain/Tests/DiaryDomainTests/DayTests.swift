import DiaryDomain
import Foundation
import XCTest

final class DayTests: XCTestCase {
    private func time(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    func testRevisitUsesLocalCalendarEvenBeforeTheWritingCutoff() throws {
        let midnight = try time("2028-02-29T00:01:00+08:00")
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let window = WritingWindow(now: midnight, zone: zone)
        let history = ["2032-02-29", "2028-02-29", "2027-03-01", "2027-02-28", "2024-02-29",
                       "2024-02-28", "2020-02-29"].compactMap(Day.init)
        XCTAssertEqual(window.preferred.description, "2028-02-28")
        XCTAssertEqual(window.today.pastYears(in: history).map(\.description), ["2024-02-29", "2020-02-29"])
        XCTAssertEqual(Day(midnight, zone: .gmt).pastYears(in: history).map(\.description), ["2027-02-28", "2024-02-28"])
    }

    func testCivilDateAndMorningBoundary() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let midnight = try time("2026-12-14T00:00:00+08:00")
        for (second, expected) in [(0, "2026-12-13"), (17_999, "2026-12-13"), (18_000, "2026-12-14")] {
            let window = WritingWindow(now: midnight.addingTimeInterval(Double(second)), zone: shanghai)
            XCTAssertEqual(window.preferred.description, expected)
            XCTAssertEqual(window.today.description, "2026-12-14")
            XCTAssertEqual(window.yesterday.description, "2026-12-13")
        }
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let spring = WritingWindow(now: try time("2026-03-09T00:10:00-04:00"), zone: newYork)
        XCTAssertEqual(spring.yesterday.description, "2026-03-08")
        let autumn = WritingWindow(now: try time("2026-11-01T23:50:00-05:00"), zone: newYork)
        XCTAssertEqual(autumn.yesterday.description, "2026-10-31")
        for key in ["2026-02-29", "1900-02-29", "2026-04-31", "2026-4-03", "2026-11-1A", "0000-01-01"] {
            XCTAssertNil(Day(key), key)
        }
        XCTAssertNil(Day("../2028-12-02"))
        XCTAssertNotNil(Day("2028-02-29"))
    }
}
