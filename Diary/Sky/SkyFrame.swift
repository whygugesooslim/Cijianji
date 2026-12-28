import DiaryDomain
import Foundation
import CoreGraphics

/// Core Animation, Metal, the dates and the paper all share this aperture.
/// A wider window reveals more sky to the sides. Time stays vertical even
/// while a split view crosses the square aspect ratio.
struct SkyProjection {
    let expanded: Bool
    let canvas: CGSize
    let inverse: SIMD4<Float>
    let window: CGSize

    init(_ size: CGSize, expanded: Bool) {
        window = size
        self.expanded = expanded && size.width > 0 && size.height > 0
        guard self.expanded else {
            canvas = size
            inverse = SIMD4(1, 0, 0, 1)
            return
        }
        let w = size.width, h = size.height
        canvas = CGSize(width: max(w, 0.88 * h), height: max(h, 0.70 * w))
        inverse = SIMD4(Float(w / canvas.width), 0, 0, Float(h / canvas.height))
    }

    func vector(x: CGFloat, y: CGFloat) -> CGPoint {
        CGPoint(x: x * canvas.width, y: y * canvas.height)
    }

    func travel(_ distance: CGFloat) -> CGFloat {
        distance / max(1, canvas.height)
    }

    var lightSize: CGFloat { expanded ? min(620, max(288, min(window.width, window.height) * 0.67)) : window.width }
}

/// The book order is unchanged. Short rows share the whole width, and the
/// stagger is limited to the space left over after reserving each touch target.
struct SkyCalendarGrid {
    let count, rows: Int
    let screen: CGSize
    private let box: CGRect
    let pitch: CGFloat

    init(count: Int, size: CGSize, header: CGFloat) {
        self.count = max(1, count)
        screen = size
        let x = min(92, max(6, size.width * 0.055))
        let y = min(size.height * 0.36, max(header, size.height * 0.136))
        let bottom = min(74, max(9, (size.height - 354) * 0.13))
        let w = max(1, size.width - 2 * x), h = max(1, size.height - y - bottom)
        box = CGRect(x: x, y: y, width: w, height: h)
        var best = 1, distance: CGFloat = 0
        for r in 1...self.count {
            let columns = (self.count + r - 1) / r
            let spacing = min(w / CGFloat(columns), h / CGFloat(r))
            if spacing > distance { distance = spacing; best = r }
        }
        rows = best
        pitch = distance
    }

    func point(_ i: Int, month: Int) -> CGPoint {
        let row = ((i + 1) * rows - 1) / count
        let start = row * count / rows
        let columns = (row + 1) * count / rows - start
        let phase = CGFloat(row) * 2.33 + CGFloat(month) * 0.71
        let dx = box.width / CGFloat(columns), dy = box.height / CGFloat(rows)
        let jitter = max(0, min(0.152 * pitch, (pitch - 44) * 0.46))
        let px = box.minX + dx * (CGFloat(i - start) + 0.5)
        let py = box.minY + dy * (CGFloat(row) + 0.5)
        let x = px + jitter * (0.55 * sin(phase) + 0.45 * cos(CGFloat(i) * 4.536 + CGFloat(month) * 8.722))
        let y = py + jitter * (0.72 * sin(CGFloat(i) * 2.711 + phase) + 0.28 * sin(CGFloat(i) * 4.892))
        return CGPoint(x: x / screen.width, y: y / screen.height)
    }
}

struct SkySpot {
    static let hitThreshold: CGFloat = 0.17
    let index: Int
    let center: CGPoint
    let radius: CGFloat

    func distance(to point: CGPoint) -> CGFloat {
        hypot(point.x - center.x, point.y - center.y)
    }
}

/// Two lateral positions are enough to reframe a held sky after rotation.
/// A theme preview need not keep the diary timeline or a second texture.
struct SkyAim: Sendable {
    let first, second, fraction: CGFloat

