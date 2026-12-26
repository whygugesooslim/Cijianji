import Foundation
import QuartzCore

extension CALayer {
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
    var backedUp: Bool { water?.backedUp == true || clouds?.backedUp == true }
    private var sites: [Int: CGPoint] = [:]
    private var lightSettled = false
    private let dust = CALayer()
    private(set) var dustBuffers: DustBuffers?
    private var lastDust: CGFloat = 0
    private var grains: [SkyGrain] = []
    private var dustMask: [UInt64] = []
    private var destinations: [SkyDustAnchor] = []
    private var fieldSeed: UInt32 = 7351
    private let debris: [Mote]
    private let overview = CALayer()
    private let lettering: SkyCalendarInk
    private var globes: [CALayer] = []
    private weak var lifted: CALayer?
    private var count = 0
    private var beacons: [Int: Beacon] = [:]
    private var prepared: [Int: SkyBeaconPaint] = [:]
    private var destination: Range<Int>?
    private(set) var preparation: Task<Void, Never>?
    private(set) var lighting: Task<Void, Never>?

    var visiblePaint: [Int: SkyBeaconPaint] { beacons.mapValues(\.paint) }

    init(art: SkyArt, prepared: [Int: SkyBeaconPaint] = [:]) {
        self.art = art
        self.prepared = prepared
        lettering = SkyCalendarInk(ink: art.marks)
        layer.masksToBounds = true
        let shade: (CGFloat,CGFloat,CGFloat) = switch art.theme {
        case .mist, .glass: (0.606,0.773,0.836)
        case .whiteNebula: art.field.daylight?.firstLight == true ? (0.946,0.925,0.875) : (0.888,0.904,0.929)
        case .cloudDream: (0.648,0.783,0.867)
        default: (0.01,0.018,0.036)
        }
        layer.backgroundColor = SkyColor(red: shade.0, green: shade.1, blue: shade.2, alpha: 1).cgColor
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

    /// Keep the pinch moving on the compositor. Let the ready page do the
    /// dissolve, so a slow first layout never fades the sky to bare paper.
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
        CATransaction.commit()
    }

    // The selected light stays at its painted centre. Clear the old lettering
    // first so it never competes with the incoming reader's date or body.
    static let dayOpening: TimeInterval = 0.96
    static let quietOpening: TimeInterval = 0.16
    static let pageReturn: TimeInterval = 0.38
    static let labelExit = 0.24
    static let inkExit = 0.44

