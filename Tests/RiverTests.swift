import CryptoKit
import DiaryDomain
import Metal
import UIKit
import XCTest
@testable import Diary

final class RiverTests: XCTestCase {
    private let width = 336, height = 728
    private let seed: UInt64 = 4134

    private func frame(_ theme: SkyTheme, time: CGFloat = 0, hour: Int? = nil) -> SkyFrame {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let dates = (0..<3).map { Date(timeIntervalSinceReferenceDate: 43200 - 86400 * Double($0)) }
        let hours = hour.map { [Day(dates[0], zone: .gmt): $0] } ?? [:]
        let days = SkyTimeline(dates, calendar: calendar, cloudHours: theme == .cloudDream ? hours : nil, seed: seed)
        return SkyFrame(size: CGSize(width: width, height: height), time: time, timeline: days,
                        scroll: 0, level: .home, zoom: 2, focus: 0, swipe: 0)
    }

    private func pixels(_ device: MTLDevice, size: CGSize? = nil,
                        encode: (MTLTexture) -> MTLCommandBuffer?) throws -> [UInt8] {
        let width = size.map { Int($0.width) } ?? self.width
        let height = size.map { Int($0.height) } ?? self.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let output = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let command = try XCTUnwrap(encode(output))
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        output.getBytes(&data, bytesPerRow: width * 4,
                        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return data
    }

    func testPersonalRiverKeepsNineOriginalPiecesAndOneBed() throws {
        let seeds: [UInt64] = [0, 13, 101, 1 << 63, .max]
        let runs = seeds.map { key in (0..<180).map { SkyIdentity.riverSlot($0, seed: key) } }
        XCTAssertGreaterThan(Set(runs).count, 1)
        for run in runs {
            for i in stride(from: 0, to: run.count, by: 9) {
                XCTAssertEqual(Set(run[i..<(i + 9)]), Set(0..<9))
            }
            for i in 0...(run.count - 7) { XCTAssertEqual(Set(run[i..<(i + 7)]).count, 7) }
        }
        let mist = try XCTUnwrap(SkyArt(theme: .mist, seed: seed))
        let glass = try XCTUnwrap(SkyArt(theme: .glass, seed: seed, sharing: mist))
        XCTAssertTrue(mist.field.image === glass.field.image)
        XCTAssertEqual(glass.chips.count, 9)
        XCTAssertTrue(zip(mist.chips, glass.chips).allSatisfy { $0 === $1 })
        XCTAssertFalse(mist.emblems.days[0] === glass.emblems.days[0])
        let cold = try XCTUnwrap(SkyTexture.window(.glass, seed: seed, at: 0, replacing: nil, progress: nil))
        XCTAssertEqual(mist.field.image.dataProvider?.data as Data?, cold.image.dataProvider?.data as Data?)
    }

    func testMetalReflectionsFollowTheRiverbed() throws {
        for theme in [SkyTheme.mist, .glass] {
            let start = frame(theme).worldScroll
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: seed, at: start))
            let water = try XCTUnwrap(art.water)
            let bed = try XCTUnwrap(art.field.gpu?.texture)
            let pass = try XCTUnwrap(water.intermediate(width: width, height: height))
            func paint(_ scroll: CGFloat) throws -> [UInt8] {
                let scene = WaterLight.Scene(
                    projection: SIMD4(0.5, 0.5, 1, Float(scroll)),
                    light: SIMD4(0.5, theme == .glass ? 1 : 0, 0, 0),
                    window: SIMD4(Float(art.field.start + scroll), Float(1 / SkyArt.coverage),
                                  Float(1 / art.field.length), Float(SkyIdentity.mix(seed) & 65535) / 512))
                return try pixels(water.device) { water.draw(scene, bed: bed, light: pass, into: $0) }
            }
            // Same instant, same material. A screen-fixed reflection survives the alignment.
            let step = 112
            let a = try paint(start), b = try paint(start + CGFloat(step) / CGFloat(height))
            var aligned = 0, fixed = 0, samples = 0
            for y in stride(from: 28, to: height - step - 28, by: 3) {
                for x in stride(from: 8, to: width - 8, by: 3) {
                    let i = (y * width + x) * 4 + 1
                    aligned += abs(Int(a[i]) - Int(b[i + step * width * 4]))
                    fixed += abs(Int(a[i]) - Int(b[i]))
                    samples += 1
                }
            }
            XCTAssertGreaterThan(fixed, samples * 4, theme.title)
            XCTAssertLessThan(Double(aligned) / Double(samples), 1.5, theme.title)
        }
    }

    @MainActor func testCloudTouchDiffusesAlongTheCreaseWithoutClipping() throws {
        let f = frame(.cloudDream, hour: 17)
        let art = try XCTUnwrap(SkyArt(theme: .cloudDream, seed: seed, at: f.worldScroll))
        let sky = try XCTUnwrap(art.twilight)
        let map = try XCTUnwrap(art.field.daylight?.map)
        // Align two differently inclined openings at the same sky position.
        for slot in [8, 13] {
            let angle = CloudOpening.all[slot].angle
            let axis = SIMD2(Float(cos(angle)), Float(sin(angle)))
            var light = CloudLight.light(f, map: map, spot: f.spot(0, theme: .cloudDream).spot, power: 1)
            light.center = SIMD4(0.5, 0.5, Float(slot), 1)
            light.contour = SIMD4(axis.x, axis.y, 0, 0.5)
            light.scale = SIMD2(repeating: 0.61)
            func draw(_ power: Float) throws -> [UInt8] {
                light.color.w = power
                return try pixels(sky.device) { sky.draw(f, field: art.field, lights: [light], into: $0) }
            }
            let idle = try draw(0), held = try draw(1)
            var along: Float = 0, across: Float = 0
            var clipped = 0, lit = 0
            for y in -50..<50 {
                for x in -50..<50 {
                    let i = ((height / 2 + y) * width + width / 2 + x) * 4 + 1
                    let gain = Float(held[i]) - Float(idle[i])
                    guard gain > 4 else { continue }
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let u = p.x * axis.x + p.y * axis.y
                    let v = p.y * axis.x - p.x * axis.y
                    along += gain * u * u
                    across += gain * v * v
                    lit += 1
                    if held[i] == 255 { clipped += 1 }
                }
            }
            // Use green for dusk. Red already runs close to white in the base sky.
            // Require a soft footprint at least 1.5 times longer than wide,
            // with less than 5% of the responding area clipped at full green.
            XCTAssertGreaterThan(lit, 500, "Opening \(slot)")
            XCTAssertGreaterThan(along, 2.25 * across, "Opening \(slot)")
            XCTAssertLessThan(clipped * 20, lit, "Opening \(slot)")
        }
    }

    @MainActor func testWideCloudLightFollowsThePaintedFoldDuringPinch() throws {
        let day = try XCTUnwrap(Day("2026-06-24"))
        let timeline = SkyTimeline(days: [day], cloudHours: [day: 17], seed: seed, largeScreen: true)
        let size = CGSize(width: 736, height: 480)
        var f = SkyFrame(size: size, time: 2, timeline: timeline, scroll: 0,
                         level: .home, zoom: 2, focus: 0, swipe: 0, expanded: true)
        let art = try XCTUnwrap(SkyArt(theme: .cloudDream, seed: seed, at: f.worldScroll, largeScreen: true))
        let sky = try XCTUnwrap(art.twilight)
        let map = try XCTUnwrap(art.field.daylight?.map)
        let renderer = SkyRenderer(art: art)
        // The spare channel must never make holes in the non-Metal painting.
        XCTAssertEqual(art.field.image.alphaInfo, .noneSkipLast)
        for zoom: CGFloat in [2, 1.45, 2.18] {
            f.zoom = zoom
            renderer.locate(&f)
            // Without a parent layer the renderer takes its real fallback path.
            let spot = try XCTUnwrap(renderer.draw(f).first)
            let trace = try XCTUnwrap(renderer.visiblePaint[0]?.surface)
            let data = try XCTUnwrap(trace.dataProvider?.data) as Data
            let layers = (renderer.layer.sublayers ?? []).flatMap { $0.sublayers ?? [] }
            let sizeOnScreen = try XCTUnwrap(layers.first { ($0.contents as AnyObject?) === trace }).bounds.size
            let light = CloudLight.light(f, map: map, spot: spot, power: zoom == 2 ? 0 : 1)
            func draw(_ lights: [CloudLight.Opening]) throws -> [UInt8] {
                try pixels(sky.device, size: size) { sky.draw(f, field: art.field, lights: lights, into: $0) }
            }
            let base = try draw([]), lit = try draw([light])
            // Compare the visible change against the fallback at the moving date.
            var changed = 0, onEdge = 0
            for i in stride(from: 0, to: base.count, by: 4) {
                let delta = abs(Int(lit[i]) - Int(base[i])) + abs(Int(lit[i+2]) - Int(base[i+2]))
                guard delta > 18 else { continue }
                changed += 1
                let dx = CGFloat(i / 4 % Int(size.width)) + 0.5 - spot.center.x
                let dy = CGFloat(i / 4 / Int(size.width)) + 0.5 - spot.center.y
                let x = Int((0.5 + dx / sizeOnScreen.width) * CGFloat(trace.width))
                let y = Int((0.5 + dy / sizeOnScreen.height) * CGFloat(trace.height))
                if (0..<trace.width).contains(x), (0..<trace.height).contains(y),
                   data[y * trace.bytesPerRow + x * 4 + 3] > 12 { onEdge += 1 }
            }
            XCTAssertGreaterThan(changed, 100)
            XCTAssertGreaterThan(onEdge, changed * 9 / 10, "云缘与金线分离，缩放 \(zoom)")
        }
    }

    @MainActor func testTwilightUsesTheActualHourAndBrightensOnlyTheOpening() throws {
        let art = try XCTUnwrap(SkyArt(theme: .cloudDream, seed: seed, at: frame(.cloudDream).worldScroll))
        let sky = try XCTUnwrap(art.twilight)
        let map = try XCTUnwrap(art.field.daylight?.map)
        let renderer = SkyRenderer(art: art)
        func paint(_ hour: Int?, _ power: CGFloat = 0) throws -> [UInt8] {
            var f = frame(.cloudDream, hour: hour)
            renderer.locate(&f)
            let mark = f.spot(0, theme: .cloudDream).spot
            let light = CloudLight.light(f, map: map, spot: mark, power: power)
            return try pixels(sky.device) { sky.draw(f, field: art.field, lights: [light], into: $0) }
        }
        let dawn = try paint(7), night = try paint(22), original = try paint(nil)
        let warm = try paint(7, 1), cool = try paint(22, 1)
        let index = frame(.cloudDream).timeline.entries[0].opening
        let tone = CloudOpening.all[map.bank(index / 5).slot(index % 5)].tone
        let hours: [CloudOpening.Tone: Int] = [.dawn: 7, .noon: 12, .dusk: 17, .night: 22]
        XCTAssertTrue(try original == paint(XCTUnwrap(hours[tone])))
        var late = frame(.cloudDream, time: 9)
        renderer.locate(&late)
        let mark = late.spot(0, theme: .cloudDream).spot
        let held = CloudLight.light(late, map: map, spot: mark, power: 1)
        XCTAssertEqual(held.contour.z, 0)
        XCTAssertEqual(held.contour.w, 0.5)
        for z: CGFloat in [1.24, 1.74, 2, 1.74, 1.24] {
            var f = frame(.cloudDream)
            f.zoom = z
            renderer.locate(&f)
            let mark = f.spot(0, theme: .cloudDream).spot
            let opening = CloudLight.light(f, map: map, spot: mark, power: 0)
            XCTAssertEqual(CGFloat(opening.center.x) * f.width, mark.center.x, accuracy: 0.001)
            XCTAssertEqual(CGFloat(opening.center.y) * f.height, mark.center.y, accuracy: 0.001)
        }
        XCTAssertEqual(dawn.prefix(width * 4 * 30), warm.prefix(width * 4 * 30))
        var warmer = 0, cooler = 0, warmGain = 0, coolGain = 0, retained = 0
        for i in stride(from: 0, to: dawn.count, by: 4) {
            // BGRA. Compare the same cloud at dawn and at night, including the lit ridge.
            warmer += Int(dawn[i + 2]) - Int(night[i + 2])
            cooler += Int(night[i]) - Int(dawn[i])
            warmGain += Int(warm[i + 1]) - Int(dawn[i + 1])
            coolGain += Int(cool[i + 1]) - Int(night[i + 1])
            if Int(warm[i + 1]) > Int(dawn[i + 1]) + 4 && Int(cool[i + 1]) > Int(night[i + 1]) + 4 {
                retained += Int(warm[i + 2]) - Int(cool[i + 2]) + Int(cool[i]) - Int(warm[i])
            }
        }
        XCTAssertGreaterThan(warmer, 500)
        XCTAssertGreaterThan(cooler, 500)
        XCTAssertGreaterThan(warmGain, 500)
        XCTAssertGreaterThan(coolGain, 500)
        XCTAssertGreaterThan(retained, 500)
    }

    @MainActor func testDaylightTracksTheFingerWithoutParallax() throws {
        for theme in SkyTheme.allCases where theme.isDaylight {
            try autoreleasepool {
                var f = frame(theme)
                let art = try XCTUnwrap(SkyArt(theme: theme, seed: seed, at: f.worldScroll))
                let renderer = SkyRenderer(art: art)
                f.dragging = true
                let first = try XCTUnwrap(renderer.draw(f).first { $0.index == 0 })
                let field = try XCTUnwrap(renderer.layer.sublayers?.first { $0.bounds.height > f.height })
                let y = field.position.y
                f.scroll += 75 / f.height
                let next = try XCTUnwrap(renderer.draw(f).first { $0.index == 0 })
                XCTAssertEqual(next.center.y - first.center.y, 75, accuracy: 0.01)
                XCTAssertEqual(field.position.y - y, 75, accuracy: 0.01)
                XCTAssertEqual(next.center.x, first.center.x, accuracy: 0.01)
                // A pan intentionally has no read target. The nearest surface must still light up.
                f.motion = false
                f.finger = next.center
                let lights = renderer.draw(f)
                let body = renderer.layer.sublayers?.first { $0.position == next.center }
                let layer = theme == .whiteNebula ? "sky.starlight" : theme.isRiver ? "sky.sunlit" : "sky.rim"
                let lit = try XCTUnwrap(body?.sublayers?.first { $0.name == layer })
                XCTAssertFalse(lit.isHidden)
                XCTAssertGreaterThan(lit.opacity, 0.85)
                XCTAssertNil(f.touched)
                for other in lights where other.distance(to: next.center) > 150 {
                    XCTAssertEqual(f.proximity(to: other), 0)
                }
                XCTAssertEqual(renderer.layer.sublayers?.contains { $0.zPosition > 0 }, theme == .whiteNebula)
            }
        }
    }

    @MainActor func testWhiteDustSettlesThenFadesOnlyAfterLift() throws {
        let art = try XCTUnwrap(SkyArt(theme: .whiteNebula, seed: seed, at: frame(.whiteNebula).worldScroll))
        let renderer = SkyRenderer(art: art)
        let dust = try XCTUnwrap(renderer.layer.sublayers?.first { $0.zPosition > 0 })
        let press = SkyContact(at: .zero, time: 0, scroll: 0)
        func halo(_ time: CGFloat, held: Bool) throws -> Float {
            var f = frame(.whiteNebula, time: time)
            f.constrained = true
            f.dustPhase = press.dustPhase(after: time)
            f.innerLight = held ? press.innerLight(after: time) : 0
            let mark = try XCTUnwrap(renderer.draw(f).first { $0.index == 0 })
            let body = renderer.layer.sublayers?.first { $0.position == mark.center }
            return try XCTUnwrap(body?.sublayers?.first { $0.name == "sky.afterglow" }).opacity
        }
        let rest = try halo(0, held: false)
        let flying = try halo(0.78, held: true)
        let image = try XCTUnwrap(dust.contents as! CGImage?)
        XCTAssertLessThanOrEqual(image.width, 576)
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        var visible = 0
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 0 {
            let alpha = bytes[i + 3]
            guard bytes[i] == alpha, bytes[i + 1] == alpha, bytes[i + 2] == alpha else {
                return XCTFail("Only premultiplied white grains may cover a bright sky")
            }
            visible += 1
        }
        XCTAssertGreaterThan(visible, 1000)
        let held = try halo(3, held: true)
        XCTAssertEqual(try halo(8, held: true), held, accuracy: 0.001)
        XCTAssertNil(dust.contents)
        let fading = try halo(8.15, held: false)
        XCTAssertGreaterThan(flying, rest)
        XCTAssertGreaterThan(held, flying)
        XCTAssertGreaterThan(fading, rest)
        XCTAssertLessThan(fading, held)
        XCTAssertEqual(try halo(12, held: false), rest, accuracy: 0.001)
    }

    func testLegacyLightsMigrateOnceAndFollowVisibleDays() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let root = Sample.root()
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        let day = try XCTUnwrap(Day("2025-12-25"))
        let today = try XCTUnwrap(Day("2026-12-25"))
        let removed = try XCTUnwrap(Day("2025-12-24"))
        let db = try JournalDatabase(folder: root, key: SymmetricKey(size: .bits256))
        try db.put(JournalEntry(day: day, passages: [Sample.note("光")]))
        defaults.set(String(seed, radix: 16), forKey: "personalSkySeed")
        defaults.set([day, removed].map { String($0.lightKey(seed: seed), radix: 16) }, forKey: "riverHighlights")
        defaults.set(today.description, forKey: "revisitOpenedOn")
        db.writesReserved = true
        XCTAssertThrowsError(try db.skyHistory(today: today, defaults: defaults))
        XCTAssertNotNil(defaults.object(forKey: "riverHighlights"))
        XCTAssertNotNil(defaults.object(forKey: "revisitOpenedOn"))
        db.writesReserved = false
        let saved = try db.skyHistory(today: today, defaults: defaults)
        XCTAssertEqual(saved.0, [day])
        XCTAssertEqual(saved.1, today)
        XCTAssertNil(defaults.object(forKey: "riverHighlights"))
        XCTAssertNil(defaults.object(forKey: "revisitOpenedOn"))
        XCTAssertEqual(SkyIdentity.load(from: defaults), seed)
        try db.put(JournalEntry(day: day))
        try db.remember(lights: [day], visit: today)
        try db.put(JournalEntry(day: day, passages: [Sample.note("新篇")]))
        let fresh = try db.skyHistory(today: today, defaults: defaults)
        XCTAssertTrue(fresh.0.isEmpty)
        XCTAssertNil(fresh.1)
    }

    @MainActor func testSettledPearlsStillRespondToTheNextDrag() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        for theme in [SkyTheme.mist, .glass] {
            let history = SkyHistory()
            history.restore(([], nil), from: store, access: try XCTUnwrap(store.media.session.openID))
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: seed, at: frame(theme).worldScroll))
            let renderer = SkyRenderer(art: art)
            func halo(_ time: CGFloat, _ amount: CGFloat, dragging: Bool = false) throws -> Float {
                var f = frame(theme, time: time)
                renderer.locate(&f)
                f.innerLight = amount
                f.dragging = dragging
                if dragging { f.finger = f.spot(0, theme: theme).spot.center }
                let mark = try XCTUnwrap(renderer.draw(f, history: history).first { $0.index == 0 })
                let body = renderer.layer.sublayers?.first { $0.position == mark.center }
                return try XCTUnwrap(body?.sublayers?.first { $0.name == "sky.afterglow" }).opacity
            }
            let rest = try halo(0, 0)
            XCTAssertGreaterThan(try halo(1, 0.7), rest)
            _ = try halo(2, 1, dragging: true)
            XCTAssertTrue(history.lights.isEmpty)
            let settled = try halo(3, 1)
            XCTAssertEqual(history.lights.count, 3)
            renderer.clearDays()
            XCTAssertEqual(try halo(90, 0), settled, accuracy: 0.001)
            XCTAssertGreaterThan(try halo(91, 0, dragging: true), settled)
            history.clear()
            _ = try halo(92, 1)
            XCTAssertTrue(history.lights.isEmpty)
        }
    }

    @MainActor func testBlankHoldGivesEveryCollectedShardTheDirectPressOutline() throws {
        let dates = (0..<6).map { Date(timeIntervalSinceReferenceDate: -86400 * Double($0)) }
        let days = SkyTimeline(dates, seed: seed)
        let art = try XCTUnwrap(SkyArt(theme: .fragments, seed: seed, at: 0.20 - days.last))
        let scene = SkyRenderer(art: art)
        let dust = try XCTUnwrap(scene.layer.sublayers?.first { $0.zPosition > 0 })
        let blank = CGPoint(x: 30, y: height - 60)
        func sample(_ t: CGFloat, _ contact: SkyContact, lifted: Bool = false, scroll: CGFloat = 0.13,
                    pan: Bool = false, zoom: CGFloat = 2) throws -> [Int: Float] {
            var f = SkyFrame(size: CGSize(width: width, height: height), time: t, timeline: days,
                             scroll: scroll, level: .home, zoom: zoom, focus: 0, swipe: 0)
            f.dustPhase = contact.dustPhase(after: t)
            f.dragging = pan
            if !lifted {
                f.finger = contact.point
                f.touched = contact.target
                f.reveal = min(1, max(0, (t - 0.12) * 6))
            }
            var edges = [Int: Float]()
            for spot in scene.draw(f) {
                let body = scene.layer.sublayers?.first { $0.position == spot.center }
                let rim = try XCTUnwrap(body?.sublayers?.first { $0.name == "sky.rim" })
                XCTAssertNotNil(rim.contents)
                edges[spot.index] = rim.isHidden ? 0 : rim.opacity
            }
            return edges
        }
        // Measure a real press before any dust reaches it, independently of the collected outline.
        let start = SkyFrame(size: CGSize(width: width, height: height), time: 0, timeline: days,
                             scroll: 0.13, level: .home, zoom: 2, focus: 0, swipe: 0)
        let marks = scene.draw(start)
        XCTAssertEqual(marks.count, 4)
        let first = try XCTUnwrap(marks.first)
        var direct = SkyContact(at: first.center, time: 0, scroll: start.scroll)
        direct.resolve(marks)
        let reference = try XCTUnwrap(sample(0.75, direct)[first.index])
        XCTAssertEqual(reference, 0.87, accuracy: 0.0001)
        for pan in [true, false] {
            scene.clearDays()
            var hold = SkyContact(at: blank, time: 0, scroll: start.scroll, holdsEmptySpace: true)
            hold.resolve(marks)
            XCTAssertNil(hold.target)
            XCTAssertTrue(try sample(0.2, hold).values.allSatisfy { $0 == 0 })
            _ = try sample(0.8, hold)
            XCTAssertNotNil(dust.contents)
            _ = try sample(1.48, hold)
            for t: CGFloat in [1.9, 12, 13, 27] {
                if t == 12 {
                    hold.move(to: blank, time: 12, home: true)
                    XCTAssertEqual(hold.release, .none)
                }
                let edges = try sample(t, hold, lifted: t > 12, scroll: t == 27 ? 0.29 : start.scroll)
                XCTAssertNil(dust.contents)
                for mark in marks {
                    XCTAssertEqual(try XCTUnwrap(edges[mark.index]), reference, accuracy: 0.0001)
                }
                if t == 27 { XCTAssertEqual(edges[4], 0) }
            }
            let cleared = try sample(28, hold, lifted: true, scroll: 0.29, pan: pan, zoom: pan ? 2 : 1.8)
            XCTAssertFalse(cleared.isEmpty)
            XCTAssertTrue(cleared.values.allSatisfy { $0 == 0 })
        }
        for motion in [true, false] {
            scene.clearDays()
            var f = start
            f.motion = motion
            for power: CGFloat in [0.5, 1] {
                f.innerLight = power
                for spot in scene.draw(f) {
                    let body = scene.layer.sublayers?.first { $0.position == spot.center }
                    let rim = try XCTUnwrap(body?.sublayers?.first { $0.name == "sky.rim" })
                    XCTAssertFalse(rim.isHidden)
                    XCTAssertEqual(rim.opacity, reference * Float(power), accuracy: 0.0001)
                }
                XCTAssertNil(dust.contents)
            }
        }
    }
}
