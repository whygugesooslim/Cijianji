@preconcurrency import AVFoundation
import DiaryDomain
import UIKit
import XCTest
@testable import Diary

final class SkyTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    private func timeline(_ offsets: [Int]) throws -> SkyTimeline {
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12)))
        return SkyTimeline(offsets.compactMap { calendar.date(byAdding: .day, value: -$0, to: end) }, calendar: calendar)
    }

    func testOffCenterCaptureAndForgivingRelease() {
        let spot = SkySpot(index: 4, center: CGPoint(x: 120, y: 305), radius: 64)
        var finger = SkyContact(at: CGPoint(x: 46, y: 305), time: 1, scroll: 0)
        finger.resolve([spot])
        XCTAssertEqual(finger.target, 4)
        finger.move(to: CGPoint(x: 36, y: 305), time: 1.06, home: true)
        finger.resolve([spot])
        XCTAssertEqual(finger.release, .read(4))
        finger.move(to: CGPoint(x: 12, y: 305), time: 1.36, home: true)
        finger.resolve([spot])
        XCTAssertEqual(finger.release, .none)
        XCTAssertNil(finger.target)
    }

    func testSeekKeepsWorldStillAndRequiresClearChangeOfTarget() {
        let spots = [SkySpot(index: 1, center: CGPoint(x: 140, y: 270), radius: 60),
                     SkySpot(index: 2, center: CGPoint(x: 140, y: 390), radius: 60)]
        var finger = SkyContact(at: CGPoint(x: 140, y: 160), time: 1, scroll: 3)
        finger.resolve(spots)
        XCTAssertEqual(finger.release, .menu)
        for (y, t, index) in [(174, 1.23, nil), (251, 1.49, 1), (334, 1.88, 1), (342, 1.96, 2)] {
            finger.move(to: CGPoint(x: 140, y: y), time: t, home: true)
            finger.resolve(spots)
            XCTAssertEqual(finger.target, index)
            XCTAssertEqual(finger.offset, 0)
        }
        XCTAssertEqual(finger.release, .read(2))
        finger.move(to: CGPoint(x: 140, y: 372), time: 1.99, home: true)
        finger.resolve(spots)
        XCTAssertEqual(finger.mode, .pan)
        XCTAssertEqual(finger.release, .none)
    }

    func testFastSwipeAndLongEmptyPressStayOnSky() {
        let spot = SkySpot(index: 1, center: CGPoint(x: 90, y: 290), radius: 46)
        for origin in [CGPoint(x: 90, y: 240), CGPoint(x: 200, y: 290)] {
            var swipe = SkyContact(at: origin, time: 10, scroll: 0)
            swipe.resolve([spot])
            swipe.move(to: spot.center, time: 10.08, home: true)
            swipe.resolve([spot])
            XCTAssertNil(swipe.target)
            XCTAssertEqual(swipe.release, .none)
        }
        var empty = SkyContact(at: .zero, time: 3, scroll: 0)
        empty.move(to: .zero, time: 3.34, home: true)
        XCTAssertEqual(empty.release, .none)
        empty.move(to: .zero, time: 3.56, home: true)
        empty.resolve([spot])
        XCTAssertEqual(empty.release, .none)
    }

    func testDustLandsOnceAndNeverStartsWhileDragging() {
        var hold = SkyContact(at: CGPoint(x: 46, y: 310), time: 0, scroll: 0)
        hold.move(to: CGPoint(x: 49, y: 313), time: 0.18, home: true)
        XCTAssertEqual(hold.dustPhase(after: 0.2), 0)
        XCTAssertEqual(hold.dustPhase(after: 1.06), 0.5, accuracy: 0.001)
        for time in [1.9, 4.5, 10.2] { XCTAssertEqual(hold.dustPhase(after: time), 1) }
        for elapsed in [0.05, 0.28] {
            var drag = hold
            drag.move(to: CGPoint(x: 46, y: 335), time: elapsed, home: true)
            XCTAssertEqual(drag.mode, elapsed < 0.1 ? .pan : .seek)
            XCTAssertEqual(drag.dustPhase(after: 0.7), 0)
            drag.move(to: drag.origin, time: 0.55, home: true)
            XCTAssertEqual(drag.dustPhase(after: 0.9), 0)
        }
        hold.move(to: CGPoint(x: 55, y: 310), time: 0.25, home: true)
        XCTAssertEqual(hold.dustPhase(after: 1.9), 1)
        XCTAssertEqual(hold.innerLight(after: 4), 1)
        hold.move(to: CGPoint(x: 59, y: 310), time: 4.1, home: true)
        XCTAssertEqual(hold.dustPhase(after: 4.1), 0)
        XCTAssertEqual(hold.innerLight(after: 4.1), 0)
    }

    func testBlankShardHoldSurvivesLiftJitterUntilIntentionalMovement() {
        var hold = SkyContact(at: .zero, time: 10, scroll: 0, holdsEmptySpace: true)
        hold.move(to: CGPoint(x: 9, y: 5), time: 12, home: true)
        let shard = SkySpot(index: 1, center: CGPoint(x: 56, y: 10), radius: 44)
        hold.resolve([shard])
        XCTAssertEqual(hold.release, .none)
        XCTAssertEqual(hold.dustPhase(after: 2), 1)
        hold.move(to: CGPoint(x: 18, y: 5), time: 12.13, home: true)
        hold.resolve([shard])
        XCTAssertEqual(hold.dustPhase(after: 2.13), 0)
        XCTAssertEqual(hold.release, .read(1))
    }

    func testStationaryLiftPreservesMomentumUntilDriftTakesOver() throws {
        let book = try timeline([0, 2])
        var scroll = SkyScroll()
        scroll.move(to: 0.02, in: book, sample: 0.05)
        scroll.move(to: 0.02, in: book)
        XCTAssertFalse(scroll.advance(0.05, theme: .whiteNebula, in: book))
        XCTAssertEqual(scroll.position, 0.02734, accuracy: 1e-9)
        XCTAssertTrue(scroll.advance(0.05, theme: .whiteNebula, in: book))
        XCTAssertFalse(scroll.fast)
        scroll.stop()
        scroll.move(to: book.last + 2, in: book)
        XCTAssertEqual(scroll.position, book.last + 1.04)
        XCTAssertFalse(scroll.advance(0.05, theme: .whiteNebula, in: book))
        XCTAssertLessThan(scroll.position, book.last + 1.04)
    }

    func testThermalBudgetPrefersTouchOverDrift() {
        for limited in [false, true] {
            XCTAssertEqual(SkyFrame.rate(peak: 120, constrained: limited, interacting: false, zoom: false), limited ? 15 : 30)
            XCTAssertEqual(SkyFrame.rate(peak: 120, constrained: limited, interacting: true, zoom: false), 60)
            XCTAssertEqual(SkyFrame.rate(peak: 120, constrained: limited, interacting: true, zoom: true), limited ? 60 : 120)
            XCTAssertEqual(SkyFrame.rate(peak: 60, constrained: limited, interacting: false, zoom: true), 60)
        }
    }

    @MainActor func testHomeNeverPrintsDatesAndKeepsSpokenName() throws {
        let book = try timeline([0])
        let controls = SkyControls()
        controls.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        for level: SkyLevel in [.home, .month, .year, .home] {
            var frame = SkyFrame(size: controls.bounds.size, time: 1, timeline: book, scroll: 0,
                                 level: level, zoom: level.zoom, focus: 0, touched: 0, swipe: 0)
            frame.finger = CGPoint(x: 236, y: 477)
            frame.reveal = 1
            let spots = [frame.spot(0, theme: .nebula).spot]
            controls.update(frame, spots: spots)
            let labels = controls.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden && $0.alpha > 0 }
            XCTAssertEqual(labels.compactMap(\.text), level == .home ? [] : level == .month ? ["2026", "十二月"] : ["2026"])
            if level != .home {
                XCTAssertEqual(labels.first?.accessibilityCustomActions?.map(\.name),
                               [level == .month ? "查看年览" : "回到月览"])
            }
            let (id, spoken) = switch level {
            case .home: ("sky.day.2026-12-31", "阅读" + book.entries[0].spoken)
            case .month: ("sky.locate.2026-12-31", "阅读" + book.entries[0].spoken)
            case .year: ("sky.period.2026-12", "查看12月")
            }
            let action = controls.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
                .first { $0.accessibilityIdentifier == id }
            XCTAssertEqual(action?.accessibilityLabel, spoken)
            // Close a panel over the exact same day and viewport, without
            // relying on a pinch or a new date to rebuild the accessible sky.
            controls.setActionsVisible(false)
            controls.update(frame, spots: spots)
            XCTAssertEqual(controls.accessibilityElements?.count, 0)
            controls.setActionsVisible(true)
            controls.update(frame, spots: spots)
            let restored = controls.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
                .filter { $0.accessibilityIdentifier == id }
            XCTAssertEqual(restored?.map(\.accessibilityLabel), [spoken])
        }
    }

    @MainActor func testOverviewLettersShareTargetsAndDissolveOnPinch() throws {
        let book = try timeline(Array(0..<365))
        var characters = Array(SkyTimeline.monthMarks.joined().utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(JournalFace.kai.font(20), &characters, &glyphs, glyphs.count))
        for theme in SkyTheme.allCases {
            try autoreleasepool {
                let art = try XCTUnwrap(SkyArt(theme: theme, at: -book.last))
                XCTAssertEqual(art.marks.count, 43)
                try checkCalendar(art, book)
            }
        }
    }

    @MainActor private func checkCalendar(_ art: SkyArt, _ book: SkyTimeline) throws {
        let renderer = SkyRenderer(art: art)
        let ink = try XCTUnwrap(renderer.layer.sublayers?.flatMap { $0.sublayers ?? [] }
            .first { $0.name == "sky.calendar" })
        func letters() -> [CALayer] { ink.sublayers?.filter { !$0.isHidden } ?? [] }
        for size in [CGSize(width: 375, height: 667), CGSize(width: 402, height: 874)] {
            for level: SkyLevel in [.year, .month] {
                var frame = SkyFrame(size: size, time: 1, timeline: book, scroll: 0,
                                     level: level, zoom: level.zoom, focus: 0, swipe: 0)
                let spots = renderer.draw(frame)
                let stamps = letters()
                XCTAssertEqual(stamps.count, level == .year ? 12 : 31)
                XCTAssertEqual(stamps.count, spots.count)
                for spot in spots {
                    let entry = book.entries[spot.index]
                    let expected = level == .year ? SkyTimeline.monthMarks[entry.month - 1] : String(entry.day)
                    let stamp = try XCTUnwrap(stamps.first { $0.name == expected })
                    XCTAssertEqual(stamp.position, spot.center)
                    XCTAssertGreaterThan(stamp.opacity, 0.7)
                    XCTAssertNotNil(stamp.contents)
                    XCTAssertFalse(stamps.contains { $0 !== stamp && $0.frame.intersects(stamp.frame) })
                }
                let selected = try XCTUnwrap(stamps.first)
                let resting = selected.opacity
                let position = selected.position
                frame.touched = spots.first?.index
                _ = renderer.draw(frame)
                XCTAssertGreaterThan(selected.opacity, resting)
                XCTAssertEqual(selected.position, position)
            }
            for z: CGFloat in [1.105, 1.4, 2, 1.4, 1.105, 0.5, 0.25] {
                let transition = SkyFrame(size: size, time: 2, timeline: book, scroll: 0,
                                          level: .month, zoom: z, focus: 0, swipe: 0)
                _ = renderer.draw(transition)
                if z >= 1.4 || z == 0.5 { XCTAssertTrue(letters().isEmpty) }
                else {
                    XCTAssertFalse(letters().isEmpty)
                    XCTAssertTrue(letters().allSatisfy { $0.opacity > 0 && $0.opacity < 0.8 })
                }
            }
            XCTAssertEqual(ink.sublayers?.count, 31)
        }
    }

    @MainActor func testFirstVisitGuideGivesWayToTheSkyAndOnlyReplaysOnEmptyMenu() {
        let sky = SkyControls()
        sky.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        sky.layoutIfNeeded()
        let center = CGPoint(x: sky.bounds.midX, y: sky.bounds.height * 0.55)
        sky.guide(visit: 1, elapsed: 2, motion: true, empty: true)
        XCTAssertTrue(sky.guiding)
        XCTAssertNil(sky.hitTest(center, with: nil))
        let count = sky.layer.sublayers?.count
        for t in [3.36, 5.2, 9.6, 17.2] {
            sky.guide(visit: 1, elapsed: t, motion: true, empty: true)
            XCTAssertFalse(sky.guiding)
        }
        for visit in [0, 2, 3] {
            sky.guide(visit: visit, elapsed: 2, motion: true, empty: true)
            XCTAssertFalse(sky.guiding)
        }
        sky.setMenu(true, motion: false)
        // Learned users must never see a replay, including after an empty draft.
        sky.guide(visit: 0, elapsed: 2, motion: true, empty: true)
        XCTAssertFalse(sky.guiding)
        sky.guide(visit: 3, elapsed: 2, motion: true, empty: false)
        XCTAssertFalse(sky.guiding)
        sky.guide(visit: 3, elapsed: 2, motion: true, empty: true)
        XCTAssertTrue(sky.guiding)
        XCTAssertNil(sky.hitTest(center, with: nil))
        sky.guide(visit: 3, elapsed: 8, motion: true, empty: true)
        XCTAssertFalse(sky.guiding)
        XCTAssertEqual(sky.layer.sublayers?.count, count)
    }

    @MainActor func testReducedMotionGuideHoldsTheCompleteDrawing() throws {
        var guide = SkyGestureGuide(daylight: false)
        func snapshot(_ time: CGFloat, motion: Bool) throws -> Data {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            guide.show(at: .zero, elapsed: time, motion: motion, empty: true)
            CATransaction.commit()
            let bounds = guide.layer.bounds
            let image = UIGraphicsImageRenderer(size: bounds.size).image { context in
                context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
                guide.layer.render(in: context.cgContext)
            }
            return try XCTUnwrap(image.pngData())
        }
        let complete = try snapshot(2, motion: true)
        XCTAssertNotEqual(try snapshot(0.45, motion: true), complete)
        XCTAssertNotEqual(try snapshot(1.65, motion: true), complete)
        XCTAssertTrue(try snapshot(0, motion: false) == complete)
        XCTAssertTrue(try snapshot(5, motion: false) == complete)
        guide = SkyGestureGuide(daylight: true)
        let light = try snapshot(2, motion: true)
        XCTAssertNotEqual(light, complete)
        XCTAssertEqual(try snapshot(0, motion: false), light)
    }

    @MainActor func testFloatingControlsKeepTheirHitAreasWithoutCoveringTheGaps() throws {
        let sky = SkyControls()
        var presses: [Bool] = []
        sky.onThemePress = { presses.append($0) }
        for width: CGFloat in [320, 402, 440] {
            presses.removeAll()
            sky.frame = CGRect(x: 0, y: 0, width: width, height: 852)
            sky.setMenu(true, motion: false)
            sky.layoutIfNeeded()
            let frame = SkyFrame(size: sky.bounds.size, time: 0, timeline: SkyTimeline([]),
                                 scroll: 0, level: .home, zoom: 2, focus: nil, touched: nil, swipe: 0)
            sky.update(frame, spots: [])
            let keys = try XCTUnwrap(sky.accessibilityElements?.compactMap { $0 as? UIButton })
            XCTAssertEqual(keys.map { $0.accessibilityIdentifier }, ["sky.theme", "sky.search", "sky.random"])
            for button in keys {
                let area = button.convert(button.bounds, to: sky)
                XCTAssertGreaterThanOrEqual(area.width, 68)
                XCTAssertGreaterThanOrEqual(area.height, 56)
                XCTAssertTrue(sky.hitTest(CGPoint(x: area.midX - 27, y: area.midY + 22), with: nil) === button)
            }
            let first = try XCTUnwrap(keys.first)
            keys.dropFirst().forEach { $0.sendActions(for: .touchDown) }
            XCTAssertTrue(presses.isEmpty)
            first.sendActions(for: .touchDown)
            first.sendActions(for: .touchUpOutside)
            first.sendActions(for: .touchDown)
            first.sendActions(for: .touchCancel)
            XCTAssertEqual(presses, [true, false, true, false])
            let center = first.convert(CGPoint(x: first.bounds.midX, y: first.bounds.midY), to: sky)
            XCTAssertNil(sky.hitTest(CGPoint(x: (center.x + sky.bounds.midX) / 2, y: center.y), with: nil))
            var opened = false
            sky.onRevisit = { opened = true }
            sky.update(frame, spots: [])
            let hint = try XCTUnwrap(sky.accessibilityElements?.compactMap { $0 as? UIButton }.first)
            XCTAssertEqual(hint.accessibilityIdentifier, "sky.revisit")
            XCTAssertGreaterThanOrEqual(hint.bounds.height, 44)
            XCTAssertLessThanOrEqual(hint.frame.maxY, first.convert(first.bounds, to: sky).minY)
            XCTAssertTrue(sky.hitTest(center, with: nil) === first)
            XCTAssertTrue(sky.hitTest(hint.center, with: nil) === hint)
            hint.sendActions(for: .touchUpInside)
            XCTAssertTrue(opened)
            sky.onRevisit = nil
            XCTAssertNil(sky.hitTest(hint.center, with: nil))
            sky.setMenu(false, motion: false)
            XCTAssertNil(sky.hitTest(center, with: nil))
        }
    }

    @MainActor func testDaylightShelfLeavesTheSkyVisibleBetweenItsIcons() throws {
        let controls = SkyControls()
        controls.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        controls.setMenu(true, motion: false)
        controls.layoutIfNeeded()
        let shelf = try XCTUnwrap(controls.subviews.compactMap { $0 as? SkyShelf }.first)
        func marks() throws -> [Data] {
            try shelf.buttons.map { button in
                let view = try XCTUnwrap(button.subviews.compactMap { $0 as? UIImageView }.first { $0.image != nil })
                return try XCTUnwrap(view.image?.cgImage?.dataProvider?.data) as Data
            }
        }
        let night = try marks()
        for theme in [SkyTheme.nebula, .cloudDream, .whiteNebula, .glass, .mist, .galaxy, .fragments] {
            controls.setTheme(theme)
            for (mark, original) in zip(try marks(), night) {
                XCTAssertEqual(mark != original, theme.isDaylight, theme.title)
            }
            let area = CGRect(x: 0, y: 0, width: 402, height: 160)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: area.size, format: format).image { view in
                view.cgContext.translateBy(x: area.midX - shelf.bounds.midX, y: area.midY - shelf.bounds.midY)
                shelf.layer.render(in: view.cgContext)
            }
            let rgba = try XCTUnwrap(image.cgImage.flatMap(Daylight.decode))
            let raw = try XCTUnwrap(rgba.data?.assumingMemoryBound(to: UInt8.self))
            func alpha(_ x: Int, _ y: Int) -> Int { Int(raw[(y * rgba.width + x) * 4 + 3]) }
            if theme.isDaylight {
                // Sample the gap and the area just above each icon where both shades used to overlap.
                XCTAssertEqual(alpha(160, 80), 0)
                for x in [119, 201, 283] {
                    XCTAssertEqual(alpha(x, 54), 0)
                    let opaque = (66...94).flatMap { row in (x-14...x+14).map { alpha($0, row) } }
                    XCTAssertTrue(opaque.contains { $0 > 200 })
                }
            } else {
                XCTAssertGreaterThan(alpha(160, 80), 80)
            }
        }
    }

    func testOnlySpreadFromHomeWrites() {
        for level in [SkyLevel.year, .month, .home] {
            XCTAssertEqual(level.release(at: level.magnify(1.08)), .level(level))
            XCTAssertEqual(level.release(at: level.magnify(9), cancelled: true), .level(level))
        }
        XCTAssertEqual(SkyLevel.home.release(at: SkyLevel.home.magnify(0.5)), .level(.month))
        XCTAssertEqual(SkyLevel.home.release(at: SkyLevel.home.magnify(0.21)), .level(.year))
        XCTAssertEqual(SkyLevel.month.release(at: SkyLevel.month.magnify(0.5)), .level(.year))
        XCTAssertEqual(SkyLevel.year.release(at: SkyLevel.year.magnify(12)), .level(.home))
        XCTAssertEqual(SkyLevel.month.release(at: SkyLevel.month.magnify(12)), .level(.home))
        XCTAssertEqual(SkyLevel.home.release(at: SkyLevel.home.magnify(1.55)), .write)
    }

    func testTakingOverAnUnfinishedZoomIsContinuousAndCannotStartWriting() {
        var zoom = SkyZoom()
        zoom.begin()
        zoom.change(0.64)
        XCTAssertEqual(zoom.release(cancelled: false), .level(.month))
        zoom.settle(.month, motion: true, velocity: -0.95)
        XCTAssertFalse(zoom.advance(0.08))
        let displayed = zoom.value
        XCTAssertTrue((1...1.45).contains(displayed))
        zoom.begin()
        zoom.change(1)
        XCTAssertEqual(zoom.value, displayed, accuracy: 0.00001)
        XCTAssertFalse(zoom.advance(0.60))
        zoom.change(0.91)
        XCTAssertFalse(zoom.advance(1 / 120))
        XCTAssertLessThan(zoom.value, displayed)
        XCTAssertGreaterThanOrEqual(zoom.value, SkyLevel.month.magnify(0.91, from: displayed))
        zoom.change(1)
        XCTAssertEqual(zoom.value, displayed, accuracy: 0.00001)
        zoom.change(6)
        XCTAssertEqual(zoom.release(cancelled: false), .level(.home))
        zoom.settle(.home, motion: true)
        XCTAssertEqual(zoom.value, zoom.level.zoom)
        XCTAssertFalse(zoom.moving)
        zoom.change(0.45)
        XCTAssertNil(zoom.release(cancelled: false))
        XCTAssertEqual(zoom.value, 2)
        zoom.begin()
        zoom.change(1.7)
        XCTAssertEqual(zoom.release(cancelled: false), .write)
    }

    func testContinuingInTheSameDirectionCannotReverseAnUnfinishedLanding() {
        for (start, stop) in [(SkyLevel.home, SkyLevel.month), (.month, .year), (.year, .month), (.month, .home)] {
            var zoom = SkyZoom()
            zoom.settle(start, motion: false)
            zoom.settle(stop, motion: true)
            _ = zoom.advance(0.13)
            zoom.begin()
            zoom.change(stop.zoom > start.zoom ? 1.08 : 0.92)
            XCTAssertEqual(zoom.release(cancelled: false), .level(stop))
        }
    }

    func testSparsePinchSamplesMoveBetweenUpdatesWithoutChangingIntent() {
        var zoom = SkyZoom()
        zoom.begin()
        zoom.change(0.87)
        let start = zoom.value
        _ = zoom.advance(0.1)
        zoom.change(0.81)
        let requested = SkyLevel.home.magnify(0.81)
        XCTAssertEqual(zoom.value, start)
        for _ in 0..<6 {
            let prior = zoom.value
            _ = zoom.advance(1 / 120)
            XCTAssertLessThan(zoom.value, prior)
            XCTAssertGreaterThan(zoom.value, requested)
        }
        let last = zoom.value
        zoom.change(0.8)
        _ = zoom.advance(1 / 120)
        XCTAssertLessThan(zoom.value, last)
        XCTAssertGreaterThan(zoom.value, SkyLevel.home.magnify(0.8))
        XCTAssertEqual(zoom.release(cancelled: false), .level(.month))
        zoom.settle(.month, motion: false)
        zoom.begin()
        _ = zoom.advance(0.1)
        zoom.change(1.08, motion: false)
        XCTAssertEqual(zoom.value, SkyLevel.month.magnify(1.08))
    }

    func testZoomDeceleratesAndSettlesExactlyAtBothFrameRates() {
        for fps: CGFloat in [60, 120] {
            for speed: CGFloat in [-16, -1.8, 0, 2.7, 30] {
                var zoom = SkyZoom()
                for stop in [SkyLevel.month, .year, .month, .home] {
                    zoom.settle(stop, motion: true, velocity: speed)
                    var arrived = 0
                    var lastStep: CGFloat = 0
                    for _ in 0..<Int(fps) {
                        let old = zoom.value
                        if zoom.advance(1 / fps) {
                            arrived += 1
                            lastStep = abs(old - zoom.value)
                        }
                        XCTAssertLessThanOrEqual(abs(stop.zoom - zoom.value), abs(stop.zoom - old))
                    }
                    XCTAssertEqual(arrived, 1)
                    XCTAssertLessThan(lastStep, 0.005)
                    XCTAssertEqual(zoom.value, stop.zoom)
                    XCTAssertFalse(zoom.moving)
                }
                zoom.begin()
                zoom.change(0.36)
                XCTAssertEqual(zoom.release(cancelled: true), .level(.home))
                zoom.settle(.home, motion: false)
                XCTAssertEqual(zoom.value, 2)
                XCTAssertFalse(zoom.moving)
            }
        }
    }

    func testCalendarAndHomeShareOnePathThroughAFullMonth() throws {
        let book = try timeline(Array(0..<75))
        let size = CGSize(width: 393, height: 852)
        for theme in SkyTheme.allCases {
            for i in [0, 16, 30] {
                let start = SkyTimeline.dayPoint(month: 12, index: 30 - i, total: 31)
                var last = CGPoint(x: start.x * size.width, y: start.y * size.height)
                for n in 0...120 {
                    let f = SkyFrame(size: size, time: 13, timeline: book, scroll: book.entries[i].distance,
                                     level: .month, zoom: 1 + CGFloat(n) / 120, focus: i, touched: nil, swipe: 0)
                    let point = f.dayCenter(i, theme: theme)
                    XCTAssertEqual(point, f.dayCenter(i, theme: theme, slot: 30 - i))
                    XCTAssertLessThan(hypot(point.x - last.x, point.y - last.y), 6)
                    if n == 120 { XCTAssertEqual(point, f.spot(i, theme: theme).spot.center) }
                    last = point
                }
            }
        }

        var writing = SkyFrame(size: size, time: 4, timeline: book, scroll: 0,
                               level: .home, zoom: 2.7, focus: 0, touched: nil, swipe: 0)
        writing.pivot = CGPoint(x: 0.2, y: 0.8)
        let pivot = writing.point(0.2, 0.8)
        XCTAssertEqual(pivot.x, 0.2 * size.width, accuracy: 0.001)
        XCTAssertEqual(pivot.y, 0.8 * size.height, accuracy: 0.001)
        XCTAssertGreaterThan(writing.scale, 1.30)
        XCTAssertLessThan(writing.scale, 1.43)
    }

    func testDistantLandingCanFinishWhenAPanOutrunsTheNewWindow() throws {
        let timeline = SkyTimeline([])
        let old = try XCTUnwrap(SkyTexture(width: 120, height: 413, span: 100, firstRow: -103) { _ in })
        for motion in [true, false] {
            var arrival: (time: CGFloat, origin: CGFloat)?
            func frame(_ time: CGFloat, scroll: CGFloat, arrived: Bool) -> SkyFrame {
                var frame = SkyFrame(size: CGSize(width: 402, height: 874), time: time,
                                     timeline: timeline, scroll: scroll, level: .home,
                                     zoom: 2, focus: nil, touched: nil, swipe: 0)
                frame.motion = motion
                frame.calendarField = arrived ? old : nil
                return frame
            }
            var waiting = frame(1, scroll: 40, arrived: false)
            XCTAssertFalse(waiting.approachHome(from: 0, bounded: 0.385, arrival: &arrival))
            XCTAssertEqual(waiting.zoom, 1)
            XCTAssertEqual(arrival?.origin, 0)
            var previous: CGFloat = 1
            for tick in 1...16 {
                var visible = frame(1 + CGFloat(tick) / 60, scroll: 40.45, arrived: true)
                XCTAssertTrue(visible.approachHome(from: 40.45, bounded: 40.385, arrival: &arrival))
                XCTAssertEqual(visible.scroll, 40.385, accuracy: 0.0001)
                XCTAssertGreaterThanOrEqual(visible.zoom, previous)
                previous = visible.zoom
                if !motion { XCTAssertNil(arrival) }
                if arrival == nil { break }
            }
            XCTAssertNil(arrival)
            XCTAssertEqual(previous, 2)
            var next = frame(2, scroll: 40.45, arrived: false)
            XCTAssertTrue(next.approachHome(from: 40.45, bounded: 40.45, arrival: &arrival))
            XCTAssertEqual(next.zoom, 2)
        }
    }

    func testZoomCoversAllEdgesWhileWaitingForMoreRows() throws {
        let timeline = SkyTimeline([])
        let field = try XCTUnwrap(SkyTexture(width: 120, height: 413, span: 100, firstRow: -103) { _ in })
        for size in [CGSize(width: 320, height: 568), CGSize(width: 402, height: 874), CGSize(width: 440, height: 956)] {
            for n in 0...60 {
                var frame = SkyFrame(size: size, time: 0, timeline: timeline, scroll: 0,
                                     level: .home, zoom: CGFloat(n) / 20, focus: nil, touched: nil, swipe: 0)
                for point in [CGPoint.zero, CGPoint(x: 1, y: 1), CGPoint(x: 0.27, y: 0.82)] {
                    frame.pivot = point
                    for phase: CGFloat in [-1200, -0.385, -0.0001, 0, 0.385, 0.6, 345.9] {
                        let origin = frame.fieldOrigin(field, at: phase)
                        XCTAssertLessThanOrEqual(origin.x, 0)
                        XCTAssertLessThanOrEqual(origin.y, 0)
                        XCTAssertGreaterThanOrEqual(origin.x + size.width * frame.scale * SkyArt.coverage, size.width)
                        XCTAssertGreaterThanOrEqual(origin.y + size.height * frame.scale * field.length, size.height)
                    }
                }
            }
        }
    }

    func testWideSkyKeepsSelectedDatesVisibleAndCornersPainted() throws {
        let days = try (1...31).reversed().map { try XCTUnwrap(Day(String(format: "2026-12-%02d", $0))) }
        for (width, height) in [(320, 1194), (740, 680), (800, 800), (834, 1194), (1366, 1024), (2100, 520)] {
            let size = CGSize(width: width, height: height)
            for theme in SkyTheme.allCases {
                var book = SkyTimeline(days: days, cloudHours: theme == .cloudDream ? [:] : nil, seed: 2, largeScreen: true)
                book.frameFirstLight(theme == .whiteNebula)
                for i in days.indices {
                    var frame = SkyFrame(size: size, time: 3, timeline: book, scroll: book.entries[i].distance,
                                         level: .home, zoom: 2, focus: i, swipe: 0, expanded: true)
                    frame.aim(for: theme)
                    let spot = try XCTUnwrap(frame.targets(for: theme).first { $0.index == i })
                    XCTAssertGreaterThanOrEqual(spot.radius, 44)
                    XCTAssertGreaterThanOrEqual(min(spot.center.x, size.width - spot.center.x), spot.radius,
                                                "\(theme) · 窄窗定位后保留整块触区")
                    let projection = frame.projection
                    XCTAssertGreaterThanOrEqual(projection.canvas.width, size.width)
                    XCTAssertGreaterThanOrEqual(projection.canvas.height, size.height)
                    let travel = projection.travel(-84)
                    XCTAssertLessThan(travel, 0)
                    let delta = projection.vector(x: 0, y: travel)
                    XCTAssertEqual(delta.x, 0)
                    XCTAssertEqual(delta.y, -84, accuracy: 1e-6)
                    if i > 0 {
                        let newer = frame.projected(i - 1, theme: theme).spot
                        XCTAssertLessThan(spot.center.y, newer.center.y, "\(theme) · 过去在上")
                    }
                    // Metal and Core Animation must address the same point of the strip
                    // even while a pinch scales the crop about a distant corner.
                    let basis = projection.inverse
                    for zoom: CGFloat in [0, 1.4, 1.94, 2, 3.2] {
                        frame.zoom = zoom
                        frame.pivot = .zero
                        frame.aim(for: theme)
                        let center = frame.worldPoint(0.5, 0.5)
                        for x: CGFloat in [0, 1] {
                            for y: CGFloat in [0, 1] {
                                let dx = (x - center.x / frame.width) / frame.scale
                                let dy = (y - center.y / frame.height) / frame.scale
                                let u = dx * CGFloat(basis.x) + dy * CGFloat(basis.y)
                                let v = dx * CGFloat(basis.z) + dy * CGFloat(basis.w)
                                XCTAssertLessThan(abs(u), SkyArt.coverage / 2)
                                XCTAssertLessThan(abs(v), 0.615)
                                let screen = frame.worldPoint(u + 0.5, v + 0.5)
                                XCTAssertEqual(screen.x, x * frame.width, accuracy: 0.001)
                                XCTAssertEqual(screen.y, y * frame.height, accuracy: 0.001)
                            }
                        }
                    }
                }
            }
        }
    }

    func testExpandedCalendarSeparatesEveryDayAcrossWindowShapes() {
        for (width, height) in [(320, 380), (375, 1194), (610, 610), (1366, 1024), (1750, 490)] {
            let size = CGSize(width: width, height: height)
            for count in [1, 12, 28, 31] {
                let grid = SkyCalendarGrid(count: count, size: size, header: 104)
                var placed: [CGPoint] = []
                for i in 0..<count {
                    let unit = grid.point(i, month: count == 12 ? 0 : 12)
                    let point = CGPoint(x: unit.x * size.width, y: unit.y * size.height)
                    XCTAssertGreaterThanOrEqual(point.y, 104 + 22)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 21, dy: 21).contains(point))
                    for other in placed {
                        XCTAssertGreaterThanOrEqual(hypot(point.x - other.x, point.y - other.y), 44)
                    }
                    placed.append(point)
                }
            }
        }
    }

    func testFirstLightColourAndGrainFollowDustDensity() {
        // Hold the illumination fixed. A clear area must stay smooth even
        // across different world rows. Each pigment gets richer as it gathers.
        func band(_ gold: UInt8, _ blue: UInt8) -> (colour: Double, grain: Double) {
            let count = 128 * 16
            let sample: [UInt8] = [gold, blue, 120, 255]
            var pixels = Array(repeating: sample, count: count).flatMap { $0 }
            sky_stellar_dust(&pixels, 128, 16, -9)
            var colour = 0.0, grain = 0.0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                colour += Double(pixels[i]) - Double(pixels[i + 2])
                if i > 0 { grain += abs(Double(pixels[i + 1]) - Double(pixels[i - 3])) }
            }
            return (colour / Double(count), grain / Double(count))
        }
        let clear = band(0, 0)
        XCTAssertEqual(clear.colour, 0)
        XCTAssertEqual(clear.grain, 0)
        for gold in [false, true] {
            let thin = gold ? band(32, 0) : band(0, 32)
            let thick = gold ? band(196, 0) : band(0, 196)
            let sign = gold ? 1.0 : -1.0
            XCTAssertGreaterThan(thin.colour * sign, 0)
            XCTAssertGreaterThan(thick.colour * sign, thin.colour * sign * 3)
            XCTAssertLessThan(thin.grain, 2)
            XCTAssertGreaterThan(thick.grain, 5)
        }
    }

    func testFirstLightFoldsWithoutABorderAndCanStopBetweenBatches() {
        let width: Int32 = 384
        let rows = [0, 1].map { phase in
            let bank = SkyDayRow(x: 0, y: Float(phase), scale: 1)
            return SkyLightRow(current: bank, previous: bank, transition: 1)
        }
        var pixels = [UInt8](repeating: 0, count: Int(width) * 8)
        let period = Float(DaylightMap.period * 13 / 6)
        XCTAssertEqual(sky_first_light(&pixels, width, 2, rows, period, { 1 }), 0)
        XCTAssertTrue(pixels.allSatisfy { $0 == 0 })
        XCTAssertEqual(sky_first_light(&pixels, width, 2, rows, period, nil), 1)
        let stride = Int(width) * 4
        XCTAssertEqual(Array(pixels.prefix(stride)), Array(pixels.suffix(stride)))
        XCTAssertGreaterThan(Set(pixels).count, 64)
        for x in 0..<Int(width) / 2 {
            let right = stride - (x + 1) * 4
            for c in 0..<3 {
                XCTAssertEqual(Int(pixels[x * 4 + c]), Int(pixels[right + c]), accuracy: 1)
            }
        }
    }

    @MainActor func testFirstLightKeepsItsHitAreaAndRepaintsTheSameSeam() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42, largeScreen: true))
        XCTAssertEqual(art.field.image.width, 2016)
        XCTAssertEqual(art.field.daylight?.cost, 0)
        // The star, including its outermost glow, must have exactly one
        // peak. A cluster of flecks around a pristine centre still fails.
        for star in art.chips {
            let data = try XCTUnwrap(star.dataProvider?.data)
            let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
            defer { withExtendedLifetime(data) {} }
            let mid = star.width / 2
            func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[y * star.bytesPerRow + x * 4 + 3] }
            XCTAssertEqual(alpha(mid, mid), 255)
            XCTAssertGreaterThan(alpha(mid + mid / 4, mid), alpha(mid + mid / 4, mid + mid / 4))
            for y in 1..<star.height - 1 {
                for x in 1..<star.width - 1 {
                    if alpha(x, y) > min(alpha(x + (x < mid ? 1 : -1), y), alpha(x, y + (y < mid ? 1 : -1))) {
                        return XCTFail("星芒外有独立亮点，位置为 (\(x), \(y))")
                    }
                }
            }
        }
        let days = try (17...31).reversed().map { try XCTUnwrap(Day("2026-12-\($0)")) }
        var book = SkyTimeline(days: days, seed: art.seed)
        let unframed = book
        book.frameFirstLight(true)
        XCTAssertEqual(book.fieldOrigin, 0)
        XCTAssertEqual(unframed.fieldOrigin, unframed.last)
        let renderer = SkyRenderer(art: art)
        var frame = SkyFrame(size: CGSize(width: 1194, height: 834), time: 0, timeline: book, scroll: 0,
                             level: .home, zoom: 2, focus: 0, swipe: 0, expanded: true)
        frame.motion = false
        renderer.locate(&frame)
        XCTAssertEqual(frame.camera.x, 0, accuracy: 1e-6)
        XCTAssertEqual(frame.camera.y, 0, accuracy: 1e-6)
        let idle = try XCTUnwrap(renderer.draw(frame).first)
        let light = try XCTUnwrap(renderer.layer.sublayers?.first {
            $0.position == idle.center && $0.sublayers?.contains { $0.name == "sky.starlight" } == true
        })
        let opacity = light.opacity
        XCTAssertLessThan(opacity, 0.6)
        var contact = SkyContact(at: CGPoint(x: idle.center.x + 42, y: idle.center.y), time: 0, scroll: 0)
        contact.resolve([idle])
        XCTAssertEqual(contact.release, .read(0))
        frame.finger = contact.point
        frame.touched = contact.target
        let lit = try XCTUnwrap(renderer.draw(frame).first)
        XCTAssertEqual(lit.center, idle.center)
        XCTAssertEqual(lit.radius, idle.radius)
        XCTAssertGreaterThan(light.opacity, opacity + 0.3)

        // A new civil year must not move the old light or its grain. A fresh
        // window still opens on the centre, even while its neighbour scrolls.
        let updated = [try XCTUnwrap(Day("2027-01-01"))] + days
        var longer = SkyTimeline(days: updated, seed: art.seed)
        let after = longer.entries[1].distance
        longer.frameFirstLight(true, keeping: book, from: 0, to: after)
        XCTAssertEqual(longer.fieldOrigin, after, accuracy: 1e-8)
        XCTAssertEqual(longer.suggested(1, theme: art.theme), book.suggested(0, theme: art.theme))
        let mark = longer.bookmark(1, at: after, time: 0)
        var fresh = SkyTimeline(days: updated, seed: art.seed)
        fresh.frameFirstLight(true)
        XCTAssertEqual(fresh.fieldOrigin, 0)
        fresh.restoreFirstLight(mark)
        XCTAssertEqual(fresh.fieldOrigin, longer.fieldOrigin, accuracy: 1e-8)
        var empty = SkyTimeline(days: [], seed: art.seed)
        empty.frameFirstLight(true)
        var blank = SkyFrame(size: frame.size, time: 0, timeline: empty, scroll: 0,
                             level: .home, zoom: 2, focus: nil, swipe: 0, expanded: true)
        blank.aim(for: art.theme)
        XCTAssertEqual(blank.camera, frame.camera)
        XCTAssertEqual(blank.worldScroll, frame.worldScroll)
        fresh.frameFirstLight(true, keeping: empty, from: 0.18, to: 0)
        XCTAssertEqual(-fresh.fieldOrigin, 0.18, accuracy: 1e-8)

        let copied = try XCTUnwrap(SkyTexture.window(art.theme, seed: art.seed, at: 0.29,
                                                    replacing: art.field, progress: nil, largeScreen: true))
        let direct = try XCTUnwrap(SkyTexture.window(art.theme, seed: art.seed, at: 0.29,
                                                    replacing: nil, progress: nil, largeScreen: true))
        XCTAssertEqual(try XCTUnwrap(copied.image.dataProvider?.data) as Data,
                       try XCTUnwrap(direct.image.dataProvider?.data) as Data)
    }

    @MainActor func testFirstLightKeepsItsHitAreaAndReturnsToTheSameCloud() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42))
        let days = try (17...31).reversed().map { try XCTUnwrap(Day("2026-12-\($0)")) }
        var book = SkyTimeline(days: days, seed: art.seed)
        let initial: CGFloat = 0.26
        let before = book.visible(at: initial)
        book.frameFirstLight(true, centered: false, to: initial)
        XCTAssertEqual(book.fieldOrigin, initial, accuracy: 1e-8)
        XCTAssertEqual(book.baseline, SkyTimeline.horizon)
        XCTAssertEqual(book.visible(at: initial), before)
        let renderer = SkyRenderer(art: art)
        var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: 0, timeline: book, scroll: initial,
                             level: .home, zoom: 2, focus: 0, swipe: 0)
        frame.motion = false
        renderer.locate(&frame)
        XCTAssertEqual(frame.worldScroll, 0, accuracy: 1e-8)
        let idle = try XCTUnwrap(renderer.draw(frame).first)
        let light = try XCTUnwrap(renderer.layer.sublayers?.first {
            $0.position == idle.center && $0.sublayers?.contains { $0.name == "sky.starlight" } == true
        })
        let opacity = light.opacity
        XCTAssertTrue((0.65...0.85).contains(opacity))
        XCTAssertEqual(idle.radius, frame.width * 0.16, accuracy: 1e-8)
        var contact = SkyContact(at: CGPoint(x: idle.center.x + 72, y: idle.center.y), time: 0, scroll: initial)
        contact.resolve([idle])
        XCTAssertEqual(contact.release, .read(0))
        frame.finger = contact.point
        frame.touched = contact.target
        let lit = try XCTUnwrap(renderer.draw(frame).first)
        XCTAssertEqual(lit.center, idle.center)
        XCTAssertEqual(lit.radius, idle.radius)
        XCTAssertGreaterThan(light.opacity, opacity + 0.15)
        XCTAssertEqual(light.opacity, 1, accuracy: 0.001)

        let updated = [try XCTUnwrap(Day("2027-01-01"))] + days
        var longer = SkyTimeline(days: updated, seed: art.seed)
        let after = initial + longer.entries[1].distance
        longer.frameFirstLight(true, centered: false, keeping: book, from: initial, to: after)
        XCTAssertEqual(longer.fieldOrigin, after, accuracy: 1e-8)
        XCTAssertEqual(longer.suggested(1, theme: art.theme), book.suggested(0, theme: art.theme))
        let mark = longer.bookmark(1, at: after - 0.19, time: 0)
        var fresh = SkyTimeline(days: updated + [try XCTUnwrap(Day("2025-09-01"))], seed: art.seed)
        fresh.frameFirstLight(true, centered: false, to: initial)
        fresh.restoreFirstLight(mark)
        let restored = try XCTUnwrap(mark.position(in: fresh, days: fresh.entries.map(\.civil)))
        XCTAssertEqual(restored - fresh.fieldOrigin, -0.19, accuracy: 1e-8)
        let moved = updated.filter { $0 != mark.day }
        var missing = SkyTimeline(days: moved, seed: art.seed)
        missing.frameFirstLight(true, centered: false, to: initial)
        missing.restoreFirstLight(mark)
        XCTAssertEqual(missing.fieldOrigin, initial, accuracy: 1e-8)
        fresh.frameFirstLight(false)
        XCTAssertEqual(fresh.fieldOrigin, fresh.last)
    }

    func testReachabilityGapsAndEmptySkyAfterLastPage() throws {
        let empty = SkyTimeline([])
        XCTAssertTrue(empty.visible(at: 0).isEmpty)
        XCTAssertNil(empty.centered(at: 1))
        let sparse = try timeline([0, 1, 2, 2, 3099])
        XCTAssertEqual(sparse.entries.count, 4)
        let gap = sparse.last - sparse.entries[2].distance
        XCTAssertGreaterThan(gap, sparse.entries[1].distance)
        XCTAssertLessThan(gap, 0.34)
        let dense = try timeline(Array(0..<3660))
        for (i, entry) in dense.entries.enumerated() {
            XCTAssertEqual(dense.centered(at: entry.distance), i)
            let points = dense.visible(at: entry.distance)
            XCTAssertTrue(points.contains(i))
            XCTAssertLessThanOrEqual(points.count, 7)
        }
        XCTAssertTrue(dense.visible(at: dense.last + 0.8).isEmpty)
    }

    func testCalendarSkipsEmptyMonthsAndKeepsDayTargetsSeparate() throws {
        let book = try timeline([0, 1, 92, 800])
        XCTAssertEqual(book.adjacent(to: 0, level: .month, older: true), 2)
        XCTAssertEqual(book.adjacent(to: 0, level: .year, older: true), 3)
        XCTAssertEqual(book.adjacent(to: 3, level: .year, older: false), 0)
        XCTAssertNil(book.adjacent(to: 0, level: .year, older: false))
        for month in 0...12 {
            for total in 1...(month == 0 ? 9 : 31) {
                let points = (0..<total).map { SkyTimeline.dayPoint(month: month, index: $0, total: total) }
                checkSeparation(points)
            }
        }
        let autumn = try timeline([0, 31, 62, 92])
        let points = autumn.periods.map(autumn.monthPoint)
        XCTAssertEqual(points.count, 4)
        XCTAssertEqual(points.filter { $0.y < 0.5 }.count, 2)
        checkSeparation(points)

        func checkSeparation(_ points: [CGPoint]) {
            for (index, point) in points.enumerated() {
                XCTAssertTrue((0.08...0.92).contains(point.x) && (0.13...0.92).contains(point.y))
                for other in points.dropFirst(index + 1) {
                    XCTAssertGreaterThan(hypot((point.x - other.x) * 320, (point.y - other.y) * 568), 42)
                }
            }
        }
    }

    @MainActor func testWideDustLeavesClearSkyAndFadesOnInterruption() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42, largeScreen: true))
        let renderer = SkyRenderer(art: art)
        let dust = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
        var book = try timeline([0])
        book.frameFirstLight(true, centered: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func draw(_ time: CGFloat, _ phase: CGFloat, compact: Bool = false, reduced: Bool = false) {
            let size = compact ? CGSize(width: 834, height: 1194) : CGSize(width: 1120, height: 758)
            var frame = SkyFrame(size: size, time: time, timeline: book, scroll: 0,
                                 level: .home, zoom: 2, focus: 0, swipe: 0, expanded: true)
            frame.constrained = compact
            frame.motion = !reduced
            frame.finger = phase > 0 ? .zero : nil
            frame.dustPhase = phase
            frame.innerLight = phase > 0 ? 1 : 0
            autoreleasepool { _ = renderer.draw(frame) }
        }
        draw(0.25, 0.004)
        XCTAssertNil(dust.contents)
        draw(1, 0.46)
        let image = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertGreaterThan(image.width, 1600)
        let area = image.width * image.height
        XCTAssertLessThan(area, 2_570_000)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        var quarters = [Int](repeating: 0, count: 4)
        var lit = 0, glare = 0, tinted = false
        for i in 0..<area {
            let alpha = pixels[i * 4 + 3]
            if alpha > 0 { lit += 1 }
            if alpha >= 224 { glare += 1 }
            if alpha >= 80 {
                let x = i % image.width, y = i / image.width
                quarters[(y < image.height / 2 ? 0 : 2) + (x < image.width / 2 ? 0 : 1)] += 1
            }
            if pixels[i * 4] != alpha || pixels[i * 4 + 1] != alpha || pixels[i * 4 + 2] != alpha {
                tinted = true
            }
        }
        XCTAssertFalse(tinted)
        // A broad, translucent crest reaches all quarters without washing
        // out the clouds. The old single-file trails missed the lower bound.
        XCTAssertLessThan(lit, area * 2 / 5)
        XCTAssertLessThan(glare, area / 50)
        for count in quarters { XCTAssertGreaterThan(count, area / 2_000) }
        let crest = quarters.reduce(0, +)
        XCTAssertGreaterThan(crest, area / 30)
        XCTAssertLessThan(crest, area / 6)
        draw(1.4, 0.70)
        let fine = try XCTUnwrap(dust.contents as! CGImage?)
        let tail = try XCTUnwrap(fine.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(tail))
        var remaining = 0
        for i in 0..<area where bytes[i * 4 + 3] >= 80 { remaining += 1 }
        XCTAssertGreaterThan(remaining, 0)
        XCTAssertLessThan(remaining, crest / 2)
        draw(1.48, 0)
        XCTAssertEqual(dust.opacity, 0.5, accuracy: 0.01)
        XCTAssertNotNil(dust.contents)
        draw(1.57, 0)
        XCTAssertNil(dust.contents)
        XCTAssertNil(renderer.dustBuffers)
        draw(2.1, 0.47, compact: true)
        let portrait = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertGreaterThan(portrait.height, portrait.width)
        XCTAssertLessThan(portrait.width * portrait.height, 1_210_000)
        draw(2.2, 0.54, compact: true, reduced: true)
        XCTAssertNil(dust.contents)
        XCTAssertNil(renderer.dustBuffers)
    }

    @MainActor func testWhiteDustDependsOnCurrentPhaseNotFrameCount() throws {
        let book = try timeline([0])
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let dense = SkyRenderer(art: art), sparse = SkyRenderer(art: art)
        func draw(_ renderer: SkyRenderer, _ phase: CGFloat) {
            var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: phase * 1.64 + 0.24,
                                 timeline: book, scroll: 0, level: .home, zoom: 2, focus: 0, swipe: 0)
            frame.dustPhase = phase
            autoreleasepool { _ = renderer.draw(frame) }
        }
        func pixels(_ renderer: SkyRenderer) throws -> Data {
            let layer = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
            let image = try XCTUnwrap(layer.contents as! CGImage?)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        for step in 1...100 {
            let phase = CGFloat(step) / 100
            draw(dense, phase)
            if step == 99 {
                XCTAssertNil(dense.dustBuffers)
                XCTAssertNil(dense.layer.sublayers?.first { $0.zPosition > 0 }?.contents)
            }
            if [10, 30, 56, 72, 79].contains(step) {
                draw(sparse, phase)
                let actual = try pixels(dense)
                XCTAssertEqual(actual, try pixels(sparse), "相位 \(phase)")
                let peak = actual.withUnsafeBytes { (data: UnsafeRawBufferPointer) -> UInt8 in
                    stride(from: 3, to: data.count, by: 4).reduce(0) { max($0, data[$1]) }
                }
                XCTAssertGreaterThan(peak, 0, "相位 \(phase)")
                print("[BENCH] whiteDust phase=\(phase) alpha=\(peak)")
            }
        }
        XCTAssertNil(dense.dustBuffers)
    }

    func testSkippedDustFramesAreFullyTransparent() {
        let width: Int32 = 192, height: Int32 = 416, count: Int32 = 512
        var anchor = SkyDustAnchor(x: 88, y: 180, angle: 0.4, weight: 1, day: 0)
        var grains = Array(repeating: SkyGrain(), count: Int(count))
        sky_scatter_wisps(&grains, count, width, height, &anchor, 1, 7351)
        for weight: Float in [1, 0.09, 0] {
            anchor.weight = weight
            var skipped = 0
            for step in 1..<100 {
                let phase = Float(step) / 100
                guard sky_dust_can_light(&anchor, 1, grains, count, phase) == 0 else { continue }
                var pixels = Data(count: Int(width * height) * 4)
                pixels.withUnsafeMutableBytes { bytes in
                    for sunlit: Int32 in [0, 1] {
                        sky_paint_wisps(bytes.bindMemory(to: UInt8.self).baseAddress, width, height,
                                        &anchor, 1, grains, count, phase, 1, sunlit)
                    }
                }
                XCTAssertEqual(pixels, Data(count: pixels.count))
                skipped += 1
            }
            XCTAssertGreaterThan(skipped, 0)
            if weight == 0 { XCTAssertEqual(skipped, 99) }
        }
    }

    @MainActor func testPhoneDustLeavesClearSkyAndFadesOnInterruption() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42))
        let renderer = SkyRenderer(art: art)
        let dust = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
        var book = SkyTimeline(days: [try XCTUnwrap(Day("2026-12-31"))], seed: art.seed)
        book.frameFirstLight(true, centered: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func draw(_ time: CGFloat, _ phase: CGFloat, compact: Bool = false, reduced: Bool = false,
                  zoom: CGFloat = 2) {
            let size = compact ? CGSize(width: 375, height: 667) : CGSize(width: 393, height: 852)
            var frame = SkyFrame(size: size, time: time, timeline: book, scroll: 0,
                                 level: .home, zoom: zoom, focus: 0, swipe: 0)
            frame.constrained = compact
            frame.motion = !reduced
            frame.finger = phase > 0 ? .zero : nil
            frame.dustPhase = phase
            frame.innerLight = phase > 0 ? 1 : 0
            autoreleasepool { _ = renderer.draw(frame) }
        }
        draw(0.25, 0.004)
        XCTAssertNil(dust.contents)
        draw(1, 0.46)
        let image = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertEqual(image.width, 768)
        let area = image.width * image.height
        XCTAssertLessThanOrEqual(image.height, 1800)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        defer { withExtendedLifetime(data) {} }
        var quarters = [Int](repeating: 0, count: 4)
        var lit = 0, glare = 0, tinted = false
        for i in 0..<area {
            let alpha = pixels[i * 4 + 3]
            if alpha > 0 { lit += 1 }
            if alpha >= 224 { glare += 1 }
            if alpha >= 80 {
                let x = i % image.width, y = i / image.width
                quarters[(y < image.height / 2 ? 0 : 2) + (x < image.width / 2 ? 0 : 1)] += 1
            }
            if pixels[i * 4] != alpha || pixels[i * 4 + 1] != alpha || pixels[i * 4 + 2] != alpha {
                tinted = true
            }
        }
        XCTAssertFalse(tinted)
        // The translucent crest reaches all quarters even with one destination.
        // Keep at least three quarters of the phone portrait untouched.
        XCTAssertLessThan(lit, area / 4)
        XCTAssertLessThan(glare, area / 50)
        for count in quarters { XCTAssertGreaterThan(count, area / 2_000) }
        let crest = quarters.reduce(0, +)
        XCTAssertGreaterThan(crest, area / 30)
        XCTAssertLessThan(crest, area / 6)
        draw(1.4, 0.70)
        let fine = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertEqual(fine.width, image.width)
        XCTAssertEqual(fine.height, image.height)
        let tail = try XCTUnwrap(fine.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(tail))
        defer { withExtendedLifetime(tail) {} }
        var remaining = 0
        for i in 0..<(fine.width * fine.height) where bytes[i * 4 + 3] >= 80 { remaining += 1 }
        XCTAssertGreaterThan(remaining, 0)
        XCTAssertLessThan(remaining, crest / 2)
        draw(1.48, 0)
        XCTAssertEqual(dust.opacity, 0.5, accuracy: 0.01)
        XCTAssertNotNil(dust.contents)
        draw(1.57, 0)
        XCTAssertNil(dust.contents)
        XCTAssertNil(renderer.dustBuffers)
        // A pinch can supersede the press before its phase resets.
        draw(1.75, 0.38)
        draw(1.83, 0.38, zoom: 1.96)
        XCTAssertEqual(dust.opacity, 0.5, accuracy: 0.01)
        draw(1.92, 0.38, zoom: 1.87)
        XCTAssertNil(dust.contents)
        XCTAssertNil(renderer.dustBuffers)
        draw(2.1, 0.47, compact: true)
        let portrait = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertGreaterThan(portrait.height, portrait.width)
        XCTAssertEqual(portrait.width, 576)
        draw(2.2, 0.54, compact: true, reduced: true)
        XCTAssertNil(dust.contents)
        XCTAssertNil(renderer.dustBuffers)
    }

    @MainActor func testDustFollowsWrittenDaysOnlyAndReleasesItsSurface() throws {
        let book = try timeline([0])
        let art = try XCTUnwrap(SkyArt(theme: .fragments))
        let renderer = SkyRenderer(art: art)
        let dust = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
        let size = CGSize(width: 393, height: 852)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        func sample(_ t: CGFloat, phase: CGFloat, finger: CGPoint, scroll: CGFloat = 0,
                    drag: Bool = false, limited: Bool = false) -> SkyFrame {
            var frame = SkyFrame(size: size, time: t, timeline: book, scroll: scroll,
                                 level: .home, zoom: 2, focus: 0, swipe: 0)
            frame.finger = finger
            frame.dragging = drag
            frame.dustPhase = phase
            frame.constrained = limited
            frame.touched = frame.targets(for: .fragments).first { $0.distance(to: finger) < 80 }?.index
            _ = renderer.draw(frame)
            return frame
        }
        func spread(_ frame: SkyFrame, checkScreen: Bool = false) throws -> (radius: CGFloat, aspect: CGFloat) {
            let image = try XCTUnwrap(dust.contents as! CGImage?)
            let bytes = try XCTUnwrap(image.dataProvider?.data)
            defer { withExtendedLifetime(bytes) {} }
            let p = try XCTUnwrap(CFDataGetBytePtr(bytes))
            let spot = try XCTUnwrap(frame.targets(for: .fragments).first)
            let scale = frame.width / CGFloat(image.width)
            var sum: CGFloat = 0
            var weight: CGFloat = 0
            var mx: CGFloat = 0, my: CGFloat = 0, xx: CGFloat = 0, yy: CGFloat = 0
            var tiles = [Int](repeating: 0, count: 32)
            for y in stride(from: 0, to: image.height, by: 3) {
                for x in stride(from: 0, to: image.width, by: 3) {
                    let alpha = CGFloat(p[y * image.bytesPerRow + 4 * x + 3])
                    if alpha == 0 { continue }
                    if alpha > 24 { tiles[(y * 8 / image.height) * 4 + x * 4 / image.width] += 1 }
                    let point = CGPoint(x: CGFloat(x) * scale, y: CGFloat(y) * scale)
                    sum += alpha * spot.distance(to: point)
                    mx += alpha * point.x
                    my += alpha * point.y
                    xx += alpha * point.x * point.x
                    yy += alpha * point.y * point.y
                    weight += alpha
                }
            }
            XCTAssertGreaterThan(weight, 0)
            if checkScreen {
                // Wisps enter from all four edges but leave clear gaps between
                // streams. A uniform screen of particles would fill every tile.
                let top = tiles.prefix(4), bottom = tiles.suffix(4)
                let left = stride(from: 0, to: 32, by: 4).map { tiles[$0] }
                let right = stride(from: 3, to: 32, by: 4).map { tiles[$0] }
                for edge in [Array(top), Array(bottom), left, right] {
                    XCTAssertGreaterThan(edge.reduce(0, +), 6)
                }
                XCTAssertGreaterThan(tiles.filter { $0 == 0 }.count, 4)
            }
            let total = max(1, weight)
            let width = xx - mx * mx / total
            let height = yy - my * my / total
            return (sum / total, sqrt(max(0, height) / max(1, width)))
        }
        let emptySpace = CGPoint(x: 32, y: 714)
        _ = sample(1, phase: 0.5, finger: emptySpace, scroll: 1.3)
        XCTAssertNil(dust.contents)
        _ = sample(2, phase: 0.5, finger: emptySpace, drag: true)
        XCTAssertNil(dust.contents)
        let early = try spread(sample(3, phase: 0.19, finger: emptySpace), checkScreen: true)
        XCTAssertGreaterThan(early.radius, size.height * 0.23)
        // A scaled copy of the viewport shrinks in radius but keeps the same
        // height-to-width ratio. Test the shape before the final light hides it.
        let middle = try spread(sample(3.5, phase: 0.54, finger: emptySpace))
        XCTAssertLessThan(middle.aspect, early.aspect * 0.83)
        // Each arc has its own departure. The last streams converge during
        // the fade, with the same destination after a power-mode change.
        let late = try spread(sample(4, phase: 0.82, finger: emptySpace))
        XCTAssertLessThan(late.radius, middle.radius)
        XCTAssertLessThan(late.radius, early.radius * 0.56)
        let end = sample(4.5, phase: 0.90, finger: emptySpace)
        let reach = try XCTUnwrap(end.targets(for: .fragments).first).captureRadius
        XCTAssertLessThan(try spread(end).radius, reach)
        let limited = try spread(sample(5, phase: 0.90, finger: .zero, limited: true))
        XCTAssertLessThan(limited.radius, reach)
        _ = sample(6, phase: 1, finger: emptySpace)
        XCTAssertNil(dust.contents)
    }

    @MainActor func testDustLightsOnlyTheDaysThatReceivedIt() throws {
        let book = try timeline(Array(0..<8))
        let art = try XCTUnwrap(SkyArt(theme: .nebula, seed: 17, at: 0.15 - book.last))
        let renderer = SkyRenderer(art: art)
        let dust = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func lit(_ time: CGFloat, _ phase: CGFloat, scroll: CGFloat, drag: Bool = false,
                 motion: Bool = true) -> [CGPoint] {
            var frame = SkyFrame(size: CGSize(width: 402, height: 874), time: time, timeline: book,
                                 scroll: scroll, level: .home, zoom: 2, focus: 0, swipe: 0)
            frame.dustPhase = phase
            frame.dragging = drag
            frame.motion = motion
            let targets = renderer.draw(frame)
            return targets.compactMap { spot in
                let day = renderer.layer.sublayers?.first { $0.position == spot.center }
                guard let haze = day?.sublayers?.first(where: { $0.name == "sky.afterglow" }),
                      !haze.isHidden, haze.opacity > 0.1 else { return nil }
                return spot.center
            }
        }
        XCTAssertTrue(lit(0.5, 0.2, scroll: 0.13).isEmpty)
        let next = try XCTUnwrap(SkyArt(theme: .nebula, seed: art.seed, at: 0.33 - book.last, sharing: art))
        renderer.replaceWindow(next, fade: false)
        let received = lit(1.5, 0.76, scroll: 0.13)
        XCTAssertEqual(received.count, 4)
        XCTAssertEqual(lit(5, 1, scroll: 0.13), received)
        XCTAssertNil(dust.contents)
        // Another day drifts in after release. It wasn't part of the flight.
        XCTAssertEqual(lit(30, 1, scroll: 0.29).count, 4)
        XCTAssertTrue(lit(31, 0, scroll: 0.29, drag: true).isEmpty)
        XCTAssertTrue(lit(32, 0.8, scroll: 0.29, motion: false).isEmpty)
        XCTAssertNil(dust.contents)
    }

    @MainActor func testThemeCacheEvictsOldSkiesAndReleasesIdleArt() throws {
        SkyCache.trim(background: true)
        defer { SkyCache.trim(background: true) }
        weak var oldest: SkyArt?
        weak var current: SkyArt?
        try autoreleasepool {
            let first = try XCTUnwrap(SkyArt(theme: .nebula))
            oldest = first
            SkyCache.keep(first)
            SkyCache.keep(try XCTUnwrap(SkyArt(theme: .galaxy, sharing: first)))
            let last = try XCTUnwrap(SkyArt(theme: .fragments, sharing: first))
            XCTAssertTrue(first.marks["貳"] === last.marks["貳"])
            XCTAssertTrue(first.stars.first === last.stars.first)
            current = last
            SkyCache.keep(last)
            let kept = SkyTheme.allCases.compactMap { SkyCache.ready($0) }
            XCTAssertEqual(kept.count, 2)
            let shared = (last.stars + last.marks.values).reduce(0) { $0 + $1.bytesPerRow * $1.height }
            XCTAssertEqual(last.sharedCost, shared)
            XCTAssertLessThanOrEqual(kept.reduce(shared) { $0 + $1.themeCost }, 26 * 1024 * 1024)
            XCTAssertTrue(SkyCache.ready(.fragments) === last)
        }
        XCTAssertNil(oldest)
        XCTAssertNotNil(current)
        SkyCache.trim(background: false)
        XCTAssertNil(current)
        let stopped = Progress(totalUnitCount: 1)
        stopped.cancel()
        XCTAssertNil(SkyArt(theme: .nebula, progress: stopped))
    }

    @MainActor func testCivilTimelineMatchesCalendarAndReusesOnlyCurrentLayout() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let history = ["2000-03-01", "2000-02-28", "1900-03-01", "1900-02-28", "1600-03-01",
                       "1600-02-28", "1583-01-01", "1582-10-15", "1582-10-04", "1500-02-28"].compactMap(Day.init)
        let days = (0..<3650).map { Day(Sample.midday - Double($0) * 86_400, zone: .gmt) } + history
        let dates = days.map { $0.date(in: .gmt) }
        let cache = SkyLayout()
        for hours: [Day: Int]? in [nil, [:], [days[0]: 7, days[9]: 23]] {
            let reference = SkyTimeline(dates, calendar: calendar, cloudHours: hours)
            let start = ContinuousClock.now
            let first = cache.timeline(days, hours: hours)
            let built = ContinuousClock.now
            let again = cache.timeline(days, hours: hours)
            print("[BENCH] \(days.count) 天 云间朝暮=\(hours != nil) 构建=\(built - start) 返回=\(ContinuousClock.now - built)")
            XCTAssertTrue(first.entries.withUnsafeBufferPointer { a in
                again.entries.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
            })
            XCTAssertEqual(first.entries.map(\.civil), days)
            XCTAssertEqual(first.entries.map(\.date), dates)
            XCTAssertEqual(first.entries.map(\.opening), reference.entries.map(\.opening))
            XCTAssertEqual(first.entries.map(\.cloudTone), reference.entries.map(\.cloudTone))
            XCTAssertEqual(first.entries.map(\.distance), reference.entries.map(\.distance))
            XCTAssertEqual(first.byYear, reference.byYear)
            XCTAssertEqual(first.byMonth, reference.byMonth)
            XCTAssertEqual(first.focus(days[100]), 100)
        }
        let previous = cache.timeline(days, hours: nil)
        cache.clear()
        let next = cache.timeline(days, hours: nil)
        XCTAssertFalse(previous.entries.withUnsafeBufferPointer { a in
            next.entries.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        })
        let changed = cache.timeline(Array(days.dropFirst()), hours: nil)
        XCTAssertEqual(changed.entries.first?.civil, days[1])
    }

    @MainActor func testReturnReusesOnlyCurrentScreenAndPaintsNewDaysBeforeDisplay() async throws {
        let days = try timeline(Array(0..<18)).entries.map(\.civil)
        let layout = SkyLayout()
        let scroll: CGFloat = 0.64
        for theme in [SkyTheme.nebula, .glass] {
            let book = layout.timeline(days, hours: nil)
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: 17, at: scroll - book.last))
            func frame(_ offset: CGFloat) -> SkyFrame {
                SkyFrame(size: CGSize(width: 393, height: 852), time: 0, timeline: book, scroll: offset,
                         level: .home, zoom: 2, focus: 0, swipe: 0)
            }
            let original = SkyRenderer(art: art)
            let start = ContinuousClock.now
            let points = original.draw(frame(scroll))
            let cold = ContinuousClock.now - start
            XCTAssertGreaterThan(points.count, 1)
            layout.remember(original, days: days)
            let previous = layout.takeLights(for: art)
            XCTAssertTrue(layout.takeLights(for: art).isEmpty)
            let prepared = await SkyRenderer.opening(book, at: scroll, art: art, reusing: previous)
            let next = SkyRenderer(art: art, prepared: prepared)
            let warm = ContinuousClock.now
            let returned = next.draw(frame(scroll))
            print("[BENCH] \(theme) \(points.count) 点 首绘=\(cold) 复用=\(ContinuousClock.now - warm)")
            XCTAssertEqual(returned.map(\.center), points.map(\.center))
            for spot in returned {
                let old = try XCTUnwrap(previous[spot.index])
                let current = try XCTUnwrap(next.visiblePaint[spot.index])
                XCTAssertNotNil(current.surface)
                XCTAssertNotNil(current.rim)
                XCTAssertTrue(current.surface === old.surface && current.rim === old.rim)
                if theme.isRiver {
                    XCTAssertNotNil(current.haze)
                    XCTAssertTrue(current.haze === old.haze)
                }
            }
            next.clearDays(reusing: book.visible(at: scroll))
            _ = next.draw(frame(scroll))
            for spot in points { XCTAssertTrue(next.visiblePaint[spot.index]?.rim === previous[spot.index]?.rim) }

            let offset = scroll + 0.28
            let target = book.visible(at: offset)
            let moved = await SkyRenderer.opening(book, at: offset, art: art, reusing: previous)
            XCTAssertEqual(Set(moved.keys), Set(target))
            XCTAssertLessThanOrEqual(moved.count, 7)
            XCTAssertTrue(target.contains { previous[$0] == nil })
            let jump = SkyRenderer(art: art, prepared: moved)
            for spot in jump.draw(frame(offset)) {
                let light = try XCTUnwrap(jump.visiblePaint[spot.index])
                XCTAssertTrue(light.rim === moved[spot.index]?.rim)
                XCTAssertEqual(light.rank, book.rank(spot.index))
                let preferred = book.suggested(spot.index, theme: theme)
                XCTAssertEqual(light.location, art.field.landing(preferred, theme: theme, freedom: book.freedom(spot.index)))
            }
            layout.remember(jump, days: days)
            _ = layout.timeline(Array(days.dropLast()), hours: nil)
            XCTAssertTrue(layout.takeLights(for: art).isEmpty)
        }
    }

    @MainActor func testNightGlowPreparesOnlyDuringHoldAndStaysHiddenUntilArrival() async throws {
        let timeline = try timeline(Array(0..<10))
        for theme in [SkyTheme.nebula, .fragments] {
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: 17, at: 0.36 - timeline.last))
            let renderer = SkyRenderer(art: art)
            func draw(_ time: CGFloat, phase: CGFloat) -> [SkySpot] {
                var frame = SkyFrame(size: CGSize(width: 402, height: 874), time: time, timeline: timeline,
                                     scroll: 0.36, level: .home, zoom: 2, focus: 0, swipe: 0)
                frame.dustPhase = phase
                return renderer.draw(frame)
            }
            var spots = draw(0, phase: 0)
            func masks() -> [CALayer] {
                spots.compactMap { spot in
                    renderer.layer.sublayers?.first { $0.position == spot.center }?
                        .sublayers?.first { $0.name == "sky.afterglow" }
                }
            }
            XCTAssertGreaterThan(spots.count, 2)
            XCTAssertEqual(masks().count, spots.count)
            XCTAssertTrue(masks().allSatisfy { $0.contents == nil })
            XCTAssertNil(renderer.lighting)
            spots = draw(0.5, phase: 0.12)
            let job = try XCTUnwrap(renderer.lighting)
            await job.value
            let ready = masks()
            XCTAssertEqual(ready.count, spots.count)
            XCTAssertTrue(ready.allSatisfy { $0.isHidden && $0.contents != nil })
            let images = ready.map { $0.contents as AnyObject }
            _ = draw(1.5, phase: 0.76)
            XCTAssertTrue(ready.allSatisfy { !$0.isHidden && $0.opacity > 0.1 })
            for (mask, image) in zip(ready, images) { XCTAssertTrue(mask.contents as AnyObject === image) }
        }
    }

    @MainActor func testSpokenOverviewTravelsBothWaysAndStopsAtTheLastPeriod() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let days = try timeline([0, 92, 441]).entries.map(\.civil)
        let camera = SkyCache.camera
        defer { SkyCache.camera = camera; SkyCache.trim(background: true) }
        let content = DiarySky(days: days, focus: days[0], theme: .whiteNebula, cloudHours: nil,
                               limited: false, previewing: false, fingerGlow: false, visit: 0,
                               painted: { _ in }, onCompose: {}, bookmark: nil, onVisible: { _ in },
                               onRead: { _, _ in }, cancelRead: {}, onPanel: { _ in }, onRandom: {},
                               onRevisit: nil, restoreMenu: false)
        let sky = SkySurface(content)
        sky.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        window.addSubview(sky)
        defer { sky.stop(); sky.removeFromSuperview() }
        sky.apply(content, enabled: true, foreground: true, motion: false)
        let controls = try XCTUnwrap(sky.subviews.compactMap { $0 as? SkyControls }.first)
        func overview() -> UIAccessibilityElement? {
            controls.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
                .first { $0.accessibilityIdentifier == "sky.overview" }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while overview() == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(try XCTUnwrap(overview()).accessibilityActivate())
        func header() throws -> UILabel {
            try XCTUnwrap(controls.accessibilityElements?.compactMap { $0 as? UILabel }.first)
        }
        XCTAssertEqual(try header().accessibilityLabel, "2026年十二月")
        XCTAssertFalse(sky.accessibilityScroll(.next))
        XCTAssertTrue(sky.accessibilityScroll(.previous))
        XCTAssertEqual(try header().accessibilityLabel, "2026年九月")
        let year = try XCTUnwrap(header().accessibilityCustomActions?.first)
        XCTAssertEqual(year.actionHandler?(year), true)
        XCTAssertTrue(sky.accessibilityScroll(.previous))
        XCTAssertEqual(try header().accessibilityLabel, "2025年")
        XCTAssertFalse(sky.accessibilityScroll(.previous))
        let month = try XCTUnwrap(header().accessibilityCustomActions?.first)
        XCTAssertEqual(month.actionHandler?(month), true)
        XCTAssertFalse(sky.accessibilityScroll(.previous))
        XCTAssertTrue(sky.accessibilityScroll(.next))
        XCTAssertEqual(try header().accessibilityLabel, "2026年九月")
    }

    @MainActor func testForegroundCannotReleaseOutstandingMemoryPressure() {
        let limits = ResourceLimits.shared
        let previous = ResourceLimits.current.memoryPressure
        defer {
            limits.updateSystemPressure(false)
            limits.refresh(memoryPressure: previous)
        }
        limits.updateSystemPressure(true)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertTrue(ResourceLimits.current.memoryPressure && DiaryImages.constrained)
        limits.updateSystemPressure(false)
        XCTAssertFalse(ResourceLimits.current.memoryPressure)
        XCTAssertEqual(DiaryImages.constrained, ResourceLimits.current.limited)
    }

    @MainActor func testSkyHandlesBackgroundPowerNotificationsAndPausesLayouts() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let camera = SkyCache.camera
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula))
        SkyCache.keep(art)
        defer { SkyCache.camera = camera; SkyCache.trim(background: true) }
        var announcements = [SkyTheme]()
        let selector = ScenePortraits()
        func preview(_ theme: SkyTheme) -> DiarySky {
            DiarySky(days: [], focus: nil, theme: theme, cloudHours: [:],
                     limited: false, previewing: true, selector: selector, fingerGlow: false, visit: 0,
                     painted: { announcements.append($0) }, onCompose: {}, bookmark: nil, onVisible: { _ in },
                     onRead: { _, _ in }, cancelRead: {}, onPanel: { _ in }, onRandom: {},
                     onRevisit: nil, restoreMenu: false)
        }
        let content = preview(.whiteNebula)
        let sky = SkySurface(content)
        sky.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        window.addSubview(sky)
        defer { sky.stop(); sky.removeFromSuperview() }
        sky.apply(content, enabled: true, foreground: true, motion: false)
        // Deactivate between painting and delivery, before SwiftUI sees a phase change.
        let center = NotificationCenter.default
        center.post(name: UIScene.willDeactivateNotification, object: scene)
        await Task.detached {
            NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
            NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        }.value
        await Task.yield()
        XCTAssertTrue(announcements.isEmpty)
        XCTAssertNil(selector.painted)
        SkyCache.camera.scroll = -100
        sky.advance(0.1)
        sky.setNeedsLayout()
        sky.layoutIfNeeded()
        XCTAssertEqual(SkyCache.camera.scroll, -100)
        center.post(name: UIApplication.willResignActiveNotification, object: UIApplication.shared)
        center.post(name: UIScene.didActivateNotification, object: scene)
        sky.advance(0.2)
        XCTAssertEqual(SkyCache.camera.scroll, -100)
        center.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
        XCTAssertEqual(SkyCache.camera.scroll, 0)
        await Task.yield()
        XCTAssertEqual(announcements, [.whiteNebula])
        XCTAssertEqual(selector.painted, .whiteNebula)
        SkyCache.camera.scroll = -100
        sky.apply(content, enabled: true, foreground: false, motion: true)
        sky.setNeedsLayout()
        sky.layoutIfNeeded()
        sky.advance(1)
        XCTAssertEqual(SkyCache.camera.scroll, -100)
        XCTAssertFalse(sky.isUserInteractionEnabled)
        sky.apply(content, enabled: false, foreground: true, motion: false)
        XCTAssertEqual(SkyCache.camera.scroll, 0)
        XCTAssertFalse(sky.isUserInteractionEnabled)
        sky.apply(content, enabled: true, foreground: true, motion: false)
        XCTAssertTrue(sky.isUserInteractionEnabled)

        // Two bright skies have different names. Reject the dark scene that
        // the user passed over before its texture was ready.
        sky.apply(preview(.galaxy), enabled: false, foreground: true, motion: false)
        sky.apply(preview(.cloudDream), enabled: false, foreground: true, motion: false)
        XCTAssertEqual(selector.painted, .whiteNebula)
        let deadline = ContinuousClock.now + .seconds(5)
        while selector.painted == .whiteNebula, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(selector.painted, .cloudDream)
        XCTAssertFalse(announcements.contains(.galaxy))
    }

    @MainActor func testLeavingBackdropDoesNotCancelSharedSky() async throws {
        SkyCache.trim(background: true)
        defer { SkyCache.trim(background: true) }
        let position: CGFloat = -13
        let backdrop = Task.immediate { await SkyCache.load(.whiteNebula, at: position) }
        let home = Task.immediate { await SkyCache.load(.whiteNebula, at: position) }
        backdrop.cancel()
        let value = await home.value
        let selected = try XCTUnwrap(value)
        let abandoned = await backdrop.value
        XCTAssertNil(abandoned)
        XCTAssertTrue(SkyCache.ready(.whiteNebula, at: position) === selected)
        let first = Task.immediate { await SkyCache.load(.whiteNebula, at: -18, advance: true) }
        let join = Task.immediate { await SkyCache.load(.whiteNebula, at: -18) }
        join.cancel()
        SkyCache.trim(background: false)
        let other = await first.value
        let cancelled = await join.value
        XCTAssertEqual(other?.field.bounded(-18), -18)
        XCTAssertNil(cancelled)

        guard SkyPlatform.largeScreen else { return }
        let near = Task.immediate { await SkyCache.load(.whiteNebula, at: -23) }
        let neighbour = Task.immediate { await SkyCache.load(.whiteNebula, at: -23.01) }
        let far = Task.immediate { await SkyCache.load(.whiteNebula, at: -35) }
        SkyCache.trim(background: false)
        let left = await near.value
        let right = await far.value
        let nearby = await neighbour.value
        XCTAssertEqual(left?.field.bounded(-23), -23)
        XCTAssertEqual(right?.field.bounded(-35), -35)
        XCTAssertTrue(left === nearby)
    }

    @MainActor func testPressureKeepsSelectedSkyAndDistantLanding() async throws {
        defer { SkyCache.trim(background: true) }
        let initial = try XCTUnwrap(SkyArt(theme: .whiteNebula))
        SkyCache.keep(initial)
        let switching = Task.immediate { await SkyCache.load(.galaxy) }
        SkyCache.trim(background: false)
        let changed = await switching.value
        let selected = try XCTUnwrap(changed)
        XCTAssertEqual(selected.theme, .galaxy)
        let destination: CGFloat = -4
        let landing = Task.immediate { await SkyCache.load(.galaxy, at: destination, advance: true) }
        SkyCache.trim(background: false)
        let arrived = await landing.value
        XCTAssertEqual(arrived?.field.bounded(destination), destination)
        withExtendedLifetime((initial, selected)) {}
    }

    @MainActor func testFirstLightRestoresScrolledCropAfterDistantThemeAndRotation() throws {
        let days = try (10...31).reversed().map { try XCTUnwrap(Day("2026-12-\($0)")) }
        var book = SkyTimeline(days: days, seed: 42)
        book.frameFirstLight(true)
        let clock = SkyTimeline(days: days, cloudHours: [:], seed: 42)
        for gap in [-0.1, 0.0, 0.27, 1.15, book.last, book.last + 0.94] {
            let other = clock.matchingScroll(gap, in: book)
            XCTAssertEqual(book.matchingScroll(other, in: clock), gap, accuracy: 1e-9)
        }
        let position = book.entries[15].distance + 0.03
        book.frameFirstLight(true, to: position, worldScroll: position - 0.36)
        let world = position - book.fieldOrigin
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42, at: world + 0.12, largeScreen: true))
        let portraits = ScenePortraits(sky: art, at: position, timeline: book)
        XCTAssertTrue(portraits.images.isEmpty, "Live iPad preview must not pin another full-size portrait")
        var resumed = SkyTimeline(days: days, seed: 42)
        resumed.frameFirstLight(true, to: position, worldScroll: try XCTUnwrap(portraits.firstLight?.scroll))
        XCTAssertEqual(resumed.fieldOrigin, book.fieldOrigin, accuracy: 1e-9)
        let renderer = SkyRenderer(art: art)
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 320, height: 1180)] {
            var f = SkyFrame(size: size, time: 0, timeline: resumed, scroll: position, level: .home,
                             zoom: 2, focus: 15, swipe: 0, expanded: true)
            renderer.locate(&f)
            var original = SkyFrame(size: size, time: 0, timeline: book, scroll: position, level: .home,
                                    zoom: 2, focus: 15, swipe: 0, expanded: true)
            renderer.locate(&original)
            XCTAssertEqual(f.worldScroll, original.worldScroll, accuracy: 0.001)
            XCTAssertEqual(f.camera.x, original.camera.x, accuracy: 0.001)
            XCTAssertEqual(f.camera.y, original.camera.y, accuracy: 0.001)
        }
    }

    @MainActor func testFullSizeArcPortraitsTilesAndSilentLoops() async throws {
        let portraits = ScenePortraits()
        XCTAssertNil(portraits.frame(at: 0, crystal: false, dissolving: false))
        await portraits.prepareMenu(.glass)
        XCTAssertEqual(Set(portraits.images.keys), [6])
        await portraits.prepareMenu(.whiteNebula)
        let menuCover = try XCTUnwrap(portraits.images[0])
        XCTAssertEqual(Set(portraits.images.keys), [0])
        await portraits.prepare([0, 5, 1])
        XCTAssertTrue(portraits.images[0] === menuCover)
        XCTAssertEqual(portraits.frame(at: 0.5, crystal: false, dissolving: false)?.position, 0.5)
        XCTAssertEqual(portraits.frame(at: 3.25, crystal: false, dissolving: false)?.position, 0.5)
        portraits.trim()
        XCTAssertEqual(Set(portraits.images.keys), [0, 1])
        let material = SceneArt.visible(at: 1, crystal: true, dissolving: true)
        await portraits.prepare(material, required: material.count)
        XCTAssertEqual(Set(portraits.images.keys), [1, 6])
        XCTAssertEqual(portraits.frame(at: 1, crystal: true, dissolving: true)?.visible, material)
        let jump = SceneArt.window(at: 3.25, crystal: false, dissolving: false)
        await portraits.prepare(jump, required: 2)
        XCTAssertEqual(portraits.frame(at: 3.25, crystal: false, dissolving: false)?.position, 3.25)
        XCTAssertEqual(portraits.images.count, 3)
        XCTAssertEqual(SceneArt.all.count, SkyTheme.allCases.count)
        for (index, art) in SceneArt.all.enumerated() {
            let position = CGFloat(index == 6 ? 1 : index)
            await portraits.prepare(SceneArt.window(at: position, crystal: index == 6, dissolving: false))
            XCTAssertEqual(portraits.images.count, 3)
            let image = try XCTUnwrap(portraits.images[index]?.cgImage)
            let cut = try XCTUnwrap(art.cut.cgImage)
            // The shared app still ships the phone portraits. A live iPad
            // selection no longer changes the dimensions of those assets.
            XCTAssertEqual(image.width, 1440)
            XCTAssertEqual(image.height, 3132)
            XCTAssertEqual(cut.width, 480)
            XCTAssertEqual(cut.height, 332)
            if [1, 3, 6].contains(index) {
                let movie = AVURLAsset(url: try XCTUnwrap(art.movie))
                let duration = try await movie.load(.duration)
                XCTAssertEqual(duration.seconds, 6, accuracy: 0.01)
                let video = try await movie.loadTracks(withMediaType: .video)
                let audio = try await movie.loadTracks(withMediaType: .audio)
                XCTAssertTrue(audio.isEmpty)
                let track = try XCTUnwrap(video.first)
                let size = try await track.load(.naturalSize)
                XCTAssertEqual(size, CGSize(width: image.width, height: image.height))
            } else {
                XCTAssertNil(art.movie)
            }
        }
        XCTAssertNil(portraits.images[ThemeArc.index(.galaxy)])
        let pending = Task.immediate { await portraits.prepareMenu(.galaxy) }
        portraits.trim(keepingFrame: false)
        await pending.value
        XCTAssertTrue(portraits.images.isEmpty)
        XCTAssertNil(portraits.frame(at: 0, crystal: false, dissolving: false))
    }

    @MainActor func testAllThemesReuseLayersAndReleaseRenderer() throws {
        let book = try timeline(Array(0..<365))
        for theme in SkyTheme.allCases {
            weak var live: SkyRenderer?
            try autoreleasepool {
                let art = try XCTUnwrap(SkyArt(theme: theme, seed: 101))
                let artwork = art.themeCost + art.sharedCost
                XCTAssertLessThanOrEqual(artwork, (theme.isDaylight ? 26 : 14) * 1_024 * 1_024)
                try checkSeam(art)
                let renderer = SkyRenderer(art: art)
                if !theme.isDaylight { try checkLanding(renderer) }
                renderer.clearDays()
                renderer.replaceWindow(try XCTUnwrap(SkyArt(theme: theme, seed: 101, at: 0.28 - book.last,
                                                            sharing: art)), fade: false)
                live = renderer
                let base = renderer.layer.sublayers?.count ?? 0
                for i in 0..<50 {
                    let level: SkyLevel = i == 48 ? .month : i == 49 ? .year : .home
                    var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: CGFloat(i) / 24,
                                         timeline: book, scroll: CGFloat(i) / 80, level: level,
                                         zoom: level.zoom, focus: 0, touched: nil, swipe: 0)
                    renderer.locate(&frame)
                    let points = renderer.draw(frame)
                    if level == .home {
                        XCTAssertTrue((1...7).contains(points.count))
                        let targets = frame.targets(for: theme)
                        XCTAssertEqual(points.map(\.index), targets.map(\.index))
                        XCTAssertEqual(points.map(\.center), targets.map(\.center))
                    }
                    if level == .month { XCTAssertEqual(points.count, 31) }
                    if level == .year { XCTAssertEqual(points.count, 12) }
                    XCTAssertLessThanOrEqual(renderer.layer.sublayers?.count ?? 0, base + 7)
                }
            }
            XCTAssertNil(live)
        }
    }

    @MainActor private func checkLanding(_ renderer: SkyRenderer) throws {
        let book = try timeline([0])
        let hold = SkyContact(at: CGPoint(x: 12, y: 42), time: 0, scroll: 0)
        func sample(_ time: CGFloat, drag: Bool = false, released: Bool = false, zoom: CGFloat = 2) {
            var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: time,
                                 timeline: book, scroll: 0, level: .home, zoom: zoom, focus: 0, swipe: 0)
            frame.finger = released ? nil : hold.point
            frame.reveal = released || drag ? 0 : 1
            frame.dragging = drag
            frame.dustPhase = hold.dustPhase(after: time)
            _ = renderer.draw(frame)
        }
        sample(0.78)
        let haze = try XCTUnwrap(renderer.layer.sublayers?.flatMap { $0.sublayers ?? [] }
            .first { $0.name == "sky.afterglow" })
        XCTAssertTrue(haze.isHidden)
        sample(1.59, drag: true)
        XCTAssertNil(haze.contents)
        sample(1.60)
        let peak = haze.opacity
        XCTAssertGreaterThan(peak, 0.32)
        XCTAssertFalse(haze.isHidden)
        let day = try XCTUnwrap(haze.superlayer)
        XCTAssertGreaterThan(hypot(day.position.x - hold.point.x, day.position.y - hold.point.y), 100)
        let image = try XCTUnwrap(haze.contents as! CGImage?)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        // Visible spill outside the core. A single bright pixel cannot pass.
        var outer = 0
        let radius = Double(image.width) * 0.13
        for y in 0..<image.height {
            for x in 0..<image.width where bytes[y * image.bytesPerRow + x * 4 + 3] > 8 {
                if hypot(Double(x - image.width / 2), Double(y - image.height / 2)) > radius { outer += 1 }
            }
        }
        withExtendedLifetime(data) { XCTAssertGreaterThan(outer, image.width) }
        let shape = haze.bounds
        sample(1.93)
        let steady = haze.opacity
        XCTAssertGreaterThan(steady, peak * 0.65)
        XCTAssertLessThan(steady, peak)
        for t: CGFloat in [3.5, 5.5, 15.0] {
            sample(t, released: t > 4)
            XCTAssertEqual(haze.opacity, steady, accuracy: 0.001)
            XCTAssertEqual(haze.bounds, shape)
            XCTAssertFalse(haze.isHidden)
        }
        sample(15.1, zoom: 1.83)
        XCTAssertTrue(haze.isHidden)
    }

    // Resuming from a different row must reproduce the light under each day,
    // including the two sides of the copy/paint boundary and the bloom kernel.
    private func checkSeam(_ art: SkyArt) throws {
        let field = art.field
        let next = try XCTUnwrap(SkyTexture.window(art.theme, seed: art.seed, at: 0.29,
                                                    replacing: field, progress: nil))
        let start = field.firstRow - next.firstRow
        XCTAssertGreaterThan(start, 64)
        // Compare the entire new window to a fresh independent paint. A one-row
        // discontinuity or even a one-bit copy error at either margin must fail.
        let direct = try XCTUnwrap(SkyTexture.window(art.theme, seed: art.seed, at: 0.29,
                                                      replacing: nil, progress: nil))
        XCTAssertEqual(try XCTUnwrap(next.image.dataProvider?.data) as Data,
                       try XCTUnwrap(direct.image.dataProvider?.data) as Data)
        let back = try XCTUnwrap(SkyTexture.window(art.theme, seed: art.seed, at: 0,
                                                    replacing: next, progress: nil))
        let original = try XCTUnwrap(field.image.dataProvider?.data) as Data
        XCTAssertTrue(try XCTUnwrap(back.image.dataProvider?.data) as Data == original)
    }

    func testSkySeedSurvivesReopeningAndDoesNotRepeatAtFormerPeriod() throws {
        let suite = "SkyTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seed = SkyIdentity.load(from: defaults)
        XCTAssertEqual(seed, SkyIdentity.load(from: try XCTUnwrap(UserDefaults(suiteName: suite))))
        XCTAssertNotEqual(seed, 0)
        for (plate, wide) in [(SkyNebula, Int32(0)), (SkyGalaxy, 0), (SkyFragments, 0),
                              (SkyNebula, 1), (SkyGalaxy, 1), (SkyFragments, 1)] {
            func sample(_ key: UInt64, _ row: Int64, height: Int = 180) -> Data {
                var data = Data(count: 192 * height * 4)
                let painted = data.withUnsafeMutableBytes {
                    sky_paint_strip($0.bindMemory(to: UInt8.self).baseAddress, 192, Int32(height), 160,
                                    plate, key, row, wide, nil)
                }
                XCTAssertEqual(painted, 1)
                return data
            }
            let start = sample(seed, -90)
            XCTAssertNotEqual(start, sample(seed ^ (1 << 60), -90))
            XCTAssertNotEqual(start, sample(seed, -90 + Int64((160.0 * 2.0625 * 2.555).rounded())))
            // Compare independent windows spanning both joins, including a short last batch.
            let strip = sample(seed, -672, height: 1380)
            for top in [582, 1200] {
                let offset = top * 192 * 4
                let expected = top == 582 ? start : sample(seed, Int64(top - 672))
                XCTAssertEqual(strip[offset..<(offset + expected.count)], expected)
            }
        }
    }

    func testLandingRejectsAnIsolatedStarAndFindsTheBrightRidge() throws {
        let texture = try XCTUnwrap(SkyTexture(width: 360, height: 620, span: 300) { pixels in
            for row in 0..<620 {
                for x in 0..<360 {
                    let ridge = (207...254).contains(x) && (294...329).contains(row)
                    let spark = abs(x - 101) < 3 && abs(row - 309) < 3
                    let light: UInt8 = ridge ? UInt8(68 + (row + x) % 49) : (spark ? 255 : 7)
                    let offset = 4 * (360 * row + x)
                    for i in 0..<3 { pixels[offset+i] = light }
                    pixels[offset+3] = 255
                }
            }
        })
        let proposed = CGPoint(x: 0.237, y: 0.5)
        for theme in [SkyTheme.nebula, .galaxy] {
            let actual = texture.landing(proposed, theme: theme, freedom: -0.024...0.024)
            XCTAssertTrue((0.59...0.75).contains(actual.x))
            XCTAssertLessThanOrEqual(abs(actual.y - proposed.y), 0.025)
        }
        XCTAssertEqual(texture.landing(proposed, theme: .fragments, freedom: -0.024...0.024), proposed)
    }

    func testFirstLightFavoursClearSkyOverBrightOrBusyFolds() throws {
        // Same mean under the proposed light and in the quiet passage to
        // its left. A four-ray star disappears into the stripes or the glare.
        let sky = try XCTUnwrap(Daylight(.whiteNebula, seed: 42))
        let field = try XCTUnwrap(SkyTexture(width: 984, height: 220, span: 820, daylight: sky) { data in
            for y in 0..<220 {
                for x in 0..<984 {
                    let value: UInt8 = x < 450 ? 190 : x > 530 ? 248 : x.isMultiple(of: 3) ? 250 : 160
                    let i = 4 * (984 * y + x)
                    data[i] = value
                    data[i + 1] = value
                    data[i + 2] = value
                    data[i + 3] = 255
                }
            }
        })
        let original = CGPoint(x: 0.5, y: 110 / field.density)
        let site = field.landing(original, theme: .whiteNebula, freedom: -0.01...0.01)
        XCTAssertTrue((0.32...0.43).contains(site.x))
        XCTAssertEqual(site.y, original.y, accuracy: 0.0001)
    }

    func testWritingTodayPreservesExistingRidgesAndTheirSpacing() throws {
        let old = try timeline(Array(1...17) + [21])
        let new = try timeline(Array(0...17) + [21])
        for index in old.entries.indices {
            XCTAssertEqual(old.entries[index].date, new.entries[index + 1].date)
            XCTAssertEqual(old.freedom(index), new.freedom(index + 1))
            for theme in SkyTheme.allCases {
                XCTAssertEqual(old.suggested(index, theme: theme), new.suggested(index + 1, theme: theme))
            }
            let gap = new.entries[index + 1].distance - new.entries[index].distance
            let separation = gap + new.freedom(index).lowerBound - new.freedom(index + 1).upperBound
            XCTAssertGreaterThanOrEqual(separation, 0.10799)
        }
    }

    @MainActor func testLateCalendarArrivalUsesTheMovingLightForTouch() throws {
        let book = try timeline(Array(0..<70))
        let position = book.entries[14].distance
        let art = try XCTUnwrap(SkyArt(theme: .nebula, seed: 119, at: position - book.last))
        let renderer = SkyRenderer(art: art)
        for zoom: CGFloat in [1.16, 1.48, 1.79, 2] {
            var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: 2, timeline: book,
                                 scroll: position, level: .home, zoom: zoom, focus: 14, swipe: 0)
            renderer.locate(&frame)
            let shown = try XCTUnwrap(renderer.draw(frame).first { $0.index == 14 })
            let target = try XCTUnwrap(frame.targets(for: .nebula).first { $0.index == 14 })
            XCTAssertEqual(shown.center, target.center)
            XCTAssertEqual(target.center, frame.dayCenter(14, theme: .nebula))
            XCTAssertTrue(renderer.layer.sublayers?.contains { $0.position == target.center } ?? false)
        }
    }
}
