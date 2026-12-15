import UIKit

struct SkySpot {
    let index: Int
    let center: CGPoint
    let radius: CGFloat

    func distance(to point: CGPoint) -> CGFloat {
        hypot(point.x - center.x, point.y - center.y)
    }
}

struct SkyFrame {
    let size: CGSize
    let time: CGFloat
    let timeline: SkyTimeline
    var scroll: CGFloat
    let level: SkyLevel
    var zoom: CGFloat
    let focus: Int?
    var touched: Int?
    let swipe: CGFloat
    var finger: CGPoint?
    var dustPhase: CGFloat = 0
    var innerLight: CGFloat = 0
    var constrained = false
    var dragging = false
    var reveal: CGFloat = 0
    var motion = true
    var calendarScroll: CGFloat?
    var calendarField: SkyTexture?
    var landings: [Int: CGPoint] = [:]
    var pivot = CGPoint(x: 0.5, y: 0.5)

    static func rate(peak: Float, constrained: Bool, interacting: Bool, zoom: Bool) -> Float {
        if zoom && !constrained { return peak }
        if interacting || zoom { return min(peak, 60) }
        return constrained ? 15 : 30
    }

    var width: CGFloat { size.width }
    var height: CGFloat { size.height }
    var worldScroll: CGFloat { scroll - timeline.last }
    var home: CGFloat { smooth(zoom - 1) }
    var month: CGFloat { smooth(zoom) }
    var lift: CGFloat { zoom > 2 ? 0.43 * tanh((zoom - 2) / 0.43) : 0 }
    var scale: CGFloat { 1 + lift - 0.15 * max(0, 1 - 0.5 * zoom) }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x + (x - pivot.x) * lift) * width, y: (y + (y - pivot.y) * lift) * height)
    }

    func fieldOrigin(_ texture: SkyTexture, at phase: CGFloat) -> CGPoint {
        let center = point(0.5, 0.5)
        let y = center.y + (texture.start + texture.bounded(phase) - 0.5) * height * scale
        return CGPoint(x: center.x - width * scale * SkyArt.coverage / 2, y: y)
    }

    /// A calendar date and its home light follow the same path, including drift.
    /// Faraway days disappear just past the edge instead of racing across many screens.
    func dayCenter(_ index: Int, theme: SkyTheme, slot: Int? = nil) -> CGPoint {
        let target = projected(index, theme: theme).spot.center
        guard home < 1, let focus else { return target }
        let chosen = timeline.entries[focus]
        guard timeline.entries[index].period == chosen.period,
              let days = timeline.byMonth[chosen.period],
              let position = slot ?? days.firstIndex(of: index).map({ days.count - $0 - 1 }) else { return target }
        let day = SkyTimeline.dayPoint(month: chosen.month, index: position, total: days.count)
        let anchor = timeline.monthPoint(chosen.period)
        let factor = 1 + month * 2.34
        let x = mix(anchor.x, 0.5, month) + (day.x - 0.5) * 0.256 * factor
        let y = mix(anchor.y, 0.5, month) + (day.y - 0.5) * 0.171 * factor
        let start = point(mix(x, day.x, month) + swipe, mix(y, day.y, month))
        let endY = min(height * 1.42, max(-height * 0.42, target.y))
        return CGPoint(x: mix(start.x, target.x, home), y: mix(start.y, endY, home))
    }

    // Rendering and hit testing sample the same instant, including a fragment's drift.
    func spot(_ index: Int, theme: SkyTheme) -> (spot: SkySpot, fade: CGFloat) {
        let (target, fade) = projected(index, theme: theme)
        guard home < 1 else { return (target, fade) }
        return (SkySpot(index: index, center: dayCenter(index, theme: theme), radius: target.radius), fade)
    }

    func projected(_ index: Int, theme: SkyTheme) -> (spot: SkySpot, fade: CGFloat) {
        let phase = CGFloat(timeline.rank(index)) * 2.17
        let site = landings[index] ?? timeline.suggested(index, theme: theme)
        let x = site.x
        var y = site.y + worldScroll
        var drift: CGFloat = 0
        if theme.isRiver {
            drift = 0.021 * (sin(time * 0.23 + phase) + 0.32 * cos(time * 0.32 + 2 * phase))
            y += 0.0064 * sin(time * 0.28 + phase) + 0.003 * cos(time * 0.131 + phase)
        } else if theme == .fragments {
            drift = 0.036 * sin(time * 0.19 + phase)
            y += 0.008 * sin(time * 0.26 + phase)
        }
        let fade = smooth((min(y, 1 - y) - 0.035) / 0.076)
        let center = point(0.5, 0.5)
        let position = CGPoint(x: center.x + (x + drift - 0.5) * width * scale,
                               y: center.y + (y - 0.5) * height * scale)
        let spot = SkySpot(index: index, center: position,
                           radius: max(34, width * (theme == .galaxy ? 0.117 : 0.16)))
        return (spot, fade)
    }

    func proximity(to spot: SkySpot) -> CGFloat {
        guard let finger, level == .home else { return 0 }
        return 1 - smooth((spot.distance(to: finger) - 45) / 105)
    }

    func targets(for theme: SkyTheme) -> [SkySpot] {
        guard home > 0 else { return [] }
        return timeline.visible(at: scroll).compactMap { index in
            let value = spot(index, theme: theme)
            return value.fade > 0.17 ? value.spot : nil
        }
    }
}

