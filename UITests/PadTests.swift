import UIKit
import XCTest

@MainActor
final class PadTests: XCTestCase {
    private let app = XCUIApplication()

    private func requireDedicatedPad() throws {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        let dedicated = env["SIMULATOR_DEVICE_NAME"]?.hasPrefix("DiaryIntegration-") == true
        let pad = env["SIMULATOR_MODEL_IDENTIFIER"]?.hasPrefix("iPad") == true
        try XCTSkipUnless(dedicated && pad, "仅在专用 iPad 模拟器旋转屏幕。")
        #else
        throw XCTSkip("仅在专用 iPad 模拟器旋转屏幕。")
        #endif
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func see(_ id: String, line: UInt = #line) -> XCUIElement {
        let item = element(id)
        XCTAssertTrue(item.exists || item.waitForExistence(timeout: 8), id, line: line)
        return item
    }

    private func checkText(_ expected: String, line: UInt = #line) {
        let text = see("reader.text", line: line)
        XCTAssertTrue(text.value as? String == expected || text.label == expected, text.debugDescription, line: line)
        XCTAssertEqual(app.textViews.matching(identifier: "reader.text").count, 1, line: line)
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFirstLightEntryPreservesTheSameClouds() throws {
        try requireDedicatedPad()
        continueAfterFailure = false
        let device = XCUIDevice.shared, original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString, "-DiaryFirst"]
        app.launch()
        // Sample between the title and the fan. Avoid the controls, the
        // window corners and the part of the sky seen through the lens.
        let columns = 96, rows = 24
        func light() throws -> [UInt8] {
            let image = try XCTUnwrap(app.screenshot().image.cgImage)
            let width = CGFloat(image.width), height = CGFloat(image.height)
            let area = CGRect(x: width * 0.14, y: height * 0.15, width: width * 0.72, height: height * 0.10)
            let strip = try XCTUnwrap(image.cropping(to: area))
            var pixels = [UInt8](repeating: 0, count: columns * rows)
            try pixels.withUnsafeMutableBytes { data in
                let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: columns, height: rows,
                    bitsPerComponent: 8, bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
                context.interpolationQuality = .high
                context.draw(strip, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            }
            return pixels
        }
        let entry = see("theme.confirm")
        XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(see("theme.whiteNebula").isSelected)
        let before = try light()
        entry.tap()
        XCTAssertTrue(see("sky.surface").wait(for: \.isHittable, toEqual: true, timeout: 8))
        let after = try light()
        // The live sky drifts down at about 12 points/s on the 11-inch
        // iPad. Match that small vertical motion, never a change of crop.
        let count = columns * (rows - 5)
        let differences = (0...5).map { offset in
            zip(before.prefix(count), after.dropFirst(columns * offset)).reduce(0) {
                $0 + abs(Int($1.0) - Int($1.1))
            }
        }
        let range = Int(try XCTUnwrap(after.max())) - Int(try XCTUnwrap(after.min()))
        XCTAssertGreaterThan(range, 24)
        XCTAssertLessThan(Double(try XCTUnwrap(differences.min())) / Double(count), 5)
    }

    func testReferenceAndWritingAcrossRotation() throws {
        try requireDedicatedPad()
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        addTeardownBlock { @MainActor [app] in
            app.terminate()
            XCUIDevice.shared.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .landscapeLeft
        app.launchArguments = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString, "-followSystemTheme", "NO", "-theme", "whiteNebula"]
        app.launch()

        // A newly opened iPadOS 26 window can be only 680 points wide even
        // in landscape. Resize this test window without changing device settings.
        let sky = see("sky.surface")
        // The renderer is mounted behind the launch artwork while preparing
        // the first usable frame. A pinch sent through the cover is ignored.
        XCTAssertTrue(sky.wait(for: \.isHittable, toEqual: true, timeout: 8))
        if sky.frame.width < 854 {
            let corner = sky.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -9, dy: -9))
            corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 320, dy: 0)),
                         withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertGreaterThanOrEqual(sky.frame.width, 854)

