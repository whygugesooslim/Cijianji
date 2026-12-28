import XCTest

@MainActor
final class SkyUITests: XCTestCase {
    private func launch(firstVisit: Bool = false) throws -> XCUIApplication {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString]
        if firstVisit { app.launchArguments.append("-DiaryFirst") }
        app.launch()
        return app
        #else
        throw XCTSkip("仅在模拟器独立测试库运行。")
        #endif
    }

    @discardableResult
    private func wait(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "\(element)", file: file, line: line)
        return element
    }

    private func select(_ name: String, in app: XCUIApplication) {
        let river = name == "mist" || name == "glass"
        let button = wait(app.buttons["theme." + (river ? "river" : name)])
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 4))
        if !button.isSelected { button.tap() }
        XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 4))
        if river {
            let finish = name == "mist" ? "水纹" : "琉璃"
            if button.value as? String != finish { button.tap() }
            XCTAssertEqual(button.value as? String, finish)
        }
        XCTAssertFalse(app.buttons["theme.confirm"].exists)
        wait(app.buttons["theme.close"]).tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 4))
    }

    // A coarse grid keeps the cloud contours without comparing individual
    // grains, shimmering day markers or small changes in the sky clock.
    private func luminance(_ field: XCUIElement, width: Int = 12, height: Int = 26) throws -> [UInt8] {
        let image = try XCTUnwrap(field.screenshot().image.cgImage)
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            let gray = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            gray.interpolationQuality = .high
            gray.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    // Sample the actual paper behind the text, independent of the simulator's appearance.
    private func checkPaper(_ field: XCUIElement, light: Bool) throws {
        let pixels = try luminance(field, width: 8, height: 8)
        let level = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        if light { XCTAssertGreaterThan(level, 170) }
        else { XCTAssertLessThan(level, 100) }
    }

    func testFirstArcSnapsAndRemembersTheRiver() throws {
        let app = try launch(firstVisit: true)
        let sky = app.descendants(matching: .any)["sky.surface"]
        let top = wait(app.buttons["theme.whiteNebula"])
        XCTAssertTrue(top.isSelected)
        XCTAssertFalse(sky.exists)
        app.terminate()
        app.launch()
        wait(top)
        let next = wait(app.buttons["theme.river"])
        let horizon = next.frame
        func drag(_ item: XCUIElement, to target: XCUIElement) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            item.coordinate(withNormalizedOffset: center).press(forDuration: 0.08,
                thenDragTo: target.coordinate(withNormalizedOffset: center), withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        let anchor = top.frame
        let cloud = wait(app.buttons["theme.cloudDream"])
        let left = cloud.frame
        XCTAssertEqual(left.midY, horizon.midY, accuracy: 2)
        XCTAssertEqual((left.midX + horizon.midX) / 2, anchor.midX, accuracy: 2)
        XCTAssertLessThan(anchor.midY, left.midY)
        XCTAssertGreaterThan(wait(app.buttons["theme.galaxy"]).frame.midY, left.midY)
        let opposite = app.buttons["theme.fragments"]
        XCTAssertFalse(opposite.exists)
        let entry = wait(app.buttons["theme.confirm"]).frame
        // Return across the last-to-first seam before reversing into the river.
        for item in [app.buttons["theme.nebula"], opposite, app.buttons["theme.galaxy"], cloud, top] {
            wait(item).tap()
            XCTAssertTrue(item.wait(for: \.isSelected, toEqual: true, timeout: 4))
            XCTAssertEqual(item.frame.midX, anchor.midX, accuracy: 2)
            XCTAssertEqual(item.frame.midY, anchor.midY, accuracy: 2)
            XCTAssertEqual(wait(app.staticTexts["theme.name"]).label, item.label)
            XCTAssertEqual(app.buttons["theme.confirm"].frame, entry)
        }
        drag(next, to: top)
        XCTAssertTrue(next.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertEqual(next.frame.midX, anchor.midX, accuracy: 2)
        XCTAssertEqual(next.frame.midY, anchor.midY, accuracy: 2)
        let title = wait(app.staticTexts["theme.name"]).frame
        XCTAssertGreaterThan(anchor.width, 78)
        XCTAssertEqual(title.midX, anchor.midX, accuracy: 3)
        XCTAssertLessThan(title.maxY, entry.minY)
        XCTAssertEqual(next.value as? String, "水纹")
        let background = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42))
        background.tap()
        XCTAssertEqual(next.value as? String, "琉璃")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: title.midX, dy: title.midY)).tap()
        XCTAssertEqual(next.value as? String, "水纹")
        next.tap()
        XCTAssertEqual(next.value as? String, "琉璃")
        XCTAssertEqual(wait(app.staticTexts["theme.name"]).frame, title)
        XCTAssertEqual(app.buttons["theme.confirm"].frame, entry)
        let enter = wait(app.buttons["theme.confirm"])
        enter.tap()
        XCTAssertTrue(wait(sky).wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(enter.waitForNonExistence(timeout: 3))
        // Exercise the first live sky before restarting and checking persistence.
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.46)).tap()
        wait(app.buttons["sky.theme"])
        app.terminate()
        app.launch()
        let blank = wait(sky).coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.46))
        blank.tap()
        wait(app.buttons["sky.theme"]).tap()
        XCTAssertTrue(wait(next).isSelected)
        XCTAssertEqual(next.frame.midX, anchor.midX, accuracy: 2)
        XCTAssertLessThan(next.frame.midY, wait(top).frame.midY)
        XCTAssertEqual(top.frame.midY, wait(app.buttons["theme.nebula"]).frame.midY, accuracy: 2)
        XCTAssertEqual(next.value as? String, "琉璃")
        next.tap()
        XCTAssertEqual(next.value as? String, "水纹")
        wait(app.buttons["theme.close"]).tap()
        XCTAssertTrue(next.waitForNonExistence(timeout: 4))
        blank.tap()
        wait(app.buttons["sky.theme"]).tap()
        XCTAssertEqual(wait(next).value as? String, "水纹")
        let home = next.frame
        drag(top, to: next)
        XCTAssertTrue(top.wait(for: \.isSelected, toEqual: true, timeout: 4))
        // The snap saves even if the drawer never closes.
        app.terminate()
        app.launch()
        wait(sky)
        blank.tap()
        wait(app.buttons["sky.theme"]).tap()
        XCTAssertTrue(wait(top).isSelected)
        XCTAssertEqual(top.frame.midX, home.midX, accuracy: 2)
        XCTAssertEqual(top.frame.midY, home.midY, accuracy: 2)
    }

    func testColdAppearanceWhileWriting() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("只在试用模拟器切换外观。")
        #endif
        let device = XCUIDevice.shared
        let before = device.appearance
        defer { device.appearance = before }
        device.appearance = .dark
        let app = try launch()
        let sky = wait(app.descendants(matching: .any)["sky.surface"])
        sky.pinch(withScale: 2.5, velocity: 2)
        let field = wait(app.textViews["editor.text"].firstMatch)
        field.typeText("2626")
        try checkPaper(field, light: false)
        device.appearance = .light
        field.typeText("17")
        try checkPaper(field, light: true)
        device.appearance = .dark
        field.typeText("38")
        try checkPaper(field, light: false)
        XCTAssertTrue((field.value as? String ?? "").contains("26261738"))
        wait(app.buttons["entry.finish"]).tap()
        device.appearance = .light
        try checkPaper(wait(app.textViews["reader.text"].firstMatch), light: true)
        wait(app.buttons["reader.close"]).tap()
        wait(sky)
    }

    func testSystemAppearanceUpdatesOpenArcAndKeepsRiverTexture() throws {
        let app = try launch()
        let device = XCUIDevice.shared
        let before = device.appearance
        defer { device.appearance = before }
        let sky = wait(app.descendants(matching: .any)["sky.surface"])
        device.appearance = .dark
        sky.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        wait(app.buttons["sky.theme"]).tap()
        let night = wait(app.buttons["theme.nebula"])
        let top = night.frame
        let river = wait(app.buttons["theme.river"])
        river.tap()
        XCTAssertTrue(river.wait(for: \.isSelected, toEqual: true, timeout: 4))
        river.tap()
        XCTAssertEqual(river.value as? String, "琉璃")
        // A manual light choice on a dark system must survive the switcher's
        // two snapshots. Only a real system change should move the arc.
        device.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(wait(river).isSelected)
        XCTAssertEqual(river.value as? String, "琉璃")
        device.appearance = .light
        device.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        device.appearance = .dark
        app.activate()
        XCTAssertTrue(night.wait(for: \.isSelected, toEqual: true, timeout: 4))
        wait(app.buttons["theme.settings"]).tap()
        func toggle(_ id: String) -> XCUIElement {
            wait(app.descendants(matching: .any).matching(identifier: "settings." + id).firstMatch)
        }
        let follows = toggle("followTheme"), shuffle = toggle("shuffleThemes")
        XCTAssertEqual(follows.value as? String, "1")
        XCTAssertEqual(shuffle.value as? String, "0")
        let button = follows.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5))
        button.tap()
        XCTAssertFalse(shuffle.isEnabled)
        device.appearance = .light
        button.tap()
        wait(app.buttons["settings.back"]).tap()
        XCTAssertTrue(wait(river).isSelected)
        XCTAssertEqual(river.value as? String, "琉璃")
        XCTAssertEqual(river.frame.midY, top.midY, accuracy: 2)
        device.appearance = .dark
        XCTAssertTrue(night.wait(for: \.isSelected, toEqual: true, timeout: 4))

        wait(app.buttons["theme.close"]).tap()
        wait(sky).pinch(withScale: 2, velocity: 1.5)
        let field = wait(app.textViews["editor.text"].firstMatch)
        field.tap()
        field.typeText("23")
        for light in [true, false] {
            device.appearance = light ? .light : .dark
            field.typeText("1")
            try checkPaper(field, light: light)
            try checkPaper(wait(app.keyboards.firstMatch), light: light)
        }
        XCTAssertTrue((field.value as? String ?? "").contains("2311"))
    }

    func testBlankTapAndThemeChoices() throws {
        let app = try launch()
        let sky = wait(app.descendants(matching: .any)["sky.surface"])
        let blank = sky.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.47))
        let themes = app.buttons["sky.theme"]
        blank.tap()
        wait(themes)
        wait(app.buttons["sky.search"])
        wait(app.buttons["sky.random"])
        blank.tap()
        XCTAssertTrue(themes.waitForNonExistence(timeout: 3))
        blank.press(forDuration: 0.2, thenDragTo: sky.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.71)))
        XCTAssertFalse(themes.exists)

        var previous: String?
        // The daylight cases below exercise their own selection with a real entry.
        for name in ["galaxy", "fragments", "nebula"] {
            blank.tap()
            wait(themes).tap()
            if let previous { XCTAssertTrue(wait(app.buttons["theme." + previous]).isSelected) }
            select(name, in: app)
            wait(sky)
            previous = name
        }
    }

    func testDaylightPressAndCalendarReturnToTheSameEntry() throws {
        let app = try launch()
        let all = app.descendants(matching: .any)
        let sky = wait(all["sky.surface"])
        sky.pinch(withScale: 2, velocity: 1.5)
        let field = wait(app.textViews["editor.text"].firstMatch)
        field.tap()
        field.typeText("7142")
        try checkPaper(field, light: false)
        wait(app.buttons["entry.finish"]).tap()
        let close = wait(app.buttons["reader.close"])
        close.tap()
        let day = wait(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).firstMatch)
        let date = String(day.identifier.dropFirst("sky.day.".count))
        let blank = sky.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.26))
        let end = sky.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.40))
        var previous: String?
        for name in ["mist", "glass", "whiteNebula", "cloudDream"] {
            blank.tap()
            wait(app.buttons["sky.theme"]).tap()
            if let previous { XCTAssertTrue(wait(app.buttons["theme." + previous]).isSelected) }
            select(name, in: app)
            previous = name == "mist" || name == "glass" ? "river" : name
            let mark = wait(app.buttons["sky.day." + date])
            blank.press(forDuration: 0.9)
            let start = mark.frame.midY
            blank.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.28)
            XCTAssertGreaterThan(mark.frame.midY, start + 22, name)
            XCTAssertFalse(close.exists)
            XCTAssertFalse(app.buttons["sky.theme"].exists)
            sky.pinch(withScale: 0.5, velocity: -1.5)
            wait(all["sky.month"])
            if name != "cloudDream" {
                sky.pinch(withScale: 0.5, velocity: -1.5)
                wait(all["sky.year"])
            }
            if name == "glass" || name == "cloudDream" {
                wait(app.buttons["sky.overview.back"]).tap()
            } else {
                wait(app.buttons["sky.period." + String(date.prefix(7))]).tap()
                wait(app.buttons["sky.locate." + date]).tap()
                XCTAssertEqual(wait(all["reader.date"]).label, "日记 " + date)
                wait(close).tap()
                wait(app.buttons["sky.locate." + date])
                wait(app.buttons["sky.overview.back"]).tap()
            }
            wait(mark)
            XCTAssertFalse(app.buttons["sky.overview.back"].exists)
        }
    }

    func testBottomDrawersReturnDismissAndFocusSearch() throws {
        let app = try launch()
        let sky = wait(app.descendants(matching: .any)["sky.surface"])
        let blank = sky.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.47))
        blank.tap()
        wait(app.buttons["sky.theme"]).tap()
        let gear = wait(app.buttons["theme.settings"])
        let initial = gear.frame.midY
        let galaxy = wait(app.buttons["theme.galaxy"])
        let selected = wait(app.buttons["theme.nebula"])
        XCTAssertTrue(selected.isSelected)
        let position = selected.frame
        galaxy.tap()
        XCTAssertTrue(galaxy.wait(for: \.isSelected, toEqual: true, timeout: 3))
        XCTAssertEqual(galaxy.frame.midX, position.midX, accuracy: 1)
        XCTAssertEqual(galaxy.frame.midY, position.midY, accuracy: 1)
        XCTAssertEqual(wait(app.staticTexts["theme.name"]).label, "银汉无声")
        gear.tap()
        wait(app.descendants(matching: .any).matching(identifier: "settings.fingerGlow").firstMatch)
        XCTAssertTrue(galaxy.waitForNonExistence(timeout: 2))
        // Pop the shortest form back to the full list. Its last row must be laid out again.
        let export = wait(app.buttons["settings.export"])
        let bottom = export.frame.maxY
        export.tap()
        wait(app.navigationBars["导出日记"].buttons.firstMatch).tap()
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(export.frame.maxY, bottom, accuracy: 4)
        wait(app.buttons["settings.back"]).tap()
        XCTAssertEqual(wait(gear).frame.midY, initial, accuracy: 4)
        XCTAssertTrue(wait(galaxy).isSelected)
        XCTAssertTrue(app.buttons["settings.back"].waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.buttons["settings.fonts"].exists)

        let backdrop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
        backdrop.press(forDuration: 0.08, thenDragTo: backdrop.withOffset(CGVector(dx: 0, dy: 135)))
        XCTAssertTrue(gear.waitForNonExistence(timeout: 4))
        wait(sky)
        blank.tap()
        wait(app.buttons["sky.search"]).tap()
        let field = wait(app.searchFields.firstMatch)
        let keyboard = app.keyboards.firstMatch
        // With a hardware keyboard XCTest can expose a full software keyboard
        // below the screen. The drawer then rests against the window itself.
        let window = app.frame
        let visible = keyboard.exists ? keyboard.frame.intersection(window) : .null
        let gap = (visible.isEmpty ? window.maxY : visible.minY) - field.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, -3)
        XCTAssertLessThan(gap, 90)
        // Direct typing exercises autofocus. The separate diary test opens a real hit.
        field.typeText("741902")
        let notice = wait(app.staticTexts["没有找到"])
        XCTAssertGreaterThan(notice.frame.minY, field.frame.maxY)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 3))
        field.typeText("58")
        XCTAssertGreaterThan(wait(notice).frame.minY, field.frame.maxY)
        wait(app.buttons["search.close"]).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        wait(sky)
    }

    func testThumbCanTapBesideTheLightSeekAndScrollWithoutOpening() throws {
        let app = try launch()
        let sky = wait(app.descendants(matching: .any)["sky.surface"])
        sky.pinch(withScale: 2, velocity: 1.5)
        let field = wait(app.textViews["editor.text"].firstMatch)
        field.tap()
        field.typeText("1967")
        wait(app.buttons["entry.finish"]).tap()
        let close = app.buttons["reader.close"]
        wait(close).tap()
        let day = wait(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).firstMatch)
        let center = day.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let inward: CGFloat = day.frame.midX < sky.frame.midX ? 1 : -1
        center.withOffset(CGVector(dx: inward * sky.frame.width * 0.174, dy: 0)).tap()
        wait(close).tap()
        wait(day)
        let above = center.withOffset(CGVector(dx: 0, dy: -125))
        above.press(forDuration: 2.55)
        XCTAssertFalse(close.exists)
        XCTAssertFalse(app.buttons["sky.theme"].exists)
        above.press(forDuration: 0.32, thenDragTo: center, withVelocity: .slow, thenHoldForDuration: 0.28)
        wait(close).tap()
        wait(day)
        let away = center.withOffset(CGVector(dx: inward * 140, dy: -12))
        center.press(forDuration: 0.28, thenDragTo: away, withVelocity: .slow, thenHoldForDuration: 0.18)
        XCTAssertFalse(close.exists)
        XCTAssertFalse(app.buttons["sky.theme"].exists)
        center.press(forDuration: 0.04, thenDragTo: above, withVelocity: .fast, thenHoldForDuration: 0)
        wait(sky)
        XCTAssertFalse(close.exists)
        XCTAssertFalse(app.buttons["sky.theme"].exists)
    }

    func testMonthDayOpensExactEntryAndReturnsToTheSameCalendar() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let entries = ["2026-07-01": "蝉鸣", "2026-05-30": "小雨", "2026-05-21": "我沿河走到桥边，听了一会儿雨。",
                       "2026-05-18": "石阶", "2026-05-11": "落花", "2026-05-04": "风过桥头"]
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString, "-DiaryFirst"]
        app.launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        app.launch()
        wait(app.buttons["theme.confirm"]).tap()
        let all = app.descendants(matching: .any)
        let sky = wait(all["sky.surface"])
        sky.pinch(withScale: 0.5, velocity: -1.5)
        wait(all["sky.month"])
        sky.pinch(withScale: 0.5, velocity: -1.5)
        wait(all["sky.year"])
        wait(app.buttons["sky.period.2026-05"]).tap()
        wait(all["sky.month"])
        XCTAssertFalse(all["reader.date"].exists)
        for date in ["2026-05-21", "2026-05-04"] {
            let target = wait(app.buttons["sky.locate." + date])
            let original = target.frame
            XCTAssertTrue(target.label.hasPrefix("阅读"))
            target.tap()
            XCTAssertEqual(wait(all["reader.date"]).label, "日记 " + date)
            let text = wait(all.matching(identifier: "reader.text").firstMatch)
            let value = entries[date]!
            XCTAssertTrue(text.label.contains(value) || (text.value as? String)?.contains(value) == true)
            XCTAssertFalse(all["sky.month"].exists)
            XCTAssertFalse(all["editor.text"].exists)
            let close = wait(app.buttons["reader.close"])
            XCTAssertEqual(close.label, "返回月览")
            if date == "2026-05-21" {
                text.swipeLeft()
                XCTAssertTrue(all["reader.date"].wait(for: \.label, toEqual: "日记 2026-05-18", timeout: 4))
            }
            close.tap()
            wait(all["sky.month"])
            XCTAssertEqual(wait(target).frame.midX, original.midX, accuracy: 1)
            XCTAssertEqual(target.frame.midY, original.midY, accuracy: 1)
        }
        wait(app.buttons["sky.overview.back"]).tap()
        wait(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).firstMatch)
        XCTAssertFalse(all["reader.date"].exists)
        #else
        throw XCTSkip("仅在模拟器独立测试库运行。")
        #endif
    }

    func testPinchFromHomeWritesAndOverviewReturnsToReading() throws {
        let app = try launch(firstVisit: true)
        wait(app.buttons["theme.confirm"]).tap()
        let all = app.descendants(matching: .any)
        let sky = wait(all["sky.surface"])
        // Leave the launch window before opening the selector. A first
        // entry has no earlier day to bookmark when returning from paper.
        let blank = sky.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.24))
        blank.press(forDuration: 0.04, thenDragTo: sky.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.79)),
                    withVelocity: .fast, thenHoldForDuration: 0.3)
        blank.tap()
        wait(app.buttons["sky.theme"]).tap()
        wait(app.buttons["theme.river"]).tap()
        wait(app.buttons["theme.whiteNebula"]).tap()
        wait(app.buttons["theme.close"])
        let selected = try luminance(app)
        func checkCloud(_ reference: [UInt8], _ home: [UInt8], line: UInt = #line) {
            // Omit the title, status bar and fan of theme cards.
            let rows = (12 * 4)..<(12 * 16)
            let error = rows.reduce(0) { $0 + abs(Int(reference[$1]) - Int(home[$1])) }
            XCTAssertLessThan(error, 9 * rows.count, "天光初霁取景跳变", line: line)
        }
        app.buttons["theme.close"].tap()
        let before = try luminance(wait(sky))
        checkCloud(selected, before)
        sky.pinch(withScale: 2, velocity: 1.5)
        let editor = wait(app.textViews["editor.text"].firstMatch)
        editor.tap()
        editor.typeText("230422")
        try checkPaper(editor, light: true)
        wait(app.buttons["entry.finish"]).tap()
        wait(app.buttons["reader.close"]).tap()

        let day = wait(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sky.day.'")).firstMatch)
        checkCloud(before, try luminance(sky))
        let date = String(day.identifier.dropFirst("sky.day.".count))
        let period = String(date.prefix(7))
        wait(sky).pinch(withScale: 0.5, velocity: -1.5)
        wait(all["sky.month"])
        wait(app.buttons["sky.locate." + date])
        sky.pinch(withScale: 0.5, velocity: -1.5)
        wait(all["sky.year"])
        wait(app.buttons["sky.period." + period]).tap()
        wait(all["sky.month"])
        sky.pinch(withScale: 2.8, velocity: 2)
        wait(day)
        XCTAssertFalse(app.buttons["entry.finish"].exists)
        day.tap()
        wait(all["reader.date"])
        XCTAssertFalse(all["sky.month"].exists)
        XCTAssertFalse(all["sky.year"].exists)
        XCTAssertFalse(app.buttons["sky.overview.back"].exists)
    }
}