func smooth(_ t: CGFloat) -> CGFloat {
    let value = min(1, max(0, t))
    return value * value * (3 - 2 * value)
}

private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    a + (b - a) * t
}

private extension CALayer {
    func place(_ center: CGPoint, _ width: CGFloat, _ alpha: CGFloat, _ angle: CGFloat = 0,
               height: CGFloat? = nil) {
        bounds = CGRect(x: 0, y: 0, width: width, height: height ?? width)
        position = center
        opacity = Float(max(0, min(1, alpha)))
        setAffineTransform(CGAffineTransform(rotationAngle: angle))
    }
}

/// Only the incoming and outgoing days have masks. Calendar pieces and falling flecks reuse sprites.
@MainActor
final class SkyRenderer {
    let layer = CALayer()
    private(set) var art: SkyArt
    private let field = CALayer()
    private let previousField = CALayer()
    private let water: WaterSurface?
    private let clouds: CloudSurface?
    private var sites: [Int: CGPoint] = [:]
    private var lightSettled = false
    private let dust = CALayer()
    private var lastDust: CGFloat = 0
    private var grains: [SkyGrain] = []
    private var destinations: [SkyDustAnchor] = []
    private var fieldSeed: UInt32 = 7351
    private let debris: [Mote]
    private let overview = CALayer()
    private let lettering: SkyCalendarInk
    private var globes: [CALayer] = []
    private var count = 0
    private var beacons: [Int: Beacon] = [:]

    init(art: SkyArt) {
        self.art = art
        lettering = SkyCalendarInk(ink: art.marks)
        layer.masksToBounds = true
        let shade: (CGFloat,CGFloat,CGFloat) = switch art.theme {
        case .mist, .glass: (0.606,0.773,0.836)
        case .whiteNebula: (0.888,0.904,0.929)
        case .cloudDream: (0.648,0.783,0.867)
        default: (0.01,0.018,0.036)
        }
        layer.backgroundColor = UIColor(red: shade.0, green: shade.1, blue: shade.2, alpha: 1).cgColor
        for tile in [previousField, field] {
            tile.isOpaque = true
            layer.addSublayer(tile)
        }
        field.contents = art.field.image
        water = art.water.map(WaterSurface.init)
        if let water { layer.addSublayer(water.layer) }
        clouds = art.twilight.map(CloudSurface.init)
        if let clouds { layer.addSublayer(clouds.layer) }
        let total = art.theme.isDaylight ? 0 : art.theme == .fragments ? 172 : 28
        debris = (0..<total).map { Mote($0, art: art) }
        for piece in debris { layer.addSublayer(piece.sprite) }
        if art.theme.collectsDust {
            dust.zPosition = 1
            layer.addSublayer(dust)
        }
        layer.addSublayer(overview)
        overview.addSublayer(lettering.layer)
    }

