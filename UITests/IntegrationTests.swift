import CoreLocation
import XCTest

@MainActor
final class IntegrationTests: XCTestCase {
    let app = XCUIApplication()
    private var any: XCUIElementQuery { app.descendants(matching: .any) }

    private func open(permitLocation: Bool = false) throws {
        #if targetEnvironment(simulator)
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(device.hasPrefix("DiaryIntegration-"), "系统面板只在专用模拟器验证。")
        #else
        throw XCTSkip("系统面板只在专用模拟器验证。")
        #endif
        continueAfterFailure = false
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString]
        if permitLocation {
            app.launchArguments += ["-DiaryLocation", "-DiaryFirst"]
            XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: -33.9249, longitude: 18.4241))
        }
        app.launch()
    }

    @discardableResult
    private func see(_ name: String, line: UInt = #line) -> XCUIElement {
        let item = any.matching(identifier: name).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 9), name, line: line)
        return item
    }

    func testPickTwoPhotosAndReopen() throws {
        try open()
        see("sky.surface").pinch(withScale: 2.5, velocity: 2)
        see("editor.add").tap()
        see("editor.photo").tap()
        let grid = app.images.matching(identifier: "PXGGridLayout-Info")
        // Photos can still be starting its picker service on a newly created device.
        XCTAssertTrue(grid.element(boundBy: 1).waitForExistence(timeout: 30))
        for index in 0...1 {
            let frame = grid.element(boundBy: index).frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        }
        let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '添加' OR label BEGINSWITH 'Add' OR label == '完成' OR label == 'Done'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let photos = app.buttons.matching(identifier: "media.photo")
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 12))
        if app.keyboards.firstMatch.exists { see("editor.keyboard").tap() }
        photos.firstMatch.press(forDuration: 0.65)
        see("media.caption").tap()
        let caption = see("editor.caption")
        caption.typeText("161209")
        XCTAssertEqual(caption.value as? String, "161209")
        see("entry.finish").tap()
        see("reader.close").tap()
        app.terminate()
        app.launch()
        let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 10))
        day.tap()
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 8))
        let reopened = see("reader.caption")
        XCTAssertEqual(any.matching(identifier: "reader.caption").count, 1)
        XCTAssertEqual(reopened.value as? String, "161209")
        XCTAssertGreaterThan(reopened.frame.minY, photos.element(boundBy: 1).frame.maxY)
        XCTAssertEqual(any.matching(identifier: "reader.stamp").count, 1)
        photos.firstMatch.dragWithinContent()
        XCTAssertFalse(any["media.close"].exists)
        photos.firstMatch.tap()
        see("media.close").tap()
    }

    private func settings() {
        see("sky.surface").coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.48)).tap()
        see("sky.theme").tap()
        see("theme.settings").tap()
    }

    private let localStorage = NSPredicate(format:
        "(label BEGINSWITH '我的' OR label BEGINSWITH[c] 'On My') AND label CONTAINS[c] 'iPhone'")
    private var onPhone: XCUIElement { any.matching(localStorage).firstMatch }

    private func saveInFiles() {
        // A new phone can open the Locations list before it has a default folder.
        // The Save button only exists once a writable destination is selected.
        let saving = NSPredicate(format: "label IN %@", ["存储", "Save", "保存"])
        let save = app.buttons.matching(saving).firstMatch
        let ready = any.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [saving, localStorage])).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 30))
        if !save.exists, onPhone.waitForExistence(timeout: 5), onPhone.isHittable { onPhone.tap() }
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        save.tap()
        let keep = app.buttons.matching(NSPredicate(format: "label IN %@", ["保留两者", "两者都保留", "Keep Both"])).firstMatch
        if keep.waitForExistence(timeout: 2) { keep.tap() }
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    }

    func testSettingsAndExport() throws {
        try open()
        see("sky.surface").pinch(withScale: 2.5, velocity: 2)
        let input = see("editor.text")
        input.tap()
        input.typeText("2026")
        see("editor.add").tap()
        see("editor.sketch").tap()
        let canvas = see("sketch.canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.22)).press(
            forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.77, dy: 0.5)))
        let mark = see("sketch.save")
        XCTAssertTrue(mark.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        mark.tap()
        see("media.drawing")
        see("entry.finish").tap()
        see("reader.close").tap()
        settings()
        see("settings.export").tap()
        let export = see("export.go")
        let compactY = export.frame.midY
        XCTAssertGreaterThan(compactY, app.frame.height * 0.6)
        let all = app.buttons["全部"], span = app.buttons["日期范围"]
        XCTAssertTrue(all.isSelected)
        let center = CGVector(dx: 0.5, dy: 0.5)
        all.coordinate(withNormalizedOffset: center).press(forDuration: 0.08,
            thenDragTo: span.coordinate(withNormalizedOffset: center), withVelocity: .slow,
            thenHoldForDuration: 0.12)
        XCTAssertTrue(span.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        XCTAssertLessThan(export.frame.midY, compactY - 60)
        all.tap()
        XCTAssertTrue(all.isSelected)
        XCTAssertTrue(app.datePickers.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(export.frame.midY, compactY, accuracy: 3)
        for kind in ["纯文字", "文字和原始媒体", "日记册 PDF"] {
            if kind != "纯文字" {
                see("export.kind").tap()
                let option = app.buttons.matching(NSPredicate(format: "label == %@", kind)).firstMatch
                XCTAssertTrue(option.waitForExistence(timeout: 5))
                option.tap()
            }
            export.tap()
            saveInFiles()
            XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(export.frame.midY, compactY, accuracy: 3)
        }
    }

    func testFontPreviewsKeepTheirPositions() throws {
        try open()
        settings()
        see("settings.fonts").tap()
        let rows = ["original", "kai", "song", "light"].map { see("font." + $0) }
        let frames = rows.map(\.frame)
        for index in [2, 1] {
            rows[index].tap()
            XCTAssertTrue(rows[index].wait(for: \.isSelected, toEqual: true, timeout: 3))
            XCTAssertEqual(rows.filter(\.isSelected).count, 1)
            XCTAssertEqual(rows.map(\.frame), frames)
        }
    }

    func testFingerGlowSettingSurvivesRelaunch() throws {
        try open()
        settings()
        XCTAssertTrue(see("settings.version").label.hasPrefix("此间集"))
        let toggle = see("settings.fingerGlow")
        let button = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5))
        XCTAssertEqual(toggle.value as? String, "1")
        button.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()
        app.launch()
        settings()
        let restored = see("settings.fingerGlow")
        XCTAssertEqual(restored.value as? String, "0")
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5)).tap()
        XCTAssertEqual(restored.value as? String, "1")
    }

    func testLockSetupEntry() throws {
        try open()
        settings()
        let start = see("settings.lock").frame.minY
        see("settings.lock").tap()
        let enable = see("lock.enable")
        let bar = app.navigationBars["应用锁"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(bar.frame.minY, app.frame.height * 0.25)
        enable.tap()
        let six = app.buttons["六位数字"], phrase = app.buttons["混合密码"]
        XCTAssertTrue(six.isSelected)
        phrase.tap()
        XCTAssertTrue(phrase.isSelected)
        six.tap()
        XCTAssertTrue(six.isSelected)
        let field = see("lock.password")
        see("lock.repeated")
        XCTAssertFalse(see("lock.proceed").isEnabled)
        field.tap()
        field.typeText("39")
        let repeated = see("lock.repeated")
        XCTAssertTrue(repeated.isHittable)
        see("lock.back").tap()
        XCTAssertTrue(see("lock.enable").isHittable)
        XCTAssertFalse(field.exists)
        bar.buttons.firstMatch.tap()
        XCTAssertEqual(see("settings.lock").frame.minY, start, accuracy: 3)
    }

    func testEncryptedBackupPickerAndRestore() throws {
        try open()
        see("sky.surface").pinch(withScale: 2.5, velocity: 2)
        let input = see("editor.text")
        input.tap()
        input.typeText("413512")
        see("entry.finish").tap()
        see("reader.close").tap()
        settings()
        see("settings.backup").tap()
        for id in ["backup.password", "backup.confirm"] {
            let field = see(id)
            field.tap()
            field.typeText("948376")
        }
        see("backup.proceed").tap()
        saveInFiles()

        app.terminate()
        try open()
        settings()
        see("settings.backup").tap()
        app.buttons["恢复"].tap()
        XCTAssertTrue(app.buttons["恢复"].isSelected)
        let field = see("backup.password")
        field.tap()
        field.typeText("948376")
        see("backup.proceed").tap()
        let backup = any.matching(NSPredicate(format: "label BEGINSWITH '日记-20'")).firstMatch
        // File Provider can take over ten seconds to start on a new simulator.
        // Wait for a real document-picker element before inspecting the folder.
        let locations = NSPredicate(format: "label BEGINSWITH '日记-20' OR label IN %@",
                                    ["浏览", "Browse", "最近项目", "Recents"])
        let provider = any.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [locations, localStorage])).firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 30))
        if !backup.waitForExistence(timeout: 3) {
            let browse = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["浏览", "Browse"])).firstMatch
            if browse.exists, browse.isHittable { browse.tap() }
            if onPhone.waitForExistence(timeout: 5), onPhone.isHittable { onPhone.tap() }
        }
        XCTAssertTrue(backup.waitForExistence(timeout: 7))
        backup.tap()
        let openDocument = app.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
        if openDocument.waitForExistence(timeout: 2) && openDocument.isEnabled { openDocument.tap() }
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '补入 1 天'")).firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 9))
    }

    func testAutomaticOrUnavailableCityDoesNotBlockWriting() throws {
        try open(permitLocation: true)
        defer { XCUIDevice.shared.location = nil }
        let once = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["允许一次", "Allow Once"])).firstMatch
        XCTAssertTrue(see("theme.whiteNebula").isSelected)
        XCTAssertFalse(once.exists)
        see("theme.confirm").tap()
        // Never let an interruption monitor replay the pinch during the fade.
        if once.waitForExistence(timeout: 7) {
            XCTAssertFalse(any["theme.confirm"].exists)
            once.tap()
            XCTAssertTrue(once.waitForNonExistence(timeout: 5))
        }
        let sky = see("sky.surface")
        XCTAssertTrue(sky.wait(for: \.isHittable, toEqual: true, timeout: 5))
        sky.pinch(withScale: 2.5, velocity: 2)
        let input = see("editor.text")
        input.tap()
        input.typeText("0500")
        let mark = see("entry.stamp")
        let city = any.matching(NSPredicate(format: "identifier == 'entry.stamp' AND (label CONTAINS '开普敦' OR label CONTAINS 'Cape Town')")).firstMatch
        let found = city.waitForExistence(timeout: 10)
        if !found {
            XCTAssertTrue(mark.label.contains("月") && mark.label.contains("日") && mark.label.contains(":"))
            XCTAssertFalse(mark.label.contains("-33.9249"))
        }
        see("entry.finish").tap()
        let saved = see("reader.stamp").label
        if found { XCTAssertTrue(saved.contains("开普敦") || saved.contains("Cape Town")) }
        else { XCTAssertTrue(saved.contains("日")) }
        see("reader.close").tap()
    }
}
