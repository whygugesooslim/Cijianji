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
        app.launchEnvironment["DiaryTestEntries"] = #"{"2024-04-14":"桥上的风"}"#
        try open()
        see("sky.surface").pinch(withScale: 2.5, velocity: 2)
        see("editor.add").tap()
        see("editor.photo").tap()
        let grid = app.images.matching(identifier: "PXGGridLayout-Info")
        // Photos can still be starting its picker service on a newly created device.
        XCTAssertTrue(grid.element(boundBy: 1).waitForExistence(timeout: 30))
        // Dismissing a prepared picker must release its old delegate and
        // selection. The next request starts with an untouched insertion point.
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "关闭", "Cancel", "Close"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        cancel.tap()
        XCTAssertTrue(grid.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["media.photo"].exists)
        see("editor.add").tap()
        see("editor.photo").tap()
        XCTAssertTrue(grid.element(boundBy: 1).waitForExistence(timeout: 15))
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
        let date = String(see("reader.date").label.suffix(10))
        see("reader.close").tap()
        app.terminate()
        app.launchArguments += ["-DiarySlowMedia", "-DiaryNoGesturePrediction"]
        app.launch()
        see("sky.day." + date)
        see("sky.surface").pinch(withScale: 0.5, velocity: -1.5)
        see("sky.locate." + date).tap()
        XCTAssertEqual(see("reader.date").label, "日记 " + date)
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

        // Cold page turn, using the very same images and caption. The library
        // survives the relaunch, the in-memory bitmap cache does not.
        let frame = reopened.frame
        app.terminate()
        app.launchArguments += ["-DiaryShortcut", "diary.search"]
        app.launch()
        see("search.field").typeText("桥")
        see("search.2024-04-14").tap()
        let label = see("reader.date")
        XCTAssertEqual(label.label, "日记 2024-04-14")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.61))
        start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: app.frame.width * 0.6, dy: 0)),
                    withVelocity: XCUIGestureVelocity(rawValue: 340), thenHoldForDuration: 0.15)
        XCTAssertTrue(label.wait(for: \.label, toEqual: "日记 " + date, timeout: 5))
        XCTAssertEqual(photos.count, 2)
        XCTAssertEqual(reopened.value as? String, "161209")
        XCTAssertEqual(reopened.frame.minY, frame.minY, accuracy: 1)
        XCTAssertEqual(reopened.frame.minX, frame.minX, accuracy: 1)
    }

    private func settings() {
        see("sky.surface").coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.48)).tap()
        see("sky.theme").tap()
        see("theme.settings").tap()
    }

    private let localStorage = NSPredicate(format:
        "(label BEGINSWITH '我的' OR label BEGINSWITH[c] 'On My') AND label CONTAINS[c] 'iPhone'")
    private var onPhone: XCUIElement { any.matching(localStorage).firstMatch }

    private func saveInFiles(cancel: Bool = false, tag: String? = nil) {
        // A new phone can open the Locations list before it has a default folder.
        // The Save button only exists once a writable destination is selected.
        let saving = NSPredicate(format: "label IN %@", ["存储", "Save", "保存"])
        let save = app.buttons.matching(saving).firstMatch
        let ready = any.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [saving, localStorage])).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 30))
        if !save.exists, onPhone.waitForExistence(timeout: 5), onPhone.isHittable { onPhone.tap() }
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        if cancel {
            let bar = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.width * 0.3, dy: save.frame.midY))
            bar.press(forDuration: 0.09, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.66)),
                      withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(save.waitForNonExistence(timeout: 5))
            return
        }
        if let tag {
            let name = app.textFields.matching(NSPredicate(format: "value BEGINSWITH '日记-'")).firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            // Sort before dated exports in a name-ordered folder.
            app.typeText("0-" + tag)
            let tagged = app.textFields.matching(NSPredicate(format: "value CONTAINS %@", tag)).firstMatch
            XCTAssertTrue(tagged.waitForExistence(timeout: 3))
        }
        save.tap()
        let keep = app.buttons.matching(NSPredicate(format: "label IN %@", ["保留两者", "两者都保留", "Keep Both"])).firstMatch
        if keep.waitForExistence(timeout: 2) { keep.tap() }
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    }

    func testExportSingleAndMultipleChoicesFollowTheVisibleCheckmarks() throws {
        app.launchEnvironment["DiaryTestEntries"] = #"{"2026-06-20":"雨","2026-06-18":"风","2026-06-14":"晴"}"#
        try open()
        settings()
        see("settings.export").tap()
        let action = app.buttons["export.go"]
        XCTAssertTrue(action.waitForExistence(timeout: 5) && action.isEnabled)
        app.buttons["单篇"].tap()
        let first = app.buttons["2026-06-20"], next = app.buttons["2026-06-18"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(action.isEnabled)
        first.tap()
        XCTAssertTrue(first.isSelected && action.isEnabled)
        next.tap()
        XCTAssertTrue(next.isSelected && !first.isSelected)
        app.buttons["多选"].tap()
        XCTAssertFalse(next.isSelected || action.isEnabled)
        next.tap()
        first.tap()
        XCTAssertTrue(first.isSelected && next.isSelected && action.isEnabled)
        next.tap()
        XCTAssertTrue(first.isSelected && !next.isSelected && action.isEnabled)
        first.tap()
        XCTAssertFalse(action.isEnabled)
        app.buttons["日期范围"].tap()
        XCTAssertTrue(action.isEnabled)
    }

    func testCancelLongExportAndRetry() throws {
        // Use real disk work, with no timing overrides in the app.
        var entries = [String: String]()
        for year in 2000..<2024 {
            for month in 1...12 {
                for day in 1...28 {
                    entries[String(format: "%04d-%02d-%02d", year, month, day)] = "雨"
                }
            }
        }
        app.launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        try open()
        XCTAssertTrue(any["sky.surface"].waitForExistence(timeout: 35))
        settings()
        see("settings.export").tap()
        let action = app.buttons["export.go"]
        func choose(_ name: String) {
            see("export.kind").tap()
            app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.tap()
        }
        choose("文字和原始媒体")
        // Cancel first while writing, then hold Stop across the last write.
        for hold in [false, true] {
            action.tap()
            if action.label != "取消导出" {
                XCTAssertTrue(action.wait(for: \.label, toEqual: "取消导出", timeout: 3))
            }
            if hold { action.press(forDuration: 3) } else { action.tap() }
            XCTAssertTrue(action.wait(for: \.label, toEqual: "导出", timeout: 4))
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 3))
        }
        choose("纯文字")
        action.tap()
        saveInFiles(cancel: true)
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(see("settings.export").isHittable)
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
        see("settings.storage").tap()
        see("storage.total")
        XCTAssertTrue(app.staticTexts["手绘"].exists)
        see("storage.check").tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已核对 1 天、1 份附件'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        app.alerts.buttons["好"].tap()
        XCTAssertFalse(any["storage.repair"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        see("settings.export").tap()
        let export = see("export.go")
        XCTAssertTrue(app.buttons["export.go"].exists)
        XCTAssertEqual(export.label, "导出")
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
            if kind == "文字和原始媒体" {
                export.tap()
                saveInFiles(cancel: true)
                XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 5))
                XCTAssertEqual(export.frame.midY, compactY, accuracy: 3)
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
        let storage = see("settings.storage")
        let anchor = storage.frame.midY
        storage.tap()
        XCTAssertTrue(see("storage.total").isHittable)
        let back = app.navigationBars["本机储存空间"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        back.tap()
        XCTAssertEqual(see("settings.storage").frame.midY, anchor, accuracy: 3)
        let toggle = see("settings.fingerGlow")
        let button = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5))
        XCTAssertEqual(toggle.value as? String, "1")
        button.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()
        app.launch()
        let sky = see("sky.surface")
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.48)).tap()
        let theme = see("sky.theme")
        let start = theme.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.56, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -117)))
        XCTAssertFalse(any["settings.fingerGlow"].exists)
        theme.press(forDuration: 0.6)
        let restored = see("settings.fingerGlow")
        XCTAssertEqual(restored.value as? String, "0")
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5)).tap()
        XCTAssertEqual(restored.value as? String, "1")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(see("sky.surface").isHittable)
        XCTAssertFalse(any["theme.settings"].exists)
    }

    func testCancelFolderPickerKeepsSyncOff() throws {
        try open()
        settings()
        let link = see("settings.folder")
        let start = link.frame.midY
        link.tap()
        XCTAssertTrue(see("folder.create").isHittable)
        XCTAssertEqual(see("folder.choose").label, "加入已有同步")
        see("folder.choose").tap()
        let action = app.buttons.matching(NSPredicate(format: "label IN %@",
            ["打开", "Open", "取消", "Cancel", "关闭", "Close"])).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 30))
        if ["打开", "Open"].contains(action.label) {
            let bar = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.width * 0.3, dy: action.frame.midY))
            bar.press(forDuration: 0.09, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.66)),
                      withVelocity: .fast, thenHoldForDuration: 0)
        } else { action.tap() }
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
        XCTAssertTrue(see("folder.choose").isEnabled)
        XCTAssertFalse(any["folder.now"].exists)
        XCTAssertFalse(any["folder.confirm"].exists)
        app.navigationBars["文件夹同步"].buttons.firstMatch.tap()
        XCTAssertEqual(see("settings.folder").frame.midY, start, accuracy: 3)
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
        let field = see("lock.password")
        let submit = see("lock.proceed")
        XCTAssertFalse(submit.isEnabled)
        field.tap()
        field.typeText("3")
        let keyboard = app.keyboards.firstMatch
        let numeric = keyboard.exists && keyboard.frame.intersects(app.frame) && keyboard.keys["2"].exists
        phrase.tap()
        XCTAssertTrue(phrase.isSelected)
        if numeric {
            XCTAssertTrue(keyboard.keys["e"].waitForExistence(timeout: 4))
            XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY)
        }
        six.tap()
        XCTAssertTrue(six.isSelected)
        if numeric { XCTAssertTrue(keyboard.keys["2"].waitForExistence(timeout: 4)) }
        field.typeText("39")
        let repeated = see("lock.repeated")
        XCTAssertTrue(repeated.isHittable)
        see("lock.back").tap()
        XCTAssertTrue(see("lock.enable").isHittable)
        XCTAssertFalse(field.exists)
        bar.buttons.firstMatch.tap()
        XCTAssertEqual(see("settings.lock").frame.minY, start, accuracy: 3)
    }

    private func chooseBackup(tag: String, retry: Bool) {
        let current = NSPredicate(format: "label CONTAINS %@", tag)
        let backup = any.matching(current).firstMatch
        // File Provider can take over ten seconds to start on a new simulator.
        // Wait for a real document-picker element before inspecting the folder.
        let locations = NSPredicate(format: "label IN %@", ["浏览", "Browse", "最近项目", "Recents"])
        let provider = any.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [current, locations, localStorage])).firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 30))
        if retry {
            // Re-enter the same restore panel without changing the type or password.
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "关闭", "Cancel", "Close"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(provider.waitForNonExistence(timeout: 5))
            let reopen = see("backup.proceed")
            XCTAssertTrue(reopen.isEnabled)
            reopen.tap()
            XCTAssertTrue(provider.waitForExistence(timeout: 30))
        }
        if !backup.waitForExistence(timeout: 3) {
            let browse = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["浏览", "Browse"])).firstMatch
            if browse.exists, browse.isHittable { browse.tap() }
            if onPhone.waitForExistence(timeout: 5), onPhone.isHittable { onPhone.tap() }
            // Files may expose only the visible cells of a long directory.
            if !backup.waitForExistence(timeout: 3) {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.77))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.31))
                for _ in 0..<8 {
                    start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
                    if backup.exists { break }
                }
            }
        }
        XCTAssertTrue(backup.exists)
        backup.tap()
        let openDocument = app.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
        if openDocument.waitForExistence(timeout: 2) && openDocument.isEnabled { openDocument.tap() }
    }

    func testLockedWritingAndSingleReview() throws {
        _ = try app.seedPastYears(1)
        try open()
        func write(_ text: String) {
            let input = see("editor.text")
            input.tap()
            input.typeText(text)
            see("entry.finish").tap()
        }
        let pass = String(Int.random(in: 100000...999999))
        see("sky.surface").pinch(withScale: 2.3, velocity: 2.5)
        write("13001")
        see("reader.close").tap()
        settings()
        see("settings.lock").tap()
        see("lock.enable")
        app.buttons["日记密码"].tap()
        see("lock.delay").tap()
        app.buttons["立即"].tap()
        see("lock.enable").tap()
        for name in ["lock.password", "lock.repeated"] {
            let field = see(name)
            field.tap()
            field.typeText(pass)
        }
        see("lock.proceed").tap()
        let groups = (0..<2).flatMap { see("recovery.row.\($0)").label.split(separator: " ").map(String.init) }
        XCTAssertEqual(groups.count, 8)
        app.buttons["已记下，开始核对"].tap()
        let challenge = see("lock.answer")
        let number = try XCTUnwrap(Int((challenge.placeholderValue ?? challenge.label).filter(\.isNumber)))
        guard (1...8).contains(number) else { XCTFail(); return }
        challenge.tap()
        challenge.typeText(groups[number - 1])
        see("lock.proceed").tap()
        see("lock.configure")

        // Simulate the same launch intent that UIKit sends for the Home Screen item.
        app.terminate()
        app.launchArguments += ["-DiaryShortcut", "diary.write"]
        app.launch()
        see("entry.review")
        XCTAssertFalse(any["lock.proof"].exists)
        XCTAssertFalse(any["reader.text"].exists)
        write("24002")
        XCTAssertEqual(any.matching(identifier: "reader.text").count, 1)
        see("entry.review").tap()
        see("lock.cancel").tap()
        see("reader.close").tap()
        see("sky.surface").pinch(withScale: 2.3, velocity: 2)
        write("35003")
        XCTAssertEqual(any.matching(identifier: "reader.text").count, 1)
        app.terminate()
        app.launchArguments.removeLast(2)
        app.launch()
        let sky = see("sky.surface")
        XCTAssertFalse(any["lock.proof"].exists)
        XCTAssertEqual(any.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).count, 0)
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.48)).tap()
        XCTAssertFalse(any["sky.revisit"].exists)
        see("sky.search").tap()
        let proof = see("lock.proof")
        proof.tap()
        proof.typeText(pass)
        see("lock.proceed").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        see("search.revisit")
        search.tap()
        search.typeText("24002")
        XCTAssertFalse(any["search.revisit"].exists)
        let hit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.20'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 6))
        hit.tap()
        see("reader.close")
        XCTAssertEqual(any.matching(identifier: "reader.text").count, 3)
        XCTAssertFalse(proof.exists)
        // Leave a real private page mounted, not just the empty sky.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        app.activate()
        let lockedSky = see("sky.surface")
        XCTAssertFalse(proof.exists)
        XCTAssertFalse(any["reader.text"].exists)
        XCTAssertEqual(any.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).count, 0)
        lockedSky.press(forDuration: 0.65)
        XCTAssertFalse(proof.exists)
        lockedSky.pinch(withScale: 2.3, velocity: 2.5)
        write("46004")
        XCTAssertEqual(any.matching(identifier: "reader.text").count, 1)
        see("entry.review").tap()
        see("lock.proof").tap()
        proof.typeText(pass)
        see("lock.proceed").tap()
        see("reader.close")
        XCTAssertEqual(any.matching(identifier: "reader.text").count, 4)
        see("reader.close").tap()
        settings()
        see("settings.lock").tap()
        see("lock.configure")
        XCTAssertFalse(proof.exists)
        app.buttons["关闭应用锁"].tap()
        proof.tap()
        proof.typeText(pass)
        see("lock.proceed").tap()
        see("lock.enable")
    }

    func testEncryptedBackupPickerAndRestore() throws {
        // An earlier backup in Recents must not make this run pass.
        let tag = String(Int.random(in: 100_000_000...999_999_999))
        try open()
        see("sky.surface").pinch(withScale: 2.5, velocity: 2)
        let input = see("editor.text")
        input.tap()
        input.typeText("413512")
        see("entry.finish").tap()
        see("reader.close").tap()
        settings()
        see("settings.backup").tap()
        let proceed = see("backup.proceed")
        proceed.tap()
        let groups = (0..<2).flatMap { see("recovery.row.\($0)").label.split(separator: " ").map(String.init) }
        XCTAssertEqual(groups.count, 8)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 })
        proceed.tap()
        let challenge = see("backup.password")
        let label = challenge.placeholderValue ?? challenge.label
        let index = try XCTUnwrap(Int(label.filter(\.isNumber)))
        XCTAssertTrue((1...8).contains(index))
        challenge.tap()
        challenge.typeText(groups[index - 1])
        proceed.tap()
        saveInFiles(tag: tag)

        app.terminate()
        try open()
        settings()
        see("settings.backup").tap()
        for mode in ["验证", "恢复"] {
            app.buttons[mode].tap()
            XCTAssertTrue(app.buttons[mode].isSelected)
            let field = see("backup.password")
            field.tap()
            field.typeText(groups.joined())
            see("backup.proceed").tap()
            chooseBackup(tag: tag, retry: mode == "恢复")
            let text = mode == "验证" ? "验证通过。共 1 天" : "补入 1 天"
            let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            XCTAssertTrue(report.waitForExistence(timeout: 9))
            app.alerts.buttons[mode == "验证" ? "暂不使用" : "沿用这把密钥"].tap()
        }
        app.buttons["备份"].tap()
        XCTAssertTrue(see("backup.password").isHittable)
        XCTAssertFalse(any["recovery.row.0"].exists)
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
        // A dark system can present its location prompt over a light manual choice.
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.48)).tap()
        see("sky.theme").tap()
        XCTAssertTrue(see("theme.whiteNebula").isSelected)
        see("theme.close").tap()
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