    /// Run the last part on the compositor so first keyboard layout cannot freeze the sky.
    func approachPage(at pivot: CGPoint?, motion: Bool) {
        let point = pivot ?? .zero
        let x = layer.bounds.width * point.x
        let y = layer.bounds.height * point.y
        let scale: CGFloat = pivot == nil ? 1 : 1.085
        CATransaction.begin()
        CATransaction.setDisableActions(!motion)
        CATransaction.setAnimationDuration(pivot == nil ? 0.21 : 0.71)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.63, 0.3, 1))
        layer.sublayerTransform = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                              tx: (layer.bounds.midX - x) * (scale - 1),
                              ty: (layer.bounds.midY - y) * (scale - 1)))
        layer.opacity = pivot == nil ? 1 : 0.41
        CATransaction.commit()
    }

    func clearDays() {
        for beacon in beacons.values { beacon.body.removeFromSuperlayer() }
        beacons.removeAll(keepingCapacity: true)
        sites.removeAll(keepingCapacity: true)
        clearDust()
    }

    // Every overlapping pixel is identical. Keep the day layers, dust and afterglow
    // alive when extending the same sky. Only a distant jump may need a dissolve.
    func replaceWindow(_ replacement: SkyArt, fade: Bool) {
        guard replacement.seed == art.seed, replacement.theme == art.theme else { return }
        if fade {
            let change = CATransition()
            change.type = .fade
            change.duration = 0.22
            layer.add(change, forKey: "landing")
        }
        art = replacement
        field.contents = art.field.image
    }

    func locate(_ frame: inout SkyFrame) {
        guard frame.home > 0 else { return }
        let visible = frame.timeline.visible(at: frame.scroll)
        for index in sites.keys where !visible.contains(index) { sites[index] = nil }
        for index in visible where sites[index] == nil {
            let proposed = frame.timeline.suggested(index, theme: art.theme, seed: art.seed)
            sites[index] = art.field.landing(proposed, theme: art.theme, freedom: frame.timeline.freedom(index))
        }
        frame.landings = sites
    }

    func draw(_ input: SkyFrame) -> [SkySpot] {
        var frame = input
        if frame.landings.isEmpty { locate(&frame) }
        layer.frame = CGRect(origin: .zero, size: frame.size)
        var spots: [SkySpot] = []
        let visible = frame.timeline.visible(at: frame.scroll)
        // Record only the visible pieces, once, as they reach their hover brightness.
        let lit = art.theme.isRiver && frame.innerLight == 1 && !frame.dragging && frame.zoom == 2
        if lit && !lightSettled {
            let keys = frame.targets(for: art.theme).map {
                frame.timeline.entries[$0.index].lightKey(seed: art.seed)
            }
            SkyCache.keepLights(keys)
        }
        lightSettled = lit
        for (index, beacon) in beacons where !visible.contains(index) {
            beacon.body.removeFromSuperlayer()
            beacons[index] = nil
        }
        let openings = clouds == nil ? [] : frame.targets(for: .cloudDream)
        if let clouds, clouds.draw(frame, field: art.field, spots: openings) {
            for beacon in beacons.values { beacon.body.isHidden = true }
            spots = openings
        } else if frame.home > 0 {
            for index in visible {
                // Locate just offscreen, but cut out the full halo only after
                // the surrounding texture is inside the painting margin.
                if beacons[index] == nil, let location = sites[index] {
                    guard frame.spot(index, theme: art.theme).fade > 0 else { continue }
                    let beacon = Beacon(art: art, index: frame.timeline.rank(index), location: location,
                                        entry: frame.timeline.entries[index])
                    beacons[index] = beacon
                    layer.addSublayer(beacon.body)
                }
                if let spot = beacons[index]?.draw(frame, index: index) {
                    spots.append(spot)
                }
            }
        } else {
            for beacon in beacons.values { beacon.body.isHidden = true }
        }
        if art.theme.collectsDust { drawDust(frame, days: spots) }
        drawField(frame)
        for mote in debris {
            if !mote.star && frame.home == 0 {
                if !mote.sprite.isHidden { mote.sprite.isHidden = true }
                continue
            }
            if mote.sprite.isHidden { mote.sprite.isHidden = false }
            mote.draw(frame, avoiding: spots)
        }
        if frame.level != .home { spots.removeAll(keepingCapacity: true) }
        let previous = count
        count = 0
        if frame.home < 1, let index = frame.focus {
            drawOverview(frame, focal: index, spots: &spots)
        }
        if previous > 0 || count > 0 { lettering.finish() }
        if previous > count {
            for globe in globes[count..<previous] { globe.isHidden = true }
        }
        return spots
    }

    private func clearDust() {
        dust.contents = nil
        grains = []
        destinations = []
    }

    // One field for the whole screen. Capture each destination once and let
    // the landing positions follow their days without reassigning any grain.
    private func drawDust(_ f: SkyFrame, days: [SkySpot]) {
        guard f.motion, !f.dragging, f.zoom == 2, f.dustPhase > 0, f.dustPhase < 1, !days.isEmpty else {
            guard !grains.isEmpty else { return }
            let canFade = f.motion && f.zoom == 2 && !days.isEmpty && f.dragging
            let fade = canFade ? 1 - smooth((f.time - lastDust) / 0.16) : 0
            dust.opacity = Float(fade)
            if fade == 0 { clearDust() }
            return
        }
        let width = min(f.constrained ? 576 : 768, Int(ceil(f.width * 2)))
        let scale = CGFloat(width) / f.width
        let height = min(1800, Int(ceil(f.height * scale)))
        if grains.isEmpty {
            destinations = days.compactMap { beacons[$0.index]?.anchor($0.index, scale: scale) }
            guard !destinations.isEmpty else { return }
            fieldSeed &+= 0x9e3779b9
            let count = f.constrained ? 3584 : 5632
            grains = Array(repeating: SkyGrain(), count: count)
            sky_scatter_dust(&grains, Int32(count), Int32(width), Int32(height),
                             destinations, Int32(destinations.count), fieldSeed)
        } else {
            guard f.time != lastDust || dust.bounds.width != f.width else { return }
            for i in destinations.indices {
                let day = Int(destinations[i].day)
                if let beacon = beacons[day] {
                    destinations[i] = beacon.anchor(day, scale: scale)
                } else {
                    destinations[i].weight = 0
                }
            }
        }
        if art.theme == .whiteNebula {
            // The last grains overlap the luminous core. Hand the light to its
            // rays before the grains can saturate a whole patch of sky.
            let weight = Float(1 - 0.91 * smooth((f.dustPhase - 0.25) / 0.47))
            for i in destinations.indices { destinations[i].weight *= weight }
        }
        let map = SkyTexture(width: width, height: height) { pixels in
            sky_paint_dust(pixels, Int32(width), Int32(height), destinations, Int32(destinations.count),
                           grains, Int32(grains.count), Float(f.dustPhase))
            if art.theme == .whiteNebula {
                sky_white_dust(pixels, Int32(width * height))
            }
        }
        dust.frame = CGRect(x: 0, y: 0, width: f.width, height: CGFloat(height) / scale)
        dust.contents = map?.image
        dust.opacity = 1
        lastDust = f.time
    }

    private func drawField(_ f: SkyFrame) {
        let base: CGFloat = art.theme.isDaylight ? 0.53 : art.theme == .fragments ? 0.56 : 0.33
        let opacity = mix(base + 0.096 * f.month, 1, f.home) * (1 - f.lift * 0.86)
        if let water, layer.superlayer != nil { water.draw(f, art: art) }
        func place(_ layer: CALayer, _ texture: SkyTexture, at phase: CGFloat, alpha: CGFloat) {
            layer.frame = CGRect(origin: f.fieldOrigin(texture, at: phase),
                                 size: CGSize(width: f.width * SkyArt.coverage * f.scale,
                                              height: f.height * texture.length * f.scale))
            layer.opacity = Float(alpha)
        }
        // A month can be years from the point where the pinch began.
        if let old = f.calendarScroll, old != f.scroll, f.home < 1 {
            let source = f.calendarField ?? art.field
            previousField.isHidden = false
            previousField.contents = source.image
            let under = (1 - f.home) * opacity
            place(previousField, source, at: old - f.timeline.last, alpha: under)
            place(field, art.field, at: f.worldScroll, alpha: (opacity - under) / (1 - under))
        } else {
            previousField.isHidden = true
            previousField.contents = nil
            place(field, art.field, at: f.worldScroll, alpha: opacity)
        }
    }

    private func globe(_ image: CGImage, at position: CGPoint, size: CGFloat,
                       alpha: CGFloat, angle: CGFloat, mirror: Bool, aspect: CGFloat) {
        guard alpha > 0.004 else { return }
        if globes.count == count {
            let tile = CALayer()
            tile.minificationFilter = .trilinear
            overview.insertSublayer(tile, below: lettering.layer)
            globes.append(tile)
        }
        let layer = globes[count]
        count += 1
        layer.isHidden = false
        layer.contents = image
        layer.place(position, size, alpha, angle, height: size * aspect)
        if mirror { layer.setAffineTransform(layer.affineTransform().scaledBy(x: -1, y: 1)) }
    }

    private func emblem(_ f: SkyFrame, index: Int, month: Bool, center: CGPoint, size: CGFloat, alpha: CGFloat) {
        guard alpha > 0.004 else { return }
        let date = f.timeline.entries[index]
        let key = month ? SkyIdentity.mix(art.seed ^ UInt64(date.period)) : date.lightKey(seed: art.seed)
        let phase = CGFloat((key >> 14) & 255) * (.pi / 128)
        let offset = Int(SkyIdentity.mix(art.seed ^ UInt64(date.year)) % 6)
        var variant = month ? (date.month + offset) % 6 : Int(key % 6)
        if art.theme == .cloudDream && !month {
            variant = (date.cloudTone == .night ? 0 : 2) + (variant / 3) * 3
        }
        let image = (month ? art.emblems.months : art.emblems.days)[variant]
        let angle: CGFloat = switch art.theme {
        case .cloudDream: month ? 0.23 : 0.36
        case .nebula, .whiteNebula: month ? 0.61 : .pi
        case .galaxy: month ? 0.77 : 0.47
        case .mist: month ? 0.22 : 0.48
        default: month ? 0.74 : 0.46
        }
        let pulse = f.motion ? sin(f.time * 0.71 + phase) * 0.036 : 0
        let broken = art.theme == .fragments || art.theme.isRiver
        let light: CGFloat = month ? (broken ? 0.83 : 0.89) : (broken ? 0.76 : 0.78)
        let intensity = f.touched == index ? 1 : light + pulse
        let mirror = month ? date.month > 6 : (key & 256) != 0
        let breadth = CGFloat((key >> 34) & 255) / 255
        let aspect: CGFloat = month || broken ? 0.73 + 0.39 * breadth : 1
        let extent = size * (month ? 1.11 - 0.145 * breadth : 1.06 - 0.12 * breadth)
        globe(image, at: center, size: extent, alpha: intensity * alpha, angle: angle * cos(phase),
              mirror: mirror, aspect: aspect)
    }

    private func drawOverview(_ f: SkyFrame, focal: Int, spots: inout [SkySpot]) {
        let chosen = f.timeline.entries[focal]
        let anchor = f.timeline.monthPoint(chosen.period)
        let factor = 1 + f.month * 2.34
        let midX = mix(anchor.x, 0.5, f.month) + f.swipe
        let midY = mix(anchor.y, 0.5, f.month)

        if f.month < 1 {
            for period in f.timeline.byYear[chosen.year] ?? [] {
                guard let days = f.timeline.byMonth[period], let index = days.first else { continue }
                let m = period % 100
                let p = f.timeline.monthPoint(period)
                let x = midX + (p.x - anchor.x) * factor
                let y = midY + (p.y - anchor.y) * factor
                let center = f.point(x, y)
                let alpha = 1 - smooth(f.month * (m == chosen.month ? 1 : 1.5))
                let size = (0.309 + 0.016 * sqrt(CGFloat(days.count))) * factor * f.width
                emblem(f, index: index, month: true, center: center, size: size, alpha: alpha)
                lettering.place(SkyTimeline.monthMarks[m - 1], at: center, month: true,
                                 frame: f, touched: f.touched == index)
                if f.level == .year { spots.append(SkySpot(index: index, center: center, radius: f.width * 0.14)) }
            }
        }

        guard f.month > 0 else { return }
        let days = f.timeline.byMonth[chosen.period] ?? []
        let broad = art.theme.isRiver || art.theme == .fragments
        let extent: CGFloat = broad ? 0.61 : 0.695
        let scale = min(0.414, extent / pow(CGFloat(days.count), 0.326))
        for (position, index) in days.reversed().enumerated() {
            let center = f.dayCenter(index, theme: art.theme, slot: position)
            let size = f.width * mix(0.083, scale, f.month) * (1 + f.home * 0.71)
            emblem(f, index: index, month: false, center: center, size: size, alpha: f.month * (1 - f.home))
            lettering.place(SkyTimeline.dayNames[f.timeline.entries[index].day - 1], at: center, month: false,
                             frame: f, touched: f.touched == index, sparse: days.count < 7)
            if f.level == .month {
                spots.append(SkySpot(index: index, center: center, radius: min(50, max(26, size * 0.41))))
            }
        }
    }
}

