import UIKit
import XCTest
@testable import Diary

final class DaylightMapTests: XCTestCase {
    @MainActor func testFirstLightLaunchAndMenuShareTheVisibleWindow() async throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 42))
        let field = art.field
        let span = Int((CGFloat(field.image.width) / SkyArt.coverage).rounded())
        XCTAssertEqual(span, 480)
        XCTAssertEqual(field.cost, field.image.bytesPerRow * field.image.height)
        let portrait = try XCTUnwrap(Daylight.image("ArcStarlight.jpg"))
        let visible = CGRect(x: (field.image.width - span) / 2, y: -field.firstRow,
                             width: span, height: Int(field.density))
        let opening = try XCTUnwrap(field.image.cropping(to: visible))
        // Compare the cloud placement and brightness, not JPEG grain. Include
        // both ends, where a neighbouring bank used to enter the opening.
        func colours(_ image: CGImage) throws -> [UInt8] {
            let w = 32, h = 68
            let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                                bytesPerRow: 4 * w, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let data = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
            return Array(UnsafeBufferPointer(start: data, count: w * h * 4))
        }
        let baked = try colours(portrait), live = try colours(opening)
        for band in [0..<5, 5..<63, 63..<68] {
            let offsets = (band.lowerBound * 128)..<(band.upperBound * 128)
            let error = offsets.filter { $0 % 4 != 3 }.map { abs(Int(baked[$0]) - Int(live[$0])) }
            XCTAssertLessThan(Double(error.reduce(0, +)) / Double(error.count), 3)
        }
        let scroll: CGFloat = 1.29
        let advanced = try XCTUnwrap(SkyArt(theme: art.theme, seed: art.seed, at: scroll, sharing: art))
        let menu = ScenePortraits(sky: advanced, at: scroll + 0.04)
        XCTAssertTrue(menu.images[0]?.cgImage === advanced.field.image)
        let place = try XCTUnwrap(menu.firstLight)
        XCTAssertEqual(place.offset, scroll + 0.04 - advanced.field.center, accuracy: 1e-9)
        // The adjacent scene can reuse the light. A distant scene evicts
        // it, but returning to white must still show exactly the same rows.
        await menu.prepare([1, 0, 2])
        XCTAssertTrue(menu.images[0]?.cgImage === advanced.field.image)
        await menu.prepare([3, 2, 4])
        XCTAssertNil(menu.images[0])
        await menu.prepareMenu(.whiteNebula)
        XCTAssertEqual(try XCTUnwrap(menu.images[0]?.cgImage?.dataProvider?.data) as Data,
                       try XCTUnwrap(advanced.field.image.dataProvider?.data) as Data)
        var home = SkyTimeline(days: [], seed: art.seed)
        home.frameFirstLight(true, to: 0.56, worldScroll: place.scroll)
        XCTAssertEqual(0.56 - home.fieldOrigin, scroll + 0.04, accuracy: 1e-9)
        menu.trim(keepingFrame: false)
        XCTAssertTrue(menu.images.isEmpty)
    }

    @MainActor func testAppearanceSamplesOneSlotPerSwitchWithoutErasingChoices() throws {
        let name = "Theme." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var draws: [[SkyTheme]] = []
        func open() -> ThemePreferences {
            ThemePreferences(defaults: defaults) { pool in
                draws.append(pool)
                return pool[0] // Repeats must not cause a redraw.
            }
        }
        var state = open()
        XCTAssertTrue(state.follows)
        XCTAssertFalse(state.shuffle)
        state.observe(dark: true, first: true)
        XCTAssertNil(state.current)
        state.choose(.glass)
        state.observe(dark: true)
        state.observe(dark: false)
        XCTAssertEqual(state.current, .glass)
        XCTAssertTrue(draws.isEmpty)
        state.observe(dark: true)
        XCTAssertEqual(draws, [[.nebula, .fragments, .galaxy]])
        state.choose(.galaxy)
        state.shuffle = true
        state.observe(dark: false)
        XCTAssertEqual(state.current, .whiteNebula)
        state = open()
        XCTAssertTrue(state.shuffle)
        state.observe(dark: false)
        XCTAssertEqual(draws.count, 2)
        state.observe(dark: true)
        state.observe(dark: false)
        XCTAssertEqual(draws.count, 4)
        XCTAssertEqual(draws[1], [.whiteNebula, .mist, .cloudDream])
        XCTAssertEqual(draws[2], draws[0])
        XCTAssertEqual(draws[3], draws[1])
        state.shuffle = false
        state.observe(dark: true)
        XCTAssertEqual(state.current, .galaxy)
        state.observe(dark: false)
        XCTAssertEqual(state.current, .glass)
        XCTAssertEqual(draws.count, 4)
    }

    @MainActor func testFollowingPreservesLegacyThemeAndRiverFinishAcrossLaunches() throws {
        let name = "Theme." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("glass", forKey: "theme")
        let state = ThemePreferences(defaults: defaults)
        state.observe(dark: false)
        state.follows = false
        state.observe(dark: true)
        XCTAssertEqual(state.current, .glass)
        state.choose(.fragments)
        let reopened = ThemePreferences(defaults: defaults) { _ in .mist }
        XCTAssertFalse(reopened.follows)
        reopened.observe(dark: false)
        XCTAssertEqual(reopened.current, .fragments)
        reopened.follows = true
        XCTAssertEqual(reopened.current, .glass)
        reopened.observe(dark: true)
        XCTAssertEqual(reopened.current, .fragments)
        reopened.shuffle = true
        reopened.observe(dark: false)
        XCTAssertEqual(reopened.current, .glass)
    }

    @MainActor func testSixScenesShareContinuousTravelAndLighting() {
        let arc = ThemeArc.themes
        XCTAssertEqual(arc.count, 6)
        XCTAssertEqual(arc[0], .whiteNebula)
        XCTAssertEqual([arc[5], arc[0], arc[1]], [.cloudDream, .whiteNebula, .mist])
        XCTAssertEqual([arc[4], arc[3], arc[2]], [.galaxy, .fragments, .nebula])
        XCTAssertEqual(arc.filter(\.isRiver), [.mist])
        XCTAssertEqual(Set(arc + [.glass]), Set(SkyTheme.allCases))
        XCTAssertEqual(Set(arc.map(\.title)).count, 6)
        let titles = Set(arc.flatMap { $0.title })
        XCTAssertEqual(Set(ThemeTitle.letters.keys), titles)
        for character in titles {
            XCTAssertFalse(ThemeTitle.letters[character]?.isEmpty ?? true)
        }
        for i in arc.indices {
            XCTAssertEqual(arc[i].title.count, 4)
            XCTAssertNotEqual(arc[i].isDaylight, arc[(i + 3) % arc.count].isDaylight)
            XCTAssertEqual(ThemeArc.index(arc[i]), i)
            for turns in [-4, 0, 3] {
                let start = CGFloat(i + turns * arc.count)
                for j in arc.indices {
                    for point in [start, start - 0.43, start + 0.45] {
                        let travel = ThemeArc.delta(CGFloat(j) - point)
                        XCTAssertLessThanOrEqual(abs(travel), 3.0001)
                        XCTAssertEqual(ThemeArc.slot(Int((point + travel).rounded())), j)
                    }
                }
                let next = (i + 1) % arc.count
                var previous = 0.0
                for step in 0...40 {
                    let fraction = CGFloat(step) / 40
                    let mix = SceneMix(start + fraction)
                    XCTAssertEqual(mix.weight(i) + mix.weight(next), 1, accuracy: 0.0001)
                    let light = arc.indices.filter { arc[$0].isDaylight }.reduce(0) { $0 + mix.weight($1) }
                    XCTAssertEqual(mix.night + light, 1, accuracy: 0.0001)
                    XCTAssertEqual(mix.weight(i), SceneMix(start + 1 - fraction).weight(next), accuracy: 0.0001)
                    XCTAssertGreaterThanOrEqual(mix.weight(next), previous)
                    previous = mix.weight(next)
                }
                XCTAssertEqual(SceneMix(start + 0.5).weight(next), 0.5, accuracy: 0.0001)
                for offset in [-0.47, 0.25, 0.49] {
                    XCTAssertEqual(ThemeArc.destination(start + offset, inertia: 0), start)
                }
                XCTAssertEqual(ThemeArc.destination(start + 0.2, inertia: 8), start + 1)
                XCTAssertEqual(ThemeArc.destination(start - 0.2, inertia: -8), start - 1)
            }
        }
        XCTAssertEqual(ThemeArc.index(.glass), ThemeArc.index(.mist))
        let active = SceneArt.window(at: 0.99, crystal: false, dissolving: true)
        XCTAssertTrue(active.contains(1) && active.contains(6))
        XCTAssertEqual(Set(SceneArt.window(at: -1, crystal: true, dissolving: false)), [0, 4, 5])
        for step in -240...240 {
            for crystal in [true, false] {
                for dissolve in [true, false] {
                    let position = CGFloat(step) / 20
                    let window = SceneArt.window(at: position, crystal: crystal, dissolving: dissolve)
                    let visible = SceneArt.visible(at: position, crystal: crystal, dissolving: dissolve)
                    XCTAssertEqual(Set(window).count, 3)
                    XCTAssertEqual(window.count, 3)
                    XCTAssertTrue(Set(visible).isSubset(of: Set(window)))
                }
            }
        }
    }

    @MainActor func testDaylightSharesPearlLetteringAndKeepsDateCentresLuminous() throws {
        let night = try XCTUnwrap(SkyArt(theme: .nebula, seed: 13))
        let sky = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 13, sharing: night))
        XCTAssertFalse(sky.marks["拾壹"] === night.marks["拾壹"])
        for theme in SkyTheme.allCases where theme.isDaylight {
            XCTAssertEqual(theme.lettering, .pearl)
            let art = try theme == .whiteNebula ? sky : XCTUnwrap(SkyArt(theme: theme, seed: 13, sharing: sky))
            XCTAssertTrue(art.marks["拾壹"] === sky.marks["拾壹"])
            XCTAssertTrue(art.marks["31"] === sky.marks["31"])
            for tile in art.emblems.days + art.emblems.months {
                try checkLuminous(tile, theme)
            }
        }
    }

    private func checkLuminous(_ tile: CGImage, _ theme: SkyTheme) throws {
        let image = try XCTUnwrap(Daylight.decode(tile))
        defer { withExtendedLifetime(image) {} }
        let raw = try XCTUnwrap(image.data?.assumingMemoryBound(to: UInt8.self))
        // Test the centre against warm white paper, including translucent glints.
        let mid = image.width / 2
        var minimum = 255
        for y in mid-14...mid+14 {
            for x in mid-14...mid+14 {
                let p = raw.advanced(by: y * image.bytesPerRow + 4 * x)
                let tone = (Int(p[0]) + 3 * Int(p[1]) + Int(p[2])) / 5
                minimum = min(minimum, tone + (255 - Int(p[3])) * 222 / 255)
            }
        }
        XCTAssertGreaterThan(minimum, 139, theme.rawValue)
    }

    private func sample(_ sky: SkyTexture, y: CGFloat) throws -> Data {
        let row = Int((y * sky.density).rounded()) - sky.firstRow
        let bytes = try XCTUnwrap(sky.image.dataProvider?.data)
        defer { withExtendedLifetime(bytes) {} }
        let stride = sky.image.bytesPerRow
        let start = try XCTUnwrap(CFDataGetBytePtr(bytes))
        return Data(bytes: start.advanced(by: row * stride), count: 40 * stride)
    }

    func testWindowReuseMatchesColdPaintAndSeedChangesMaterial() throws {
        for theme in [SkyTheme.mist, .glass, .whiteNebula, .cloudDream] {
            try autoreleasepool {
                func paint(_ scroll: CGFloat, _ seed: UInt64 = 101, _ old: SkyTexture? = nil) throws -> SkyTexture {
                    try XCTUnwrap(SkyTexture.window(theme, seed: seed, at: scroll, replacing: old, progress: nil))
                }
                let original = try paint(0)
                if let gpu = original.gpu {
                    #if targetEnvironment(simulator)
                    XCTAssertGreaterThanOrEqual(gpu.cost, 2 * gpu.buffer.length)
                    #else
                    XCTAssertGreaterThanOrEqual(gpu.cost, gpu.buffer.length)
                    #endif
                }
                let shifted = try paint(0.34, 101, original)
                let cold = try paint(0.34)
                let middle = try sample(original, y: 0.56)
                XCTAssertEqual(middle, try sample(shifted, y: 0.56))
                XCTAssertEqual(middle, try sample(cold, y: 0.56))
                XCTAssertEqual(try sample(shifted, y: -0.78), try sample(cold, y: -0.78))
                let other = try paint(0, 101 ^ (1 << 60))
                if theme == .whiteNebula {
                    for y: CGFloat in [0, 0.56, 0.96] {
                        XCTAssertEqual(try sample(original, y: y), try sample(other, y: y))
                    }
                    XCTAssertNotEqual(try sample(original, y: -0.31), try sample(other, y: -0.31))
                    XCTAssertEqual(try XCTUnwrap(shifted.image.dataProvider?.data) as Data,
                                   try XCTUnwrap(cold.image.dataProvider?.data) as Data)
                } else {
                    XCTAssertNotEqual(middle, try sample(other, y: 0.56))
                }
                XCTAssertNotEqual(middle, try sample(paint(-2.555), y: 3.115))
                let target = CGPoint(x: 0.58, y: 0.56)
                XCTAssertEqual(original.landing(target, theme: theme, freedom: -0.03...0.03),
                               shifted.landing(target, theme: theme, freedom: -0.03...0.03))
            }
        }
    }

    func testRiverLeavesAvoidBlendsAndNeverRepeatInOneOverview() {
        // Extents of the four gold details in Riverbed.jpg, in source units.
        let leaves: [ClosedRange<CGFloat>] = [0.273...0.400, 0.543...0.685, 1.603...1.718, 2.153...2.231]
        let length = DaylightMap.length
        for theme in [SkyTheme.mist, .glass] {
            for seed: UInt64 in [0, 13, 101, 137, 1 << 63, .max] {
                let map = DaylightMap(theme, seed: seed)
                var last = [Int: CGFloat]()
                for i in -96..<96 {
                    let bank = map.bank(i)
                    for (id, leaf) in leaves.enumerated() {
                        let a = (leaf.lowerBound - bank.y) / bank.sy
                        let b = (leaf.upperBound - bank.y) / bank.sy
                        let top = min(a, b), bottom = max(a, b)
                        guard bottom > -0.067, top < length + 0.067 else { continue }
                        XCTAssertGreaterThan(min(top, length - bottom), 0.067)
                        if let end = last[id] {
                            XCTAssertGreaterThan(CGFloat(i) * length + top - end, 1 / 0.85)
                        }
                        last[id] = CGFloat(i) * length + bottom
                    }
                }
                XCTAssertEqual(last.count, leaves.count)
            }
        }
    }

    func testOpeningsStayOnTheSameCloudWhenWritingTomorrow() {
        let dates = (0..<100).map { Date(timeIntervalSinceReferenceDate: -86_400 * Double($0)) }
        for seed: UInt64 in [1, 137, UInt64.max] {
            let old = SkyTimeline(Array(dates.dropFirst()), cloudHours: [:], seed: seed)
            let new = SkyTimeline(dates, cloudHours: [:], seed: seed)
            let map = DaylightMap(.cloudDream, seed: seed)
            for i in old.entries.indices {
                let id = old.entries[i].opening
                let p = old.suggested(i, theme: .cloudDream)
                XCTAssertEqual(p, new.suggested(i + 1, theme: .cloudDream))
                let part = map.bank(id / 5)
                let crease = CloudOpening.all[part.slot(id % 5)]
                XCTAssertEqual(old.entries[i].cloudTone, crease.tone)
                XCTAssertEqual(new.entries[i + 1].cloudTone, crease.tone)
                let local = p.y + map.origin - CGFloat(id / 5) * DaylightMap.length
                let row = part.row(local)
                XCTAssertEqual(part.x + (p.x - 0.5) * part.sx, crease.x, accuracy: 0.00001)
                XCTAssertEqual(CGFloat(row.y) * DaylightMap.period, crease.y, accuracy: 0.00001)
                XCTAssertTrue((0.12...0.88).contains(p.x))
                XCTAssertLessThanOrEqual(old.visible(at: old.entries[i].distance).count, 7)
            }
        }
    }

    @MainActor func testYearUsesOneUnbrokenImageAtFormerJoint() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: 13))
        let renderer = SkyRenderer(art: art)
        let size = CGSize(width: 402, height: 874)
        let f = SkyFrame(size: size, time: 0, timeline: SkyTimeline([]), scroll: 0.1056,
                         level: .year, zoom: 0, focus: nil, swipe: 0)
        _ = renderer.draw(f)
        let backgrounds = (renderer.layer.sublayers ?? []).filter {
            !$0.isHidden && $0.opacity > 0 && $0.contents != nil && $0.frame.width >= size.width
        }
        XCTAssertEqual(backgrounds.count, 1)
        let field = try XCTUnwrap(backgrounds.first)
        XCTAssertTrue(field.frame.contains(CGRect(origin: .zero, size: size)))
        XCTAssertEqual(field.opacity, 0.53, accuracy: 0.001)
    }
}