    init?(timeline: SkyTimeline, at scroll: CGFloat, x: (Int) -> CGFloat) {
        guard let i = timeline.centered(at: scroll) else { return nil }
        first = x(i) - 0.5
        let here = timeline.entries[i].distance
        let j = i + (scroll > here ? 1 : -1)
        if timeline.entries.indices.contains(j) {
            second = x(j) - 0.5
            fraction = smooth((scroll - here) / (timeline.entries[j].distance - here))
        } else {
            second = first
            fraction = 0
        }
    }

    func offset(in projection: SkyProjection, for theme: SkyTheme) -> CGFloat {
        let cross = projection.window.width / projection.canvas.width
        let room = (theme == .whiteNebula ? 0.32 : 0.30) * cross
        let safe = 0.094 + 0.5 * max(0, 1 - cross)
        func shift(_ x: CGFloat) -> CGFloat {
            min(safe, max(-safe, x - min(room, max(-room, x))))
        }
        return mix(shift(first), shift(second), fraction)
    }
}

struct SkyFrame {
    let size: CGSize
    let projection: SkyProjection
    let calendarHeader: CGFloat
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
    private(set) var camera: CGPoint = .zero
    var pivot = CGPoint(x: 0.5, y: 0.5)

    init(size: CGSize, time: CGFloat, timeline: SkyTimeline, scroll: CGFloat, level: SkyLevel,
         zoom: CGFloat, focus: Int?, touched: Int? = nil, swipe: CGFloat, expanded: Bool = false,
         calendarHeader: CGFloat = 104) {
        self.size = size
        self.time = time
        self.timeline = timeline
        self.scroll = scroll
        self.level = level
        self.zoom = zoom
        self.focus = focus
        self.touched = touched
        self.swipe = swipe
        self.calendarHeader = calendarHeader
        projection = SkyProjection(size, expanded: expanded)
    }

    static func rate(peak: Float, constrained: Bool, interacting: Bool, zoom: Bool) -> Float {
        if zoom && !constrained { return peak }
        if interacting || zoom { return min(peak, 60) }
        return constrained ? 15 : 30
    }

    var width: CGFloat { size.width }
    var height: CGFloat { size.height }

    // Bound the entire live surface, in either orientation. Keep the phone's
    // original sampling widths and its low-power path.
    func surfaceSize(phoneWidth: CGFloat) -> CGSize {
        let w: CGFloat
        if projection.expanded {
            let pixels: CGFloat = constrained ? 1_200_000 : 2_560_000
            let scale = min(2, sqrt(pixels / (width * height)), 2560 / max(width, height))
            w = max(1, floor(width * scale))
        } else {
            w = min(constrained ? 576 : phoneWidth, ceil(width * 2))
        }
        return CGSize(width: w, height: ceil(height * w / width))
    }