/// Each layer follows one staggered slot. Its signed row and lane determine the
/// entire appearance, so scrolling back needs neither a history nor a random stream.
@MainActor
private final class Mote {
    let sprite = CALayer()
    let star: Bool
    private let atlas: [CGImage]
    private let sky: UInt64
    private let lane: UInt64
    private let count: Int
    private let slot: CGFloat
    private let rate: CGFloat
    private let handoff: CGFloat
    private static let span: CGFloat = 1.16

    private var row: Int64?
    private var u: CGFloat = 0
    private var jitter: CGFloat = 0
    private var depth: CGFloat = 0
    private var size: CGFloat = 0
    private var phase: CGFloat = 0
    private var glint: CGFloat = 0

    private static func unit(_ key: UInt64) -> CGFloat {
        CGFloat(SkyIdentity.mix(key) >> 11) * 0x1p-53
    }

    init(_ index: Int, art: SkyArt) {
        let salt: UInt64 = switch art.theme {
        case .galaxy: 0x9ad2c7b526b08043
        case .nebula: 0x726694b3cf683d01
        case .fragments: 0xb2edc123f078e24b
        case .glass, .mist, .whiteNebula, .cloudDream: 0x91d5794f23497b2a
        }
        sky = art.seed ^ salt
        lane = SkyIdentity.mix(sky &+ UInt64(index))
        star = index < 28
        atlas = star ? art.stars : art.chips
        handoff = 0.21 + 0.58 * Self.unit(lane &+ 1)
        if star {
            count = 28
            slot = Self.unit(lane &+ 2)
            rate = 0.56 + 0.62 * Self.unit(lane &+ 3)
        } else {
            let (start, total) = index < 47 ? (28, 19) : index < 91 ? (47, 44) : (91, 81)
            count = total
            slot = (CGFloat(index - start) + 0.5) / CGFloat(total) + Self.unit(sky ^ UInt64(total))
            rate = 1
            sprite.minificationFilter = .trilinear
        }
    }

