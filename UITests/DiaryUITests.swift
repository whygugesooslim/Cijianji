import XCTest

extension XCUIApplication {
    @MainActor
    func seedPastYears(_ count: Int) throws -> [String] {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let day = calendar.component(.day, from: now)
        let years = (1...64).compactMap { offset -> String? in
            let date = DateComponents(year: year - offset, month: month, day: day)
            guard date.isValidDate(in: calendar) else { return nil }
            return String(format: "%04d-%02d-%02d", year - offset, month, day)
        }
        let dates = Array(years.prefix(count))
        var entries = Dictionary(uniqueKeysWithValues: dates.map { ($0, "车快进站时，隔着起雾的玻璃，一眼就认出了妈妈那把黄伞。") })
        // Ordinary entries on either side must never appear in the anniversary reader.
        entries[String(format: "%04d-%02d-%02d", year - 1, month, day == 1 ? 2 : 1)] = "出门去看雨。"
        launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        return dates
    }
}

extension XCUIElement {
    // Lifting over the same control after a horizontal drag isn't a tap.
    @MainActor func dragWithinContent() {
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.5))
        let end = start.withOffset(CGVector(dx: min(28, frame.width * 0.52), dy: 0))
        start.press(forDuration: 0.08, thenDragTo: end)
    }
}