        // Use an editable second day. A seal would mask an accidental write.
        sky.pinch(withScale: 2.2, velocity: 2.5)
        let date = see("entry.date")
        let main = String(date.label.suffix(10))
        date.tap()
        see("entry.change").tap()
        let other = String(see("entry.date").label.suffix(10))
        XCTAssertNotEqual(main, other)
        see("editor.text").typeText("121314")
        snapshot("Pad-Editor")
        see("entry.finish").tap()
        XCTAssertEqual(see("reader.date").label, "日记 " + other)
        see("reader.pin").tap()
        let pin = see("reference.release")
        XCTAssertTrue(pin.label.hasSuffix(other))
        XCTAssertTrue(pin.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        see("sky.surface").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.41)).tap()
        let random = see("sky.random")
        let quill = see("sky.compose")
        XCTAssertGreaterThan(quill.frame.midX, random.frame.midX)
        snapshot("Pad-Menu")
        quill.tap()
        let field = see("editor.text")
        XCTAssertEqual(see("entry.date").label, "书写日期 " + main)
        XCTAssertEqual(see("reference.date").label, "参照 " + other)
        XCTAssertFalse(element("reference.flip").exists)
        XCTAssertLessThan(see("reader.text").frame.maxX, field.frame.minX)
        field.tap()
        field.typeText("31410")
        device.press(.home)
        // A window parked off the edge can still be reported as foreground
        // while the system's Home Screen is visible.
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 1) || app.state == .runningBackgroundSuspended
                      || home.icons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 3))
        app.activate()
        XCTAssertEqual(see("editor.text").value as? String, "31410")
        checkText("121314")
        snapshot("Pad-Spread")
        // Select the whole number by touch. On the simulator a synthesized
        // Shift-Left can move the caret without extending the selection.
        field.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 18, dy: 15)).doubleTap()

        device.orientation = .portrait
        let flip = see("reference.flip")
        XCTAssertTrue(flip.label.hasSuffix(other))
        let finish = see("entry.finish").frame
        let priorFinish = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: finish.midX - app.frame.minX, dy: finish.midY - app.frame.minY))
        var exposed = ["reference.date", "reference.release", "reader.text", "reader.stamp"].filter { element($0).exists }
        flip.tap()
        XCTAssertTrue(flip.wait(for: \.label, toEqual: "换看 " + main, timeout: 4))
        exposed += ["editor.text", "entry.date", "entry.finish", "entry.stamp", "editor.add", "editor.keyboard"]
            .filter { element($0).exists }
        // The hidden save button must not finish the other page through the paper.
        priorFinish.tap()
        checkText("121314")
        snapshot("Pad-Reference")
        XCTAssertTrue(flip.label.hasSuffix(main))
        flip.tap()
        // A fresh tap would hide a lost selection or a missing first responder.
        see("editor.text").typeText("314159")
        XCTAssertEqual(field.value as? String, "314159")
        device.orientation = .landscapeLeft
        XCTAssertEqual(see("reference.date").label, "参照 " + other)
        see("entry.finish").tap()
        XCTAssertEqual(see("reader.date").label, "日记 " + main)
        XCTAssertEqual(app.textViews.matching(identifier: "reader.text").count, 2)
        see("reference.release").tap()
        XCTAssertTrue(element("reference.date").waitForNonExistence(timeout: 4))
        checkText("314159")

        app.terminate()
        app.launch()
        XCTAssertTrue(see("sky.surface").wait(for: \.isHittable, toEqual: true, timeout: 8))
        see("sky.day." + main).tap()
        XCTAssertEqual(see("reader.date").label, "日记 " + main)
        checkText("314159")
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.53))
        let dx = (main > other ? -0.35 : 0.35) * app.frame.width
        middle.press(forDuration: 0.08, thenDragTo: middle.withOffset(CGVector(dx: dx, dy: 0)))
        XCTAssertTrue(see("reader.date").wait(for: \.label, toEqual: "日记 " + other, timeout: 5))
        checkText("121314")
        XCTAssertTrue(see("entry.edit").wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(exposed, [], "隐藏页仍可在无障碍树中读到")
    }
}