    // Neighbouring fragments share a loose bias, continuous across row boundaries.
    private func bias(_ y: CGFloat, key: UInt64) -> CGFloat {
        let base = floor(y)
        let a = key &+ UInt64(bitPattern: Int64(base))
        return 2 * mix(Self.unit(a), Self.unit(a &+ 1), smooth(y - base)) - 1
    }

    private func enter(_ next: Int64) {
        row = next
        let key = SkyIdentity.mix(lane ^ SkyIdentity.mix(UInt64(bitPattern: next)))
        phase = 2 * .pi * Self.unit(key)
        glint = 2 * .pi * Self.unit(key &+ 1)
        depth = Self.unit(key &+ 2)
        jitter = (Self.unit(key &+ 3) - 0.5) * 0.76 * Self.span / CGFloat(count)
        sprite.contents = atlas[Int(SkyIdentity.mix(key &+ 4) % UInt64(atlas.count))]
        if star {
            // Keep faster lanes nearer. Reflect the variation at either depth limit.
            let plane = (rate - 0.56) / 0.62 + 0.6 * (depth - 0.5)
            depth = 1 - abs(1 - abs(plane))
            u = 0.08 + 0.84 * Self.unit(key &+ 5)
            size = 0.03 + 0.049 * depth
        } else {
            let world = (slot - CGFloat(next)) * Self.span + jitter
            let drift = 0.16 * bias(world * 2.7, key: sky) + 0.075 * bias(world * 5.1, key: ~sky)
            let x = drift + (Self.unit(key &+ 5) + Self.unit(key &+ 6) - 1) * 0.49
            // Reflect outliers instead of stacking them along two hard margins.
            u = 0.5 + (x > 0.39 ? 0.78 - x : x < -0.39 ? -0.78 - x : x)
            let r = Self.unit(key &+ 7)
            size = count == 19 ? 0.077 + 0.064 * r * r : count == 44 ? 0.034 + 0.042 * r : 0.012 + 0.021 * r
        }
    }