    // Start with the tap. This animates just the existing sprite while a cold
    // reader lays out. A cancelled or failed read settles naturally in place.
    func liftDay(_ spot: SkySpot) {
        guard let tile = globes.prefix(count).first(where: { spot.distance(to: $0.position) < 1 }) else { return }
        cancelLift()
        lifted = tile
        let size = tile.bounds.size
        let lift = CAKeyframeAnimation(keyPath: "bounds.size")
        lift.values = [size, CGSize(width: size.width * 1.25, height: size.height * 1.25), size]
        lift.keyTimes = [0, 0.52, 1]
        lift.duration = Self.dayOpening
        lift.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.25, 0.2, 0.48, 1),
                                CAMediaTimingFunction(name: .easeInEaseOut)]
        tile.add(lift, forKey: "liftDay")
    }

    func cancelLift() {
        lifted?.removeAnimation(forKey: "liftDay")
        lifted = nil
    }

    func openDay(_ spot: SkySpot, controls: CALayer, motion: Bool) {
        guard layer.bounds.width > 0, layer.bounds.height > 0 else { return }
        if motion {
            let pivot = CGPoint(x: spot.center.x / layer.bounds.width, y: spot.center.y / layer.bounds.height)
            approachPage(at: pivot, motion: true)
        }

        func dissolve(_ tile: CALayer, by fraction: Double) {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.duration = motion ? Self.dayOpening : Self.quietOpening
            fade.values = [tile.opacity, 0, 0]
            fade.keyTimes = [0, NSNumber(value: fraction), 1]
            fade.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
            tile.add(fade, forKey: "openDay")
        }
        dissolve(controls, by: Self.labelExit)
        dissolve(lettering.layer, by: Self.labelExit)
        for tile in globes.prefix(count) {
            dissolve(tile, by: motion && spot.distance(to: tile.position) < 1 ? 0.64 : 0.30)
        }
    }

    func returnToMonth(controls: CALayer) {
        // Paper and sky dissolve together. Let the two headers and close
        // buttons take turns within that same transition.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.duration = Self.pageReturn
        fade.values = [0, 0, 1]
        fade.keyTimes = [0, NSNumber(value: Self.inkExit), 1]
        controls.add(fade, forKey: "returnToMonth")
        lettering.layer.add(fade, forKey: "returnToMonth")
    }

    deinit { preparation?.cancel(); lighting?.cancel() }

    func stopPreparing() {
        lighting?.cancel()
        lighting = nil
        preparation?.cancel()
        preparation = nil
        destination = nil
        prepared.removeAll()
    }

    // One bounded destination, never a queue of past drag samples. Metal
    // draws its own cloud openings once attached to the view hierarchy.
    func prepareDays(_ timeline: SkyTimeline, at scroll: CGFloat) {
        let position = scroll - timeline.fieldOrigin
        guard clouds == nil || layer.superlayer == nil, art.field.bounded(position) == position else { return }
        let target = timeline.visible(at: scroll)
        guard target != destination else { return }
        stopPreparing()
        destination = target
        let missing = target.filter { beacons[$0] == nil }
        guard !missing.isEmpty else { return }
        preparation = Task { [weak self, art, prior = beacons.values.map(\.paint)] in
            let result = await Self.paint(missing, in: timeline, art: art, sharing: prior)
            guard !Task.isCancelled, let self, self.art === art else { return }
            prepared = result.filter { beacons[$0.key] == nil }
            preparation = nil
        }
    }

    // A returning reader already has a complete paper on screen. Prepare
    // only missing lights before presenting the first frame on the main actor.
    static func opening(_ timeline: SkyTimeline, at scroll: CGFloat, art: SkyArt,
                        reusing prior: [Int: SkyBeaconPaint]) async -> [Int: SkyBeaconPaint] {
        let target = timeline.visible(at: scroll)
        let kept = prior.filter { index, paint in
            target.contains(index) && paint.rank == timeline.rank(index) && (!art.theme.isRiver || paint.haze != nil)
        }
        let missing = target.filter { kept[$0] == nil }
        if missing.isEmpty { return kept }
        let added = await paint(missing, in: timeline, art: art, sharing: Array(kept.values))
        return kept.merging(added) { first, _ in first }
    }

    @concurrent private static func paint(_ indices: [Int], in timeline: SkyTimeline, art: SkyArt,
                                          sharing prior: [SkyBeaconPaint]) async -> [Int: SkyBeaconPaint] {
        var available = prior
        var result = [Int: SkyBeaconPaint]()
        for index in indices {
            guard !Task.isCancelled else { break }
            let site = art.landing(index, in: timeline)
            let paint = SkyBeaconPaint(art: art, rank: timeline.rank(index), location: site,
                                       sharing: available, ahead: true)
            available.append(paint)
            result[index] = paint
        }
        return result
    }

    func clearDays(reusing visible: Range<Int>? = nil) {
        stopPreparing()
        if let visible { prepared = visiblePaint.filter { visible.contains($0.key) } }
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
        stopPreparing()
        art = replacement
        field.contents = art.field.image
    }

    func locate(_ frame: inout SkyFrame) {
        guard frame.home > 0 else { return }
        let visible = frame.timeline.visible(at: frame.scroll)
        for index in sites.keys where !visible.contains(index) { sites[index] = nil }
        for index in visible where sites[index] == nil {
            if let paint = prepared[index], paint.rank == frame.timeline.rank(index) {
                sites[index] = paint.location
                continue
            }
            sites[index] = art.landing(index, in: frame.timeline)
        }
        frame.landings = sites
        frame.aim(for: art.theme)
    }

    func draw(_ input: SkyFrame, history: SkyHistory? = nil) -> [SkySpot] {
        var frame = input
        if frame.landings.isEmpty { locate(&frame) }
        layer.frame = CGRect(origin: .zero, size: frame.size)
        var spots: [SkySpot] = []
        let visible = frame.timeline.visible(at: frame.scroll)
        let calendar = frame.overview
        // Record only the visible pieces, once, as they reach their hover brightness.
        let lit = art.theme.isRiver && frame.innerLight == 1 && !frame.dragging && frame.zoom == 2
        if art.theme.isRiver, let history {
            if lit && !lightSettled {
                history.keep(frame.targets(for: art.theme).map { frame.timeline.entries[$0.index].civil })
            }
            frame.riverLights = history.lights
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
            let textureBound = art.theme == .nebula || art.theme == .cloudDream
            let unit = textureBound ? frame.projection.canvas.width : frame.projection.lightSize
            let size = frame.scale * unit * mix(0.46, 1, frame.home)
            for index in visible {
                let (spot, fade) = frame.spot(index, theme: art.theme, overview: calendar)
                // A new mask needs the full painting margin. Keep existing lights
                // alive while they fade, even after they stop accepting touches.
                let beacon: Beacon
                if let current = beacons[index] {
                    beacon = current
                } else {
                    guard fade > 0, let location = sites[index] else { continue }
                    let rank = frame.timeline.rank(index)
                    let paint: SkyBeaconPaint
                    if let ready = prepared.removeValue(forKey: index), ready.rank == rank, ready.location == location {
                        paint = ready
                    } else {
                        paint = SkyBeaconPaint(art: art, rank: rank, location: location,
                                               sharing: beacons.values.map(\.paint), ahead: false)
                    }
                    beacon = Beacon(art: art, paint: paint, entry: frame.timeline.entries[index])
                    beacons[index] = beacon
                    layer.addSublayer(beacon.body)
                }
                beacon.draw(frame, spot: spot, fade: fade, size: size)
                if fade > SkySpot.hitThreshold { spots.append(spot) }
            }
        } else {
            for beacon in beacons.values { beacon.body.isHidden = true }
        }
        if art.theme == .nebula || art.theme == .fragments { prepareLights(frame, spots: spots) }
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
        if let calendar { drawOverview(calendar, spots: &spots) }
        if previous > 0 || count > 0 { lettering.finish() }
        if previous > count {
            for globe in globes[count..<previous] { globe.isHidden = true }
        }
        return spots
    }

    // Only the current visible lights, after a sustained press. The flight
    // provides about 0.7 s of lead time. Draw synchronously if a frame jumps
    // straight to illumination, so there is never an incomplete glow.
    private func prepareLights(_ frame: SkyFrame, spots: [SkySpot]) {
        guard frame.motion && !frame.dragging && frame.zoom == 2 && frame.dustPhase < 0.43 &&
              (frame.dustPhase > 0 || (frame.finger != nil && frame.reveal > 0)) else {
            lighting?.cancel()
            lighting = nil
            return
        }
        guard lighting == nil else { return }
        let needed = spots.compactMap { spot -> (Int, SkyBeaconPaint)? in
            guard let beacon = beacons[spot.index], beacon.needsAfterglow else { return nil }
            return (spot.index, beacon.paint)
        }
        guard !needed.isEmpty else { return }
        lighting = Task { [weak self] in
            for (index, paint) in needed {
                let image = await Self.afterglow(paint)
                guard !Task.isCancelled else { return }
                if let image { self?.beacons[index]?.receiveAfterglow(image, for: paint) }
            }
            self?.lighting = nil
        }
    }

    @concurrent private static func afterglow(_ paint: SkyBeaconPaint) async -> CGImage? {
        guard !Task.isCancelled, let surface = paint.surface else { return nil }
        return SkyTexture.afterglow(surface, warm: paint.rank.isMultiple(of: 3))
    }

    private func clearDust() {
        dustBuffers = nil
        dust.contents = nil
        grains = []
        dustMask = []
        destinations = []
    }

    // One field for the whole screen. Capture each destination once and let
    // the landing positions follow their days without reassigning any grain.
    private func drawDust(_ f: SkyFrame, days: [SkySpot]) {
        let wide = f.projection.expanded
        guard f.motion, !f.dragging, f.zoom == 2, f.dustPhase > 0, f.dustPhase < 1, !days.isEmpty else {
            guard !grains.isEmpty else { return }
            let interrupted = f.dragging || (wide && f.dustPhase == 0)
            let canFade = f.motion && f.zoom == 2 && !days.isEmpty && interrupted
            let fade = canFade ? 1 - smooth((f.time - lastDust) / 0.16) : 0
            dust.opacity = Float(fade)
            if fade == 0 { clearDust() }
            return
        }
        let width: Int
        if wide {
            // Size by area, not orientation. A 768-pixel strip would turn a
            // single tap into a visible square on a large Retina display.
            let budget: CGFloat = f.constrained ? 1_200_000 : 2_560_000
            let density = min(2, sqrt(budget / (f.width * f.height)), 2560 / max(f.width, f.height))
            width = max(1, Int(f.width * density))
        } else {
            width = min(f.constrained ? 576 : 768, Int(ceil(f.width * 2)))
        }
        let scale = CGFloat(width) / f.width
        let height = min(wide ? 2560 : 1800, Int(ceil(f.height * scale)))
        if wide && (dust.bounds.width != f.width || abs(dust.bounds.height - f.height) > 1 / scale) {
            clearDust()
        }
        if grains.isEmpty {
            destinations = days.compactMap { beacons[$0.index]?.anchor($0.index, scale: scale) }
            guard !destinations.isEmpty else { return }
            fieldSeed &+= 0x9e3779b9
            let count = wide ? min(f.constrained ? 12_800 : 28_160, max(5_120, Int(f.width * f.height / 34)))
                             : (f.constrained ? 3584 : 5632)
            grains = Array(repeating: SkyGrain(), count: count)
            let scatter = wide ? sky_scatter_wisps : sky_scatter_dust
            scatter(&grains, Int32(count), Int32(width), Int32(height),
                    destinations, Int32(destinations.count), fieldSeed)
        } else if f.time == lastDust && dust.bounds.width == f.width {
            return
        }
        // Scatter uses unattenuated anchors. For painting, take each day's
        // current opacity and hand light to the white core's rays just once.
        let gain: Float = !wide && art.theme == .whiteNebula ? Float(1 - 0.91 * smooth((f.dustPhase - 0.25) / 0.47)) : 1
        for i in destinations.indices {
            let day = Int(destinations[i].day)
            guard let beacon = beacons[day] else {
                destinations[i].weight = 0
                continue
            }
            let anchor = beacon.anchor(day, scale: scale)
            destinations[i] = anchor
            destinations[i].weight = anchor.weight * gain
        }
        lastDust = f.time
        let phase = Float(f.dustPhase)
        dust.frame = CGRect(x: 0, y: 0, width: f.width, height: CGFloat(height) / scale)
        guard sky_dust_can_light(destinations, Int32(destinations.count), grains, Int32(grains.count), phase) != 0 else {
            // Keep the flight so a later visible frame cannot reseed it.
            dust.contents = nil
            dustBuffers = nil
            return
        }
        if dustBuffers == nil { dustBuffers = DustBuffers() }
        let map = SkyTexture(width: width, height: height, dust: dustBuffers) { pixels in
            let w = Int32(width), h = Int32(height)
            if wide {
                sky_paint_wisps(pixels, w, h, destinations, Int32(destinations.count),
                                grains, Int32(grains.count), phase, Float(scale), art.theme == .whiteNebula ? 1 : 0)
            } else if art.theme == .whiteNebula {
                let words = sky_dust_mask_words(w, h)
                if dustMask.count != words { dustMask = .init(repeating: 0, count: Int(words)) }
                sky_paint_white_dust(pixels, w, h, destinations, Int32(destinations.count),
                                     grains, Int32(grains.count), phase, &dustMask, words)
            } else {
                sky_paint_dust(pixels, w, h, destinations, Int32(destinations.count),
                               grains, Int32(grains.count), phase)
            }
        }
        dust.contents = map?.image
        dust.opacity = 1
    }

    private func drawField(_ f: SkyFrame) {
        let base: CGFloat = art.theme.isDaylight ? 0.53 : art.theme == .fragments ? 0.56 : 0.33
        let opacity = mix(base + 0.096 * f.month, 1, f.home) * (1 - f.lift * 0.86)
        if let water, layer.superlayer != nil { water.draw(f, art: art) }
        func place(_ layer: CALayer, _ texture: SkyTexture, at phase: CGFloat, alpha: CGFloat) {
            let canvas = f.projection.canvas
            let size = CGSize(width: canvas.width * SkyArt.coverage * f.scale,
                              height: canvas.height * texture.length * f.scale)
            if f.projection.expanded {
                let y = texture.start + texture.bounded(phase) + texture.length / 2
                layer.bounds = CGRect(origin: .zero, size: size)
                layer.position = f.worldPoint(0.5, y)
                layer.setAffineTransform(CGAffineTransform(rotationAngle: -f.projection.angle))
            } else {
                layer.frame = CGRect(origin: f.fieldOrigin(texture, at: phase), size: size)
            }
            layer.opacity = Float(alpha)
        }
        // A month can be years from the point where the pinch began.
        if let old = f.calendarScroll, old != f.scroll, f.home < 1 {
            let source = f.calendarField ?? art.field
            previousField.isHidden = false
            previousField.contents = source.image
            let under = (1 - f.home) * opacity
            place(previousField, source, at: old - f.timeline.fieldOrigin, alpha: under)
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

    private func emblem(_ f: SkyFrame, index: Int, monthOffset: Int? = nil, angle: CGFloat,
                        center: CGPoint, size: CGFloat, alpha: CGFloat) {
        guard alpha > 0.004 else { return }
        let month = monthOffset != nil
        let date = f.timeline.entries[index]
        let key = month ? SkyIdentity.mix(art.seed ^ UInt64(date.period)) : date.lightKey(seed: art.seed)
        let phase = CGFloat((key >> 14) & 255) * (.pi / 128)
        var variant = monthOffset.map { (date.month + $0) % 6 } ?? Int(key % 6)
        if art.theme == .cloudDream && !month {
            variant = (date.cloudTone == .night ? 0 : 2) + (variant / 3) * 3
        }
        let image = (month ? art.emblems.months : art.emblems.days)[variant]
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

    private func drawOverview(_ calendar: SkyFrame.Overview, spots: inout [SkySpot]) {
        let f = calendar.frame
        let chosen = calendar.chosen
        let angle: (month: CGFloat, day: CGFloat) = switch art.theme {
        case .cloudDream: (0.23, 0.36)
        case .nebula, .whiteNebula: (0.61, .pi)
        case .galaxy: (0.77, 0.47)
        case .mist: (0.22, 0.48)
        case .glass, .fragments: (0.74, 0.46)
        }
        if f.month < 1 {
            let offset = Int(SkyIdentity.mix(art.seed ^ UInt64(chosen.year)) % 6)
            for period in f.timeline.byYear[chosen.year] ?? [] {
                guard let days = f.timeline.byMonth[period], let index = days.first else { continue }
                let m = period % 100
                let center = calendar.monthCenter(period)
                let alpha = 1 - smooth(f.month * (m == chosen.month ? 1 : 1.5))
                let size: CGFloat
                if let grid = calendar.monthGrid {
                    size = min(228, grid.pitch * 1.06) * calendar.factor
                } else {
                    size = (0.309 + 0.016 * sqrt(CGFloat(days.count))) * calendar.factor * f.width
                }
                emblem(f, index: index, monthOffset: offset, angle: angle.month, center: center, size: size, alpha: alpha)
                lettering.place(SkyTimeline.monthMarks[m - 1], at: center, month: true,
                                 frame: f, touched: f.touched == index, pitch: calendar.monthGrid?.pitch)
                let radius = calendar.monthGrid.map { min(72, max(22, $0.pitch * 0.42)) } ?? f.width * 0.14
                if f.level == .year { spots.append(SkySpot(index: index, center: center, radius: radius)) }
            }
        }

        guard f.month > 0 else { return }
        let days = calendar.days
        let broad = art.theme.isRiver || art.theme == .fragments
        let extent: CGFloat = broad ? 0.61 : 0.695
        let scale = min(0.414, extent / pow(CGFloat(days.count), 0.326))
        let size: CGFloat
        if let grid = calendar.dayGrid {
            let full = min(179, grid.pitch * (broad ? 0.99 : 1.13))
            size = full * mix(0.32, 1, f.month) * (1 + f.home * 0.71)
        } else {
            size = f.width * mix(0.083, scale, f.month) * (1 + f.home * 0.71)
        }
        let alpha = f.month * (1 - f.home)
        let radius = calendar.dayGrid.map { min(59, max(22, $0.pitch * 0.42)) } ?? min(50, max(26, size * 0.41))
        for (position, index) in days.reversed().enumerated() {
            let center = calendar.dayCenter(index, theme: art.theme, slot: position)
            emblem(f, index: index, angle: angle.day, center: center, size: size, alpha: alpha)
            lettering.place(SkyTimeline.dayNames[f.timeline.entries[index].day - 1], at: center, month: false,
                             frame: f, touched: f.touched == index, sparse: days.count < 7, pitch: calendar.dayGrid?.pitch)
            if f.level == .month {
                spots.append(SkySpot(index: index, center: center, radius: radius))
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
                travel = (old - f.timeline.fieldOrigin) * rate + delta * home
            } else {
                // Distant dates trade places in darkness, a few stars at a time.
                let step: CGFloat = delta > 0 ? 0.08 : -0.08
                travel = home < handoff ? (old - f.timeline.fieldOrigin) * rate + step * home : travel - step * (1 - home)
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
        let u = mix(0.5, x, distance)
        let center = f.projection.expanded ? f.worldPoint(u, 0.5 + y * vertical) : f.point(u, 0.5 + y * vertical)
        let unit = f.projection.lightSize
        var opacity = star ? 0.63 + home * 0.2 : (0.49 + depth * 0.39) * home
        opacity *= visibility * smooth((0.5 * Self.span - abs(y0)) / 0.038)
        if !star {
            for day in days where abs(day.center.y - center.y) < unit * 0.22 &&
                                  abs(day.center.x - center.x) < unit * 0.22 {
                let d = day.distance(to: center) / unit
                let edge = min(day.center.y, f.height - day.center.y) / f.height
                let clear = smooth((d - 0.082 - size * 0.29) / 0.087)
                opacity *= mix(1, clear, smooth((edge - 0.056) / 0.052))
            }
        }
        let shine = 0.78 + 0.22 * sin(wave * 1.84 + glint)
        sprite.place(center, unit * size * distance * f.scale, shine * opacity * (1 - f.lift),
                     star ? 0 : phase + 0.53 * sin(wave))
    }
}
