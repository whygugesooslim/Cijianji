import UIKit

struct SkySpot {
    static let hitThreshold: CGFloat = 0.17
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
    var riverLights = Set<Day>()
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

    /// Keep the original month until its new sky arrives. A pan during
    /// the fade may outrun that sky too. In that case finish on its last
    /// covered row so the old window can be released for the next paint.
    mutating func approachHome(from origin: CGFloat, bounded: CGFloat,
                               arrival: inout (time: CGFloat, origin: CGFloat)?) -> Bool {
        calendarScroll = arrival?.origin ?? origin
        guard home > 0 else { return false }
        if bounded != worldScroll {
            if calendarField == nil, scroll != origin || arrival != nil {
                arrival = (time, arrival?.origin ?? origin)
                zoom = 1
                return false
            }
            scroll = timeline.last + bounded
        }
        if let start = arrival {
            let progress = motion ? max(0, (time - start.time) / 0.21) : 1
            if progress >= 1 || zoom <= 1 + progress { arrival = nil }
            else { zoom = 1 + progress }
        }
        return true
    }

    /// Share one month anchor across lettering, day lights and their hit regions.
    struct Overview {
        let frame: SkyFrame
        let chosen: SkyTimeline.Entry
        let days: [Int]
        let factor: CGFloat
        private let anchor, origin: CGPoint

        init(_ f: SkyFrame, focus: Int) {
            frame = f
            chosen = f.timeline.entries[focus]
            days = f.timeline.byMonth[chosen.period] ?? []
            anchor = f.timeline.monthPoint(chosen.period)
            origin = CGPoint(x: mix(anchor.x, 0.5, f.month), y: mix(anchor.y, 0.5, f.month))
            factor = 1 + f.month * 2.34
        }

        func monthCenter(_ period: Int) -> CGPoint {
            let p = frame.timeline.monthPoint(period)
            return frame.point(origin.x + frame.swipe + (p.x - anchor.x) * factor,
                               origin.y + (p.y - anchor.y) * factor)
        }

        func dayCenter(_ index: Int, theme: SkyTheme, slot: Int? = nil, target: CGPoint? = nil) -> CGPoint {
            func destination() -> CGPoint { target ?? frame.projected(index, theme: theme).spot.center }
            guard frame.timeline.entries[index].period == chosen.period,
                  let position = slot ?? days.firstIndex(of: index).map({ days.count - $0 - 1 }) else { return destination() }
            let day = SkyTimeline.dayPoint(month: chosen.month, index: position, total: days.count)
            let x = origin.x + (day.x - 0.5) * 0.256 * factor
            let y = origin.y + (day.y - 0.5) * 0.171 * factor
            let start = frame.point(mix(x, day.x, frame.month) + frame.swipe, mix(y, day.y, frame.month))
            guard frame.home > 0 else { return start }
            // Distant lights disappear just past the edge instead of crossing many screens.
            let end = destination()
            let endY = min(frame.height * 1.42, max(-frame.height * 0.42, end.y))
            return CGPoint(x: mix(start.x, end.x, frame.home), y: mix(start.y, endY, frame.home))
        }
    }

    var overview: Overview? {
        guard home < 1, let focus else { return nil }
        return Overview(self, focus: focus)
    }

    func dayCenter(_ index: Int, theme: SkyTheme, slot: Int? = nil) -> CGPoint {
        overview?.dayCenter(index, theme: theme, slot: slot) ?? projected(index, theme: theme).spot.center
    }

    func spot(_ index: Int, theme: SkyTheme) -> (spot: SkySpot, fade: CGFloat) {
        spot(index, theme: theme, overview: overview)
    }

    // Rendering and hit testing sample the same instant, including a fragment's drift.
    func spot(_ index: Int, theme: SkyTheme, overview: Overview?) -> (spot: SkySpot, fade: CGFloat) {
        let (target, fade) = projected(index, theme: theme)
        guard let overview else { return (target, fade) }
        let center = overview.dayCenter(index, theme: theme, target: target.center)
        return (SkySpot(index: index, center: center, radius: target.radius), fade)
    }

    static func phase(_ rank: Int) -> CGFloat { CGFloat(rank) * 2.17 }

    func projected(_ index: Int, theme: SkyTheme) -> (spot: SkySpot, fade: CGFloat) {
        let phase = Self.phase(timeline.rank(index))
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
        let calendar = overview
        return timeline.visible(at: scroll).compactMap { index in
            let value = spot(index, theme: theme, overview: calendar)
            return value.fade > SkySpot.hitThreshold ? value.spot : nil
        }
    }
}

func smooth(_ t: CGFloat) -> CGFloat {
    let value = min(1, max(0, t))
    return value * value * (3 - 2 * value)
}

func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    a + (b - a) * t
}