    func draw(_ f: SkyFrame, avoiding days: [SkySpot]) {
        let home = f.home
        var travel = f.worldScroll * rate
        var visibility: CGFloat = 1
        if star, home < 1, let old = f.calendarScroll, old != f.scroll {
            let delta = (f.scroll - old) * rate
            if abs(delta) <= 0.17 {
                travel = (old - f.timeline.last) * rate + delta * home
            } else {
                // Distant dates trade places in darkness, a few stars at a time.
                let step: CGFloat = delta > 0 ? 0.08 : -0.08
                travel = home < handoff ? (old - f.timeline.last) * rate + step * home : travel - step * (1 - home)
                visibility = smooth((abs(home - handoff) - 0.035) / 0.17)
            }
        }
        let cursor = slot + travel / Self.span
        let base = floor(cursor)
        let next = Int64(base)
        if row != next { enter(next) }
        let y0 = (cursor - base - 0.5) * Self.span
        let wave = phase + f.time * (0.12 + 0.17 * depth)
        let y = y0 + jitter + (star ? 0 : 0.016 * sin(wave * 0.83))
        let x = u + 0.035 * cos(wave * 0.77)
        let distance = 1 - (0.14 + 0.19 * depth) * (1 - 0.37 * f.month - 0.63 * home)
        // Preserve parallax in the middle, but never compress a recycling edge
        // back into the visible year or month. Even the widest chip fades first.
        let vertical = mix(distance, 1, min(1, y * y / (0.53 * 0.53)))
        let center = f.point(mix(0.5, x, distance), 0.5 + y * vertical)
        var opacity = star ? 0.63 + home * 0.2 : (0.49 + depth * 0.39) * home
        opacity *= visibility * smooth((0.5 * Self.span - abs(y0)) / 0.038)
        if !star {
            for day in days where abs(day.center.y - center.y) < f.width * 0.22 &&
                                  abs(day.center.x - center.x) < f.width * 0.22 {
                let d = day.distance(to: center) / f.width
                let edge = min(day.center.y, f.height - day.center.y) / f.height
                let clear = smooth((d - 0.082 - size * 0.29) / 0.087)
                opacity *= mix(1, clear, smooth((edge - 0.056) / 0.052))
            }
        }
        let shine = 0.78 + 0.22 * sin(wave * 1.84 + glint)
        sprite.place(center, f.width * size * distance * f.scale, shine * opacity * (1 - f.lift),
                     star ? 0 : phase + 0.53 * sin(wave))
    }
}

/// The nebula's illuminated shape is cut from that exact patch of cloud.
/// Only the light travels. The field and mask always share the same scroll offset.
@MainActor
private final class Beacon {
    let body = CALayer()
    private let core = CALayer()
    private let glow = CAGradientLayer()
    private let theme: SkyTheme
    private let angle: CGFloat
    private var touch: CGFloat = 0
    private var guideLight: CGFloat = 0
    private var previous: CGFloat?
    private let rim = CALayer()
    private static let focusedEdge: CGFloat = 0.87
    private let haze = CALayer()
    private let surface: CGImage?
    private let variant: Int
    private var radiance: CGFloat = 0
    private let glint: CAGradientLayer?
    let riverKey: UInt64?

    init(art: SkyArt, index: Int, location: CGPoint, entry: SkyTimeline.Entry) {
        riverKey = art.theme.isRiver ? entry.lightKey(seed: art.seed) : nil
        glint = art.theme.isRiver || art.theme == .whiteNebula ? CAGradientLayer() : nil
        theme = art.theme
        if art.theme.isRiver {
            variant = SkyIdentity.riverSlot(index, seed: art.seed)
        } else {
            let count = max(1, art.chips.count)
            let order = SkyIdentity.mix(art.seed &+ UInt64(index / count))
            variant = (index + Int(order % UInt64(count))) % count
        }
        angle = art.theme == .fragments ? sin(CGFloat(index) * 2.39 + 0.35) * 1.1
                                         : sin(CGFloat(index) * 6.89 + 1.1) * 0.78
        haze.isHidden = true
        haze.name = "sky.afterglow"
        rim.name = "sky.rim"
        body.addSublayer(haze)
        body.addSublayer(core)
        body.addSublayer(glow)
        body.addSublayer(rim)
        switch theme {
        case .nebula, .cloudDream:
            let mask = CALayer()
            surface = art.field.glowMask(position: location, angle: angle, seed: index)
            mask.contents = surface
            glow.mask = mask
            if theme == .cloudDream {
                // Without a drawable, let the trace carry the light. A moving
                // white stop would put a separate bright spot under the cloud.
                let color = entry.cloudTone.colors.0 / 255
                glow.backgroundColor = UIColor(red: CGFloat(color.x), green: CGFloat(color.y),
                                               blue: CGFloat(color.z), alpha: 0.74).cgColor
            } else {
                let pearl = UIColor(red: 0.9, green: 0.95, blue: 1, alpha: 1)
                let amber = UIColor(red: 1, green: 0.87, blue: 0.66, alpha: 1)
                let hue = index.isMultiple(of: 3) ? amber : pearl
                glow.colors = [hue.withAlphaComponent(0.49).cgColor, hue.cgColor, UIColor.white.cgColor,
                               hue.cgColor, hue.withAlphaComponent(0.49).cgColor]
                glow.locations = [0, 0.35, 0.5, 0.65, 1]
            }
        case .galaxy:
            surface = art.stars[index % 2]
            glow.contents = art.stars[(index + 1) % 2]
        case .fragments:
            surface = art.chips[index % art.chips.count]
            glow.contents = art.stars[index % 2]
        case .whiteNebula:
            surface = art.chips[variant]
            glow.contents = surface
            if let glint {
                glint.name = "sky.starlight"
                glint.opacity = 0
                glint.type = .radial
                glint.startPoint = CGPoint(x: 0.5, y: 0.5)
                glint.endPoint = CGPoint(x: 1, y: 1)
                glint.colors = [1, 0.76, 0.36, 0.10, 0].map { UIColor(white: 1, alpha: $0).cgColor }
                glint.locations = [0, 0.09, 0.28, 0.58, 1]
                body.addSublayer(glint)
            }
        case .glass, .mist:
            surface = art.chips[variant]
            glow.contents = art.sunlit[variant]
            glow.name = "sky.sunlit"
            if let glint {
                let mask = CALayer()
                mask.contents = surface
                glint.mask = mask
                glint.colors = [UIColor.clear.cgColor,
                                UIColor(red: 1, green: 0.97, blue: 0.84, alpha: 0.72).cgColor,
                                UIColor.white.cgColor,
                                UIColor(red: 1, green: 0.96, blue: 0.80, alpha: 0.58).cgColor,
                                UIColor.clear.cgColor]
                glint.locations = [0, 0.29, 0.49, 0.74, 1]
                body.insertSublayer(glint, below: rim)
            }
            core.shadowColor = UIColor(red: 0.68, green: 0.45, blue: 0.20, alpha: 1).cgColor
            core.shadowOpacity = 0.14
            core.shadowOffset = CGSize(width: 0, height: 2)
            core.shadowRadius = 5
        }
        core.contents = surface
        if let surface {
            let kind = (theme == .nebula || theme == .cloudDream) ? SkyCloudEdge
                : (theme == .galaxy || theme == .whiteNebula) ? SkyRayEdge : SkyFacetEdge
            rim.contents = SkyTexture.rim(surface, stamp: kind)
        }
    }

