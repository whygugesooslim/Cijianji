import SwiftUI
import XCTest
@testable import DiaryMac

@MainActor
final class SkyInputTests: XCTestCase {
    // Let AppKit route commands to a hidden window without taking keyboard focus.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private final class Pinch: NSEvent {
        var amount: CGFloat = -0.5
        var center = NSPoint.zero
        override var phase: NSEvent.Phase { .ended }
        override var magnification: CGFloat { amount }
        override var locationInWindow: NSPoint { center }
    }

    func testEmptyPinchAndRefreshDuringPreview() async throws {
        let day = try XCTUnwrap(Day("2026-12-31")), next = try XCTUnwrap(Day("2027-01-01"))
        var level = SkyLevel.home
        var preview: Day?
        var ready = false
        func scene(_ days: [Day]) -> DesktopSky {
            DesktopSky(days: days, focus: nil, theme: .nebula, level: Binding(get: { level }, set: { level = $0 }),
                       onRead: { _ in }, onPreview: { preview = $0 }, onPin: { _ in },
                       onCompose: {}, onBlank: {}, onReady: { ready = true })
        }

        let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 490),
                               styleMask: .borderless, backing: .buffered, defer: false)
        let view = DesktopSkyView(scene([]))
        window.contentView = view
        defer { view.stop(); window.contentView = nil }
        view.apply(scene([]), enabled: true, motion: false)
        let limit = ContinuousClock.now + .seconds(3)
        while !ready && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        let field = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.first { $0.contents != nil })
        let size = field.bounds.size, opacity = field.opacity
        view.magnify(with: Pinch())
        XCTAssertEqual(field.bounds.size, size)
        XCTAssertEqual(field.opacity, opacity)
        XCTAssertEqual(level, .home)

        func space(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: 49))
        }
        let down = try space(.keyDown), up = try space(.keyUp)
        view.apply(scene([day]), enabled: true, motion: false)
        view.keyDown(with: down)
        XCTAssertEqual(preview, day)
        view.apply(scene([next, day]), enabled: true, motion: false)
        view.keyUp(with: up)
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertNil(preview)

        // The queued cancellation must belong only to the press being replaced.
        view.keyDown(with: down)
        view.apply(scene([next]), enabled: true, motion: false)
        view.keyUp(with: up)
        view.keyDown(with: down)
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(preview, next)
        view.keyUp(with: up)
        XCTAssertNil(preview)
    }

    func testExpandChosenMonthAndDayBeforeReading() async throws {
        let december = try (12...26).reversed().map { try XCTUnwrap(Day("2026-12-\($0)")) }
        let day = try XCTUnwrap(Day("2026-11-24"))
        let days = december + [try XCTUnwrap(Day("2026-11-25")), day]
        var level = SkyLevel.year
        var read: Day?, preview: Day?
        var scene = DesktopSky(days: days, focus: nil, theme: .nebula,
                               level: Binding(get: { level }, set: { level = $0 }),
                               onRead: { read = $0 }, onPreview: { preview = $0 },
                               onPin: { _ in }, onCompose: {}, onBlank: {})
        let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 490),
                               styleMask: .borderless, backing: .buffered, defer: false)
        let view = DesktopSkyView(scene)
        window.contentView = view
        defer { view.stop(); window.contentView = nil }
        view.apply(scene, enabled: true, motion: false)

        func item(_ label: String) -> NSAccessibilityElement? {
            view.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }
                .first { $0.accessibilityLabel() == label }
        }
        func expand(_ label: String) throws {
            let rect = try XCTUnwrap(item(label)).accessibilityFrame()
            let pinch = Pinch()
            pinch.amount = 1.2
            pinch.center = window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
            view.magnify(with: pinch)
        }
        func key(_ code: UInt16, _ text: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
        }
        let enter = try key(36, "\r"), space = try key(49, " ")
        let limit = ContinuousClock.now + .seconds(5)
        while item("2026年11月") == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        try expand("2026年11月")
        XCTAssertEqual(level, .month)
        try expand("2026年11月24日")
        XCTAssertEqual(level, .home)
        // The date is well outside the initial strip. Do not open a page
        // until the nearby lights themselves are available for selection.
        view.keyDown(with: enter)
        view.keyDown(with: space)
        XCTAssertNil(read)
        XCTAssertNil(preview)
        while item("2026年11月24日") == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        view.keyDown(with: enter)
        XCTAssertEqual(read, day)
        read = nil
        let light = try XCTUnwrap(item("2026年11月24日"))
        XCTAssertTrue(light.isAccessibilityEnabled())
        XCTAssertTrue(light.accessibilityPerformPress())
        await Task.yield()
        XCTAssertEqual(read, day)
        // Repainting a different theme must preserve the distant day, even
        // when the intermediate theme uses variable spacing between entries.
        for theme in [SkyTheme.whiteNebula, .cloudDream, .whiteNebula] {
            read = nil
            scene.theme = theme
            scene.cloudHours = theme == .cloudDream ? [day: 5, december[0]: 23] : nil
            view.apply(scene, enabled: true, motion: false)
            let end = ContinuousClock.now + .seconds(5)
            while item("2026年11月24日") == nil && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(5))
            }
            _ = try XCTUnwrap(item("2026年11月24日"))
            view.keyDown(with: enter)
            XCTAssertEqual(read, day)
        }
    }
}
