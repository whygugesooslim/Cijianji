import XCTest

@MainActor
final class SearchUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("只在专用模拟器运行。")
        #endif
    }

    private func launch(theme: String = "whiteNebula") {
        continueAfterFailure = false
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString, "-DiaryShortcut", "diary.search",
                               "-followSystemTheme", "NO", "-theme", theme]
        app.launch()
    }

    private func element(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "search." + name).firstMatch
    }

    @discardableResult private func see(_ name: String, line: UInt = #line) -> XCUIElement {
        let item = element(name)
        XCTAssertTrue(item.waitForExistence(timeout: 5), name, line: line)
        return item
    }

    func testYearFilterKeepsWordsAndClearsBackToRevisit() throws {
        let dates = try app.seedPastYears(10)
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        device.appearance = .dark
        launch(theme: "nebula")
        see("revisit")
        let field = see("field")
        let query = "玻璃 黄伞 -雨"
        field.typeText(query)
        see(dates[0])
        see("dates").tap()
        let year = String(dates[1].prefix(4))
        let yearButton = see("range.year." + year)
        let newest = element("range.year." + dates[0].prefix(4))
        XCTAssertTrue(newest.isHittable)
        XCTAssertGreaterThanOrEqual(newest.frame.minX, app.frame.minX + 22)
        XCTAssertTrue(yearButton.isHittable)
        XCTAssertGreaterThan(yearButton.frame.minY, field.frame.maxY)
        yearButton.tap()
        XCTAssertTrue(see("range.edit").label.contains(year))
        see(dates[1])
        XCTAssertTrue(element(dates[0]).waitForNonExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, query)
        app.buttons["照片"].tap()
        XCTAssertTrue(app.staticTexts["没有找到"].waitForExistence(timeout: 4))
        app.buttons["全部"].tap()
        see(dates[1])
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count))
        see(dates[1])
        XCTAssertFalse(element("revisit").exists)
        see("range.clear").tap()
        see("revisit")
        XCTAssertFalse(element("range.edit").exists)
        see("close").tap()
    }

    func testCustomDatesCanBeEditedAndOpened() throws {
        let entries = ["2024-04-01": "京都的第一场雨", "2024-04-26": "雨后的京都", "2025-01-01": "京都落雪"]
        app.launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        launch()
        see("dates").tap()
        let start = see("range.from")
        let end = see("range.to")
        XCTAssertFalse(start.frame.intersects(end.frame))
        for name in ["close", "range.apply", "range.year.2024"] {
            let item = element(name)
            XCTAssertLessThanOrEqual(item.frame.maxX, app.frame.maxX - 12)
            XCTAssertTrue(item.isHittable)
        }
        start.tap()
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS '4月15日'")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 3))
        day.tap()
        see("range.apply").tap()
        XCTAssertTrue(see("range.edit").label.contains("2024-04-15"))
        see("2025-01-01")
        see("2024-04-26")
        XCTAssertFalse(element("2024-04-01").exists)
        see("range.edit").tap()
        see("range.to").tap()
        let later = app.buttons.matching(NSPredicate(format: "label CONTAINS '1月10日'")).firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 3))
        later.tap()
        XCTAssertEqual(see("range.to").value as? String, "2025-01-10")
        see("dates").tap()
        XCTAssertTrue(see("range.edit").label.contains("2025-01-01"))
        see("field").tap()
        see("field").typeText("京都 雨")
        XCTAssertTrue(element("2025-01-01").waitForNonExistence(timeout: 3))
        see("2024-04-26").tap()
        XCTAssertTrue(app.descendants(matching: .any)["reader.date"].waitForExistence(timeout: 5))
    }
}