    func anchor(_ index: Int, scale: CGFloat) -> SkyDustAnchor {
        let direction = (theme == .fragments || theme.isRiver) ? atan2(core.transform.m12, core.transform.m11) : angle
        return SkyDustAnchor(x: Float(body.position.x * scale), y: Float(body.position.y * scale),
                             angle: Float(direction), weight: body.opacity, day: UInt32(index))
    }

    func draw(_ f: SkyFrame, index: Int) -> SkySpot? {
        body.isHidden = false
        let phase = CGFloat(f.timeline.rank(index)) * 2.17
        let size = f.scale * f.width * mix(0.46, 1, f.home)
        let (spot, fade) = f.spot(index, theme: theme)
        let focus = f.touched == index && f.level == .home
        let dt = max(0, f.time - (previous ?? f.time))
        previous = f.time
        let response = f.motion ? 1 - exp(-dt * 16) : 1
        // A press reveals every visible entry. A moving thumb only catches
        // the nearest contours, leaving the world and the landing points fixed.
        body.position = spot.center
        body.opacity = Float(fade * f.home * (1 - f.lift * 0.86))
        let nearby = f.proximity(to: spot)
        let reach = f.dragging && theme.isDaylight ? Self.focusedEdge : 0.58
        let edge = focus ? Self.focusedEdge : reach * nearby
        touch = mix(touch, edge, response)
        if touch < 0.004 { touch = 0 }
        let hint = f.level == .home && !f.dragging ? f.reveal : 0
        guideLight = mix(guideLight, hint * (0.40 + 0.16 * nearby), response)
        let held = riverKey.map(SkyCache.brightRiverDays.contains) ?? false
        let hover = held ? Self.focusedEdge : max(touch, f.dragging ? 0 : Self.focusedEdge * f.innerLight)
        let peak = max(hover / Self.focusedEdge, guideLight * 0.50)
        // A remembered pearl keeps its face lit. Its edge can still answer a passing finger.
        let accent = theme.isRiver ? touch / Self.focusedEdge : 0
        let edgeLight: CGFloat
        var starlight: CGFloat = 0
        if theme == .whiteNebula {
            let flight = f.dustPhase < 1 ? smooth(f.dustPhase / 0.42) : 0
            let press = f.dragging ? 0 : max(f.innerLight, flight, guideLight * 0.65)
            let linger = f.motion ? CGFloat(glint?.opacity ?? 0) * exp(-dt * (f.dragging ? 12 : 3.6)) : 0
            if f.zoom == 2 {
                starlight = max(f.dragging ? touch / Self.focusedEdge : 0.48 * touch, press, linger)
                if starlight < 0.002 { starlight = 0 }
            }
            radiance = f.zoom == 2 ? 0.84 + 0.16 * starlight : 0
            edgeLight = 0.87 + 0.13 * max(starlight, touch)
        } else if theme.isDaylight {
            // Only the material itself brightens. Nothing is emitted into open space.
            let warm = 0.19 + 0.05 * sin(f.time * 0.89 + phase)
            if f.zoom == 2 && fade > 0.17 {
                let intensity = warm + peak * (0.84 - warm) + 0.16 * accent
                radiance = f.motion ? max(intensity, radiance * exp(-dt * 4.5)) : intensity
            } else { radiance = 0 }
            edgeLight = theme.isRiver ? 0.78 * hover + 0.32 * accent : hover
        } else {
            edgeLight = max(touch, illuminate(f, visible: fade > 0.17, dt: dt))
        }
        let light = max(guideLight, 0.89 * radiance)
        let drift = 1 - smooth(radiance / 0.74)
        let flux = sin(f.time * 0.91 + phase) * drift

        switch theme {
        case .nebula, .cloudDream:
            let width = size * 0.52
            let height = width * f.height / f.width / 2.0625
            core.place(.zero, width, 0.27 + 0.055 * flux + 0.39 * light, height: height)
            glow.place(.zero, width, 0.86 + 0.115 * flux + 0.23 * light, height: height)
            glow.mask?.frame = glow.bounds
            if theme == .nebula {
                let u = cos(angle), v = sin(angle)
                let mid = 0.5 + 0.21 * sin(f.time * 0.92 + phase) * drift
                glow.startPoint = CGPoint(x: mid - 0.29 * u, y: 0.5 - 0.29 * v)
                glow.endPoint = CGPoint(x: mid + 0.29 * u, y: 0.5 + 0.29 * v)
            }
        case .galaxy:
            core.place(.zero, size * 0.37, 0.96 + 0.04 * flux + 0.04 * light)
            glow.place(.zero, size * 0.22, 0.66 + 0.13 * flux + 0.32 * light, -0.64)
        case .fragments:
            let shape = 0.387 + 0.094 * cos(phase * 5.11)
            let tilt = -angle - 0.17 + 0.11 * sin(f.time * 0.22 + phase)
            core.place(.zero, size * shape, 0.98, tilt)
            let spot = CGPoint(x: cos(tilt) * size * shape * 0.137 * flux, y: sin(tilt) * size * shape * 0.137 * flux)
            glow.place(spot, size * 0.15, 0.49 + 0.21 * flux + 0.43 * light)
        case .whiteNebula:
            let slot = variant
            let shapes: [CGFloat] = [0.78, 1.18, 0.92, 1.02, 0.72, 1.1]
            let tilt: [CGFloat] = [-0.155, 0.873, -0.023, 0.252, 0.053, -1.367]
            let width = size * 0.3686 * shapes[slot]
            core.place(.zero, width, 0.94 + 0.06 * flux + 0.08 * light, tilt[slot])
            // The core is nearly white already. Extend its own fine rays and
            // bring white light into the surrounding gold without lifting the sky.
            glow.place(.zero, width * (0.84 + 1.08 * starlight),
                       0.18 + 0.11 * flux + 0.68 * light + 0.21 * starlight, tilt[slot])
            glint?.place(.zero, width * (0.64 + 0.62 * starlight), starlight)
        case .glass, .mist:
            let shapes: [CGFloat] = [1, 0.72, 1.23, 0.76, 1.04, 0.85, 0.97, 0.81, 1.07]
            let tilts: [CGFloat] = [-0.6, 0.77, -0.84, 0.56, 0.11, 1.02, -0.35, 0.68, -0.69]
            let slot = variant
            let tilt = tilts[slot] + 0.1365 * sin(f.time * 0.212 + phase)
            let side = size * 0.3143 * shapes[slot]
            core.place(.zero, side, 1, tilt)
            glow.place(.zero, side, mix(0.24 + 0.055 * flux, 1, peak), tilt)
            if let glint {
                glint.place(.zero, side, 0.35 + 0.37 * peak + 0.28 * accent, tilt)
                glint.mask?.frame = glint.bounds
                let x = 0.5 + 0.19 * sin(phase + f.time * 0.48) * (1 - peak)
                let span = 0.25 + 0.35 * accent
                glint.startPoint = CGPoint(x: x - span, y: 0.37)
                glint.endPoint = CGPoint(x: x + span, y: 0.63)
            }
        }
        haze.isHidden = radiance == 0
        if !haze.isHidden, let surface {
            let star = theme == .galaxy || theme == .whiteNebula
            if haze.contents == nil {
                haze.contents = star ? SkyArt.halo : SkyTexture.afterglow(surface, warm: f.timeline.rank(index).isMultiple(of: 3),
                                                                             sunlight: theme.isDaylight)
            }
            let spread: CGFloat = star ? 1.24 + 0.46 * starlight : 1.5 + 0.24 * accent
            let power: CGFloat = star ? 0.38 + 0.24 * starlight : 0.84 + 0.16 * accent
            haze.place(.zero, core.bounds.width * spread, power * radiance, height: core.bounds.height * spread)
            haze.transform = core.transform
        }
        rim.isHidden = edgeLight == 0
        if !rim.isHidden {
            rim.bounds = core.bounds
            rim.position = core.position
            rim.transform = core.transform
            rim.opacity = Float(min(1, edgeLight))
        }
        return fade > 0.17 ? spot : nil
    }