@MainActor
final class DiaryUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("只在专用模拟器运行。")
        #endif
    }

    private func launch(arguments: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString] + arguments
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    private func see(_ id: String, line: UInt = #line) -> XCUIElement {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), id, line: line)
        return e
    }

    @discardableResult
    private func start(_ text: String) -> String {
        see("sky.surface").pinch(withScale: 2.2, velocity: 2.5)
        let field = see("editor.text")
        field.tap()
        field.typeText(text)
        return String(see("entry.date").label.suffix(10))
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testRevisitOnceFromHomeAlwaysFromSearch() throws {
        let days = try app.seedPastYears(3)
        launch(arguments: ["-theme", "whiteNebula"])
        func menu() {
            see("sky.surface").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.41)).tap()
        }
        menu()
        let original = see("sky.search").frame
        see("sky.revisit")
        snapshot("Revisit-Home")
        menu()
        menu()
        see("sky.revisit").tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[0]))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.08, thenDragTo: center.withOffset(CGVector(dx: -145, dy: 0)))
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[1]))
        see("reader.year." + days[2].prefix(4)).tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[2]))
        snapshot("Revisit-Reader")
        see("reader.close").tap()
        XCTAssertEqual(see("sky.search").frame.midY, original.midY, accuracy: 1)
        XCTAssertFalse(element("sky.revisit").exists)
        see("sky.search").tap()
        see("search.revisit")
        snapshot("Revisit-Search")
        app.buttons["照片"].tap()
        XCTAssertFalse(element("search.revisit").exists)
        app.buttons["全部"].tap()
        see("search.year." + days[1].prefix(4)).tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[1]))
        see("reader.close").tap()
        see("search.revisit").tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[0]))
        app.terminate()
        app.launch()
        menu()
        see("sky.search")
        XCTAssertFalse(element("sky.revisit").exists)
        see("sky.search").tap()
        see("search.revisit")
    }

    func testRevisitSingleYearFromSearchConsumesOnlyTheHomeHint() throws {
        let days = try app.seedPastYears(1)
        launch()
        let blank = CGVector(dx: 0.93, dy: 0.41)
        see("sky.surface").coordinate(withNormalizedOffset: blank).tap()
        see("sky.revisit")
        snapshot("Revisit-Night")
        see("sky.search").tap()
        see("search.revisit")
        let field = see("search.field")
        field.typeText("1")
        XCTAssertFalse(element("search.revisit").exists)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        see("search.revisit").tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[0]))
        XCTAssertFalse(element("reader.year." + days[0].prefix(4)).exists)
        app.swipeLeft()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[0]))
        see("reader.close").tap()
        see("search.revisit")
        see("search.close").tap()
        see("sky.surface").coordinate(withNormalizedOffset: blank).tap()
        see("sky.search")
        XCTAssertFalse(element("sky.revisit").exists)
    }

    func testRevisitLongHistoryKeepsTheChosenYearInView() throws {
        let days = try app.seedPastYears(10)
        let device = XCUIDevice.shared
        let initial = device.appearance
        defer { device.appearance = initial }
        device.appearance = .light
        launch(arguments: ["-DiaryShortcut", "diary.search", "-followSystemTheme", "NO"])
        see("search.revisit")
        snapshot("Revisit-SearchLight")
        let oldest = String(try XCTUnwrap(days.last).prefix(4))
        let year = element("search.year." + oldest)
        let row = see("search.year." + days[0].prefix(4)).frame
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width - 48, dy: row.midY))
        // XCTest reports a cell as hittable even if only the start of its
        // hit area reaches the viewport. Scroll until the whole year fits.
        for _ in 0..<4 where year.frame.maxX > app.frame.maxX - 15 {
            start.press(forDuration: 0.09, thenDragTo: start.withOffset(CGVector(dx: -180, dy: 0)))
        }
        XCTAssertTrue(year.isHittable)
        let edge = year.frame
        XCTAssertLessThanOrEqual(edge.maxX, app.frame.maxX - 15)
        snapshot("Revisit-Scrolled")
        year.tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(days[9]))
        let active = see("reader.year." + oldest)
        XCTAssertTrue(active.isHittable)
        XCTAssertTrue(active.isSelected)
        snapshot("Revisit-Oldest")
        see("reader.close").tap()
        XCTAssertTrue(see("search.year." + oldest).isHittable)
        XCTAssertEqual(year.frame.midX, edge.midX, accuracy: 1)
        snapshot("Revisit-Return")
        device.appearance = .dark
        XCTAssertTrue(see("search.year." + oldest).isHittable)
        XCTAssertEqual(year.frame.midX, edge.midX, accuracy: 1)
        snapshot("Revisit-SearchDark")
    }

    func testQuickActionsHandleAnEmptyVisitAndRetainTheDraft() {
        launch(arguments: ["-DiaryShortcut", "diary.write"])
        see("editor.text")
        see("entry.finish").tap()
        see("sky.surface")
        XCTAssertFalse(element("editor.text").exists)
        _ = start("82539")
        see("entry.finish").tap()
        see("reader.close")
        func reopen(_ type: String) {
            app.terminate()
            app.launchArguments[app.launchArguments.count - 1] = type
            app.launch()
        }
        reopen("diary.search")
        see("search.field")
        XCTAssertFalse(element("search.revisit").exists)
        see("search.close").tap()
        XCTAssertFalse(element("search.field").exists)
        reopen("diary.random")
        see("reader.text")
        reopen("diary.write")
        XCTAssertTrue((see("editor.text").value as? String)?.contains("82539") == true)
    }

    func testCancelHoldThenSealAndRestart() {
        launch()
        let day = start("121314")
        let button = see("entry.finish")
        // Leave the disc from its edge without travelling a full radius.
        let edge = button.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
        edge.press(forDuration: 0.39, thenDragTo: edge.withOffset(CGVector(dx: -17, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 1.35)
        XCTAssertFalse(element("reader.sealed").exists)
        XCTAssertTrue(button.isHittable)
        button.press(forDuration: 0.65)
        XCTAssertTrue(button.exists)
        XCTAssertFalse(element("reader.sealed").exists)
        button.tap()
        see("entry.edit").tap()
        let fields = app.textViews.matching(identifier: "editor.text")
        XCTAssertTrue(fields.element(boundBy: 1).waitForExistence(timeout: 6))
        let last = fields.element(boundBy: 1)
        last.tap()
        last.typeText("2359")
        see("entry.finish").press(forDuration: 1.72)
        see("reader.sealed")
        XCTAssertFalse(element("entry.edit").exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "reader.stamp").count, 2)

        app.terminate()
        app.launch()
        see("sky.day." + day).tap()
        see("reader.sealed")
        XCTAssertFalse(element("entry.edit").exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "reader.text").count, 2)
        see("reader.close").tap()
        see("sky.surface").pinch(withScale: 2.3, velocity: 2)
        XCTAssertNotEqual(String(see("entry.date").label.suffix(10)), day)
    }

    func testPlaceExpansionMoveAndSearch() {
        launch()
        let day = start("睡前洗了个脚")
        see("entry.stamp").tap()
        let city = see("stamp.city")
        city.tap()
        city.typeText("Cape Town")
        let place = see("stamp.place")
        place.tap()
        place.typeText("Pier 8")
        see("stamp.save").tap()
        see("entry.finish").tap()
        let mark = see("reader.stamp")
        XCTAssertTrue(mark.label.contains("Cape Town"))
        XCTAssertFalse(mark.label.contains("Pier 8"))
        mark.dragWithinContent()
        XCTAssertFalse(mark.label.contains("Pier 8"))
        let before = see("reader.text").frame
        mark.tap()
        XCTAssertTrue(mark.label.contains("Pier 8"))
        XCTAssertEqual(element("reader.text").frame, before)
        see("entry.edit").tap()
        see("entry.stamp").tap()
        see("stamp.move").tap()
        XCTAssertTrue(element("entry.stamp").waitForNonExistence(timeout: 5))
        see("entry.finish").tap()

        let sky = see("sky.surface")
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.48)).tap()
        see("sky.search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("洗脚")
        let hit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.20'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        XCTAssertTrue(hit.label.contains("洗了个脚"))
        XCTAssertFalse(hit.identifier.hasSuffix(day))
        app.buttons["照片"].tap()
        XCTAssertTrue(app.staticTexts["没有找到"].waitForExistence(timeout: 5))
        app.buttons["全部"].tap()
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "Pier 8")
        let location = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pier 8'")).firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        hit.tap()
        XCTAssertTrue(see("reader.stamp").label.contains("Cape Town"))
    }

    func testDeleteAndWriteAgain() {
        launch()
        let day = start("1015")
        see("entry.date").tap()
        see("entry.delete").tap()
        let confirmation = app.buttons["删除整篇"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.tap()
        see("sky.surface")
        XCTAssertFalse(element("sky.day." + day).exists)
        let newDay = start("1123")
        XCTAssertEqual(day, newDay)
        see("entry.finish").tap()
        let text = see("reader.text")
        XCTAssertTrue(text.label.contains("1123") || (text.value as? String)?.contains("1123") == true)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "reader.stamp").count, 1)
    }

    func testTwoDaysSwipeAndRandomRevisit() {
        launch(arguments: ["-DiaryNoGesturePrediction"])
        let first = start("1701")
        see("entry.date").tap()
        see("entry.change").tap()
        let second = String(see("entry.date").label.suffix(10))
        XCTAssertNotEqual(first, second)
        // The destination editor should accept the first key without another tap.
        let field = see("editor.text")
        field.typeText("1203")
        see("entry.finish").tap()
        let date = see("reader.date")
        XCTAssertTrue(date.label.hasSuffix(second))
        let text = see("reader.text")
        XCTAssertTrue(text.label.contains("1203") || (text.value as? String)?.contains("1203") == true)
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: second > first ? 0.15 : 0.85, dy: 0.5))
        // A short pull must leave the same page ready for the next drag.
        center.press(forDuration: 0.08, thenDragTo: center.withOffset(CGVector(dx: second > first ? -40 : 40, dy: 0)))
        XCTAssertTrue(date.label.hasSuffix(second))
        center.press(forDuration: 0.08, thenDragTo: edge)
        let dates = app.descendants(matching: .any).matching(identifier: "reader.date")
        func showing(_ day: String) -> XCUIElement {
            dates.matching(NSPredicate(format: "label ENDSWITH %@", day)).firstMatch
        }
        XCTAssertTrue(showing(first).waitForExistence(timeout: 5))
        let opposite = app.coordinate(withNormalizedOffset: CGVector(dx: second > first ? 0.85 : 0.15, dy: 0.5))
        center.press(forDuration: 0.08, thenDragTo: opposite)
        XCTAssertTrue(showing(second).waitForExistence(timeout: 5))
        XCTAssertFalse(showing(first).exists)
        see("reader.close").tap()
        let sky = see("sky.surface")
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.41)).tap()
        see("sky.random").tap()
        XCTAssertTrue(see("reader.date").label.hasSuffix(min(first, second)))
    }
}
