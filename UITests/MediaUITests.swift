import XCTest

final class MediaUITests: XCTestCase {
    @MainActor func testWriteFormatDrawAndReopen() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString]
        app.launch()

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func find(_ identifier: String, line: UInt = #line) -> XCUIElement {
            let match = element(identifier)
            XCTAssertTrue(match.waitForExistence(timeout: 9), identifier, line: line)
            return match
        }

        find("sky.surface").pinch(withScale: 2.1, velocity: 2)
        let body = find("editor.text")
        body.tap()
        body.typeText("241207")
        find("editor.format").tap()
        let normal = app.buttons["正文"], heading = app.buttons["标题"]
        XCTAssertTrue(normal.isSelected)
        let location = normal.frame
        heading.tap()
        XCTAssertTrue(heading.isSelected)
        XCTAssertEqual(normal.frame, location)
        normal.tap()
        XCTAssertTrue(normal.isSelected)
        let underline = find("format.underline")
        underline.tap()
        XCTAssertTrue(underline.wait(for: \.isSelected, toEqual: true, timeout: 4))
        find("ink.gold").tap()
        find("editor.add").tap()
        XCTAssertTrue(find("editor.photo").isEnabled)

        // A denied or unavailable microphone must still allow returning to the same text.
        // Do not open the photo library and never approve a microphone request in this test.
        find("editor.audio").tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.alerts.buttons.matching(NSPredicate(
            format: "label IN %@", ["不允许", "Don’t Allow", "Don't Allow", "不允許"])).firstMatch
        if deny.waitForExistence(timeout: 2) {
            let before = find("record.cancel").frame.midY
            deny.tap()
            XCTAssertTrue(app.staticTexts["请在系统设置中允许访问麦克风。"].waitForExistence(timeout: 5))
            XCTAssertEqual(find("record.cancel").frame.midY, before, accuracy: 2)
        }
        find("record.cancel").tap()
        XCTAssertTrue(element("record.cancel").waitForNonExistence(timeout: 4))
        XCTAssertFalse(element("audio.play").exists)

        find("editor.add").tap()
        find("editor.sketch").tap()
        let sheet = find("sketch.canvas")
        let save = find("sketch.save")
        XCTAssertFalse(save.isEnabled)
        let origin = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.36))
        let end = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.58))
        origin.press(forDuration: 0.09, thenDragTo: end)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        save.doubleTap()
        let sketch = find("media.drawing")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "media.drawing").count, 1)
        XCTAssertFalse(app.alerts["手绘保存未完成，请重试"].exists)
        if app.keyboards.firstMatch.exists { find("editor.keyboard").tap() }
        sketch.press(forDuration: 0.65)
        find("media.caption").tap()
        find("editor.caption").typeText("桥边的树")
        find("entry.finish").tap()
        _ = find("reader.text")
        app.terminate()

        app.launch()
        let day = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'sky.day.'")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 12))
        day.tap()
        let text = find("reader.text")
        XCTAssertTrue(text.label.contains("241207") || (text.value as? String)?.contains("241207") == true)
        XCTAssertEqual(find("reader.caption").value as? String, "桥边的树")
        XCTAssertFalse(element("audio.play").exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "reader.stamp").count, 1)
        let drawing = find("media.drawing")
        drawing.dragWithinContent()
        XCTAssertFalse(element("media.close").exists)
        drawing.tap()
        find("media.close").tap()
        find("reader.close").tap()
        _ = find("sky.surface")
        #else
        throw XCTSkip("媒体回放只在独立测试库运行。")
        #endif
    }
}