    var worldScroll: CGFloat { scroll - timeline.fieldOrigin }
    var home: CGFloat { smooth(zoom - 1) }
    var month: CGFloat { smooth(zoom) }
    var lift: CGFloat { zoom > 2 ? 0.43 * tanh((zoom - 2) / 0.43) : 0 }
    var scale: CGFloat { 1 + lift - 0.15 * max(0, 1 - 0.5 * zoom) }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x + (x - pivot.x) * lift) * width, y: (y + (y - pivot.y) * lift) * height)
    }

    /// At a split-screen width, a date near a bank can lie outside the crop.
    /// Move the whole scene just enough to bring it back. Ease between neighbours,
    /// so neither the scroll nor its masks jump as the closest day changes.
    mutating func aim(for theme: SkyTheme) {
        guard projection.expanded, home > 0 else { camera = .zero; return }
        let aim = SkyAim(timeline: timeline, at: scroll) {
            (landings[$0] ?? timeline.suggested($0, theme: theme)).x
        }
        camera = CGPoint(x: (aim?.offset(in: projection, for: theme) ?? 0) * home,
                         y: (timeline.baseline - SkyTimeline.wideHorizon) * home)
    }

    func worldPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let center = point(0.5, 0.5)
        let delta = projection.vector(x: x - 0.5 - camera.x, y: y - 0.5 - camera.y)
        return CGPoint(x: center.x + delta.x * scale, y: center.y + delta.y * scale)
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
            scroll = timeline.fieldOrigin + bounded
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
        let dayGrid, monthGrid: SkyCalendarGrid?
        private let periods: [Int]

        init(_ f: SkyFrame, focus: Int) {
            frame = f
            chosen = f.timeline.entries[focus]
            days = f.timeline.byMonth[chosen.period] ?? []
            periods = f.timeline.byYear[chosen.year] ?? []
            dayGrid = f.projection.expanded ? SkyCalendarGrid(count: days.count, size: f.size, header: f.calendarHeader) : nil
            monthGrid = f.projection.expanded ? SkyCalendarGrid(count: periods.count, size: f.size, header: f.calendarHeader) : nil
            if let monthGrid, let index = periods.firstIndex(of: chosen.period) {
                anchor = monthGrid.point(periods.count - 1 - index, month: 0)
            } else {
                anchor = f.timeline.monthPoint(chosen.period)
            }
            origin = CGPoint(x: mix(anchor.x, 0.5, f.month), y: mix(anchor.y, 0.5, f.month))
            factor = 1 + f.month * 2.34
        }

        func monthCenter(_ period: Int) -> CGPoint {
            let p: CGPoint
            if let monthGrid, let i = periods.firstIndex(of: period) {
                p = monthGrid.point(periods.count - 1 - i, month: 0)
            } else {
                p = frame.timeline.monthPoint(period)
            }
            return frame.point(origin.x + frame.swipe + (p.x - anchor.x) * factor,
                               origin.y + (p.y - anchor.y) * factor)
        }

        func dayCenter(_ index: Int, theme: SkyTheme, slot: Int? = nil, target: CGPoint? = nil) -> CGPoint {
            func destination() -> CGPoint { target ?? frame.projected(index, theme: theme).spot.center }
            guard frame.timeline.entries[index].period == chosen.period,
                  let position = slot ?? days.firstIndex(of: index).map({ days.count - $0 - 1 }) else { return destination() }
            let day = dayGrid?.point(position, month: chosen.month)
                ?? SkyTimeline.dayPoint(month: chosen.month, index: position, total: days.count)
            let x = origin.x + (day.x - 0.5) * 0.256 * factor
            let y = origin.y + (day.y - 0.5) * 0.171 * factor
            let start = frame.point(mix(x, day.x, frame.month) + frame.swipe, mix(y, day.y, frame.month))
            guard frame.home > 0 else { return start }
            // Distant lights disappear just past the edge instead of crossing many screens.
            let end = destination()
            let endY = min(frame.height * 1.42, max(-frame.height * 0.42, end.y))
            let endX = min(frame.width * 1.42, max(-frame.width * 0.42, end.x))
            return CGPoint(x: mix(start.x, endX, frame.home), y: mix(start.y, endY, frame.home))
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
        // A shard drifts by a fraction of the visible width. The sky behind
        // a split window can be several times wider than the touch surface.
        let position = worldPoint(x + drift * CGFloat(projection.inverse.x), y)
        let fade: CGFloat
        let radius: CGFloat
        if projection.expanded {
            let edge = min(position.x, width - position.x, position.y, height - position.y)
            let inset = min(64, min(width, height) * 0.09)
            fade = smooth((edge - 10) / inset) * smooth((min(y, 1 - y) - 0.015) / 0.06)
            radius = min(67, max(44, projection.lightSize * 0.125))
        } else {
            fade = smooth((min(y, 1 - y) - 0.035) / 0.076)
            radius = max(34, width * (theme == .galaxy ? 0.117 : 0.16))
        }
        return (SkySpot(index: index, center: position, radius: radius), fade)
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
