import XCTest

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