    // A short glint settles into steady light on the existing mask. A day
    // drifting in after the flight never inherits another entry's light.
    private func illuminate(_ f: SkyFrame, visible: Bool, dt: CGFloat) -> CGFloat {
        let p = f.dragging ? 0 : f.dustPhase
        guard f.zoom == 2, visible, surface != nil else {
            radiance = 0
            return 0
        }
        // The outline also works without particles or a running display link.
        let quiet = theme == .fragments && !f.dragging ? f.innerLight : 0
        guard f.motion else {
            radiance = 0
            return Self.focusedEdge * quiet
        }
        let steady: CGFloat = 0.78
        if quiet > 0 {
            if quiet < 1 || radiance > 0 { radiance = quiet * steady }
            return Self.focusedEdge * radiance / steady
        }
        guard radiance > 0 || (p > 0.43 && p < 1) else { return 0 }
        let flash = smooth((p - 0.49) / 0.23) * smooth((0.98 - p) / 0.23)
        let settled = smooth((p - 0.43) / 0.35) * (steady + (1 - steady) * flash)
        radiance = max(settled, radiance * exp(-dt * 16))
        if radiance < 0.003 { radiance = 0 }
        // The flare passes. A collected shard keeps exactly the outline of a direct hold.
        if theme == .fragments {
            return Self.focusedEdge * min(1, radiance / steady) + (1 - Self.focusedEdge) * flash
        }
        return theme == .galaxy ? 0.30 * flash + 0.16 * radiance : 0.74 * flash + 0.41 * radiance
    }
}
