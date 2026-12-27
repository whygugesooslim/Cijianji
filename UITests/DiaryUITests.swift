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

    func testMoveConflictKeepsBothDaysAndCanOpenTheOtherVersion() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let entries = Dictionary(uniqueKeysWithValues: [0, -1].map { offset -> (String, String) in
            let date = calendar.date(byAdding: .day, value: offset, to: now)!
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
            return (key, offset == 0 ? "今日添的字" : "昨日原文")
        })
        app.launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        launch(arguments: ["-DiarySharedDraft", "-DiaryShortcut", "diary.write"])
        let first = String(see("entry.date").label.suffix(10))
        let other = try XCTUnwrap(entries.keys.first { $0 != first })
        for (button, target) in [("取消", first), ("查看另一版", other)] {
            see("entry.stamp").tap()
            see("stamp.move").tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 6))
            alert.buttons[button].tap()
            XCTAssertTrue(see("entry.date").wait(for: \.label, toEqual: "书写日期 " + target, timeout: 5))
            let text = try XCTUnwrap(entries[target])
            let field = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
        }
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

    func testMissingImageFromSearchCanReadCaptionAndRetry() {
        app.launchEnvironment["DiaryTestEntries"] = #"{"2024-04-12":"桥边散步"}"#
        app.launchEnvironment["DiaryTestMedia"] = #"{"2024-04-12":"photo"}"#
        launch(arguments: ["-DiaryShortcut", "diary.search"])
        let photos = app.buttons["照片"]
        XCTAssertTrue(photos.wait(for: \.isHittable, toEqual: true, timeout: 6))
        photos.tap()
        see("search.2024-04-12").tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertTrue(alert.buttons["继续阅读"].exists)
        snapshot("缺图保留原页")
        alert.buttons["只读文字"].tap()
        XCTAssertEqual(see("reader.date").label, "日记 2024-04-12")
        let text = see("reader.text")
        func checkCaption() {
            let value = text.label + (text.value as? String ?? "")
            XCTAssertTrue(value.contains("桥边散步") && value.contains("〔照片〕"))
        }
        checkCaption()
        XCTAssertFalse(element("entry.edit").exists)
        see("reader.retry").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        checkCaption()
    }

    func testWaveformDragSeeksButOnlyPaperDragTurnsThePage() throws {
        app.launchEnvironment["DiaryTestEntries"] = #"{"2024-04-12":"桥边散步","2024-04-14":"桥下的雨声"}"#
        app.launchEnvironment["DiaryTestMedia"] = #"{"2024-04-14":"audio"}"#
        launch(arguments: ["-DiaryShortcut", "diary.search", "-followSystemTheme", "NO", "-theme", "nebula"])
        // Accessibility can list the moving drawer below the screen at launch.
        let recordings = app.buttons["录音"]
        XCTAssertTrue(recordings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        recordings.tap()
        XCTAssertTrue(recordings.wait(for: \.isSelected, toEqual: true, timeout: 3))
        see("search.2024-04-14").tap()
        let wave = see("audio.seek")
        let start = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        let end = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
        let zero = try XCTUnwrap(wave.value as? String)
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertEqual(see("reader.date").label, "日记 2024-04-14")
        XCTAssertNotEqual(wave.value as? String, zero)
        let paper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.75))
        paper.press(forDuration: 0.08, thenDragTo: paper.withOffset(CGVector(dx: -220, dy: 0)))
        XCTAssertTrue(see("reader.date").wait(for: \.label, toEqual: "日记 2024-04-12", timeout: 4))
        XCTAssertFalse(wave.exists)
    }

    func testReaderDatesFollowTheDragAcrossAnEmptyDay() throws {
        let long = """
        沿着河岸一直走到桥下。水涨了，台阶还露出最上面两级。往常摆在这儿的那张棋桌，今天挪到了槐树底下。

        一只湿漉漉的小狗从坡上跑下来，站在台阶边冲水里叫。等了半天才看清，原来是有个网球卡在两块石头之间。

        旁边收摊的大叔拿竹竿一拨，它一下就蹿了过去。球叼回来，搁在大叔脚边，又很耐心地坐下等他扔。

        我刚好走到旁边，它看了看我，又把球往我这边推了一点。只好接过来，学着大叔的样子沿着坡道滚出去。

        玩到第三回，桥上传来一声口哨。小狗叼着球，一步三级台阶，连头都没回。

        回来的路上，我绕到街角那家小店买了两个烧饼。纸袋烫手，换了好几次手才走到家。

        洗完手，发现袖子上留了两个小泥点。隔着窗子往外看，路灯已经亮了。

        晚上翻到去年这时候拍的照片，才发现槐树底下那张棋桌也在，桌脚还是拿半块红砖垫着的。
        """
        let entries = ["2024-04-12": long,
                       "2024-04-14": "走到桥上，才想起今天忘了带相机。\n\n在那儿多站了一会儿。水面上有一小块晚霞，跟着末班船一直漂到对岸。",
                       "2024-04-15": "过桥时，听见有人在练小提琴。昨天没拉顺的那一句，今天一口气拉完了。"]
        app.launchEnvironment["DiaryTestEntries"] = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        launch(arguments: ["-DiaryShortcut", "diary.search", "-followSystemTheme", "NO", "-theme", "whiteNebula"])
        see("search.field").typeText("桥")
        see("search.2024-04-14").tap()
        let date = see("reader.date")
        func check(_ number: Int, line: UInt = #line) {
            XCTAssertTrue(date.wait(for: \.label, toEqual: "日记 2024-04-\(number)", timeout: 4), line: line)
        }
        func drag(_ fraction: CGFloat, hold: TimeInterval = 0) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: fraction < 0 ? 0.80 : 0.20, dy: 0.52))
            start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: fraction * app.frame.width, dy: 0)),
                        withVelocity: XCUIGestureVelocity(rawValue: 310), thenHoldForDuration: hold)
        }
        check(14)
        drag(0.47, hold: 0.24)
        check(15)
        drag(0.45) // latest entry, no wrap
        check(15)
        drag(-0.54)
        check(14)
        drag(-0.44, hold: 0.26)
        check(12)
        let body = see("reader.text")
        let y = body.frame.minY
        app.swipeUp()
        let scrolled = body.frame.minY
        XCTAssertLessThan(scrolled, y - 30)
        drag(0.19, hold: 0.26)
        check(12)
        XCTAssertEqual(body.frame.minY, scrolled, accuracy: 2)
        drag(0.49)
        check(14)
        see("reader.close").tap()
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
