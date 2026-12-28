import DiaryDomain
import Foundation

extension Day {
    func lightKey(seed: UInt64) -> UInt64 { SkyIdentity.mix(seed ^ UInt64((year * 100 + month) * 100 + number)) }
}

enum SkyIdentity {
    static let local = load(from: .standard)

    // Neither an account identifier nor any journal data enters the generator.
    static func load(from defaults: UserDefaults) -> UInt64 {
        let key = "personalSkySeed"
        if let text = defaults.string(forKey: key), let seed = UInt64(text, radix: 16) { return seed }
        let seed = UInt64.random(in: 1...UInt64.max)
        defaults.set(String(seed, radix: 16), forKey: key)
        return seed
    }

    static func mix(_ key: UInt64) -> UInt64 {
        var x = key &+ 0x9e3779b97f4a7c15
        x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
        return x ^ (x >> 31)
    }

    // Each run shows all nine originals. Advancing its starting point by
    // 0...2 keeps every seven consecutive diaries distinct, even across runs.
    static func riverSlot(_ rank: Int, seed: UInt64) -> Int {
        let run = UInt64(rank / 9)
        let base = mix(seed)
        let drift = Int(mix(seed &+ run) & 1) - Int(base & 1)
        return (rank % 9 + Int(base % 9) + Int(run % 9) + drift + 9) % 9
    }
}

enum SkyTheme: String, CaseIterable, Identifiable {
    case mist, glass, whiteNebula, cloudDream, nebula, galaxy, fragments
    var isDaylight: Bool { isRiver || self == .whiteNebula || self == .cloudDream }
    enum Lettering { case moon, pearl }
    var lettering: Lettering { isDaylight ? .pearl : .moon }
    var collectsDust: Bool { !isDaylight || self == .whiteNebula }
    var isRiver: Bool { self == .glass || self == .mist }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mist, .glass: "一川入梦"
        case .whiteNebula: "天光初霁"
        case .cloudDream: "云间朝暮"
        case .nebula: "星海拾遗"
        case .galaxy: "银汉无声"
        case .fragments: "吉光片羽"
        }
    }
}

enum SkyLevel: Int {
    case year, month, home

    var zoom: CGFloat { CGFloat(rawValue) }

    /// A spread that began in an overview always stops at home. Only a new spread can write.
    func magnify(_ scale: CGFloat, from start: CGFloat? = nil) -> CGFloat {
        let end: CGFloat = self == .home ? 3.2 : 2
        return min(end, max(0, (start ?? zoom) + log2(max(0.01, scale)) * 0.84))
    }

    enum Landing: Equatable {
        case level(SkyLevel), write
    }

    func release(at zoom: CGFloat, cancelled: Bool = false) -> Landing {
        if cancelled || abs(zoom - self.zoom) < 0.235 { return .level(self) }
        if self == .home && zoom > 2 { return .write }
        let sign = zoom > self.zoom ? 1 : -1
        let steps = max(1, Int(abs(zoom - self.zoom).rounded()))
        return .level(SkyLevel(rawValue: min(2, max(0, rawValue + sign * steps))) ?? self)
    }
}

/// One per open notebook. The paper can take the whole sky view off screen.
/// Keep only the last screen's light masks, never the backdrop or its layers.
@MainActor final class SkyLayout {
    var camera = SkyCache.initialCamera
    weak var scene: SkyArt?
    private var last: (days: [Day], hours: [Day: Int]?, timeline: SkyTimeline)?
    private weak var backdrop: SkyArt?
    private var lights: [Int: SkyBeaconPaint] = [:]

    func timeline(_ days: [Day], hours: [Day: Int]?) -> SkyTimeline {
        if let last, days == last.days && hours == last.hours { return last.timeline }
        clear()
        let timeline = SkyTimeline(days: days, cloudHours: hours, largeScreen: SkyPlatform.largeScreen)
        last = (days, hours, timeline)
        return timeline
    }

    func remember(_ renderer: SkyRenderer, days: [Day]) {
        guard let last, last.days == days, renderer.art.theme == .nebula || renderer.art.theme.isRiver else { return }
        backdrop = renderer.art
        lights = renderer.visiblePaint
    }

    func takeLights(for art: SkyArt?) -> [Int: SkyBeaconPaint] {
        defer { lights.removeAll(); backdrop = nil }
        return art != nil && art === backdrop ? lights : [:]
    }

    func clear() {
        camera = SkyCache.initialCamera
        scene = nil
        last = nil
        lights.removeAll()
        backdrop = nil
    }
}

/// The civil date survives an insertion or removal anywhere in the timeline.
/// Offsets use screen heights and remain independent of the number of entries.
struct SkyBookmark {
    let day: Day
    let offset: CGFloat
    let time: CGFloat
    var fromMonth = false
    var lightOffset: CGFloat?

    func position(in timeline: SkyTimeline, days: [Day]) -> CGFloat? {
        guard let index = days.firstIndex(of: day), timeline.entries.indices.contains(index) else { return nil }
        return timeline.entries[index].distance + offset
    }
}

/// Vertical travel in screen heights. Lifting at the same point or paging
/// with VoiceOver moves the viewport without contributing a velocity sample.
struct SkyScroll {
    var position: CGFloat = 0
    private var velocity: CGFloat = 0
    private var direction: CGFloat = 1
    var fast: Bool { abs(velocity) > 0.1 }
    // At the speed cap this projects less than the smallest gap between days.
    var ahead: CGFloat { position + velocity * 0.055 }

    mutating func stop() { velocity = 0 }

    mutating func move(to value: CGFloat, in timeline: SkyTimeline, sample: TimeInterval? = nil) {
        let next = timeline.entries.isEmpty ? value : max(-0.32, min(timeline.last + 1.04, value))
        if let sample {
            let speed = (next - position) / max(0.008, sample)
            velocity = max(-1.9, min(1.9, velocity * 0.65 + speed * 0.35))
        }
        position = next
    }

    /// Return true only on the frame that can drop back to the idle refresh rate.
    mutating func advance(_ dt: CGFloat, theme: SkyTheme, in timeline: SkyTimeline) -> Bool {
        let drift: CGFloat = switch theme {
        case .nebula: 0.0044
        case .galaxy: 0.0073
        case .fragments: 0.011
        case .glass, .mist: 0.0085
        case .whiteNebula: 0.0068
        case .cloudDream: 0.0054
        }
        if !timeline.entries.isEmpty {
            if position > timeline.last + 0.17 { direction = -1 }
            if position < -0.18 { direction = 1 }
        }
        let wasFast = fast
        move(to: position + dt * (velocity + direction * drift), in: timeline)
        velocity *= exp(-dt * 4.9)
        return wasFast && !fast
    }
}

/// Distances are measured along the long axis of the original painted strip.
struct SkyTimeline {
    struct Entry {
        let civil: Day
        let instant: Date?
        var date: Date { instant ?? civil.date(in: .gmt) }
        var year: Int { civil.year }
        var month: Int { civil.month }
        var day: Int { civil.number }
        var key: String { civil.description }
        let altitude: CGFloat
        var distance: CGFloat = 0
        var opening = 0
        var cloudTone: CloudOpening.Tone = .noon
        var period: Int { year * 100 + month }
        func lightKey(seed: UInt64) -> UInt64 { civil.lightKey(seed: seed) }
        var spoken: String { "\(year)年\(month)月\(day)日" }
    }

    static let monthNames = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
    static let monthMarks = ["壹", "貳", "參", "肆", "伍", "陸", "柒", "捌", "玖", "拾", "拾壹", "拾貳"]
    static let dayNames = (1...31).map(String.init)
    static let horizon: CGFloat = 0.56
    // Keep today below centre and the first cloud still as a new diary
    // acquires its first entry. Earlier dates extend towards the top.
    static let wideHorizon: CGFloat = 0.60
    private static let spacing: [CGFloat] = [0.152, 0.183, 0.148, 0.201, 0.159, 0.172, 0.193, 0.143]
    let entries: [Entry]
    let periods: [Int]
    let years: [Int]
    let byMonth: [Int: [Int]]
    let byYear: [Int: [Int]]
    private let seed: UInt64
    private let clouds: DaylightMap

    // Keep a diary's civil date stable across time zones.
    init(days: [Day], cloudHours: [Day: Int]? = nil, seed: UInt64 = SkyIdentity.local, largeScreen: Bool = false) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        self.init(days, instants: nil, calendar: calendar, cloudHours: cloudHours, seed: seed, largeScreen: largeScreen)
    }

    init(_ dates: [Date], calendar: Calendar = Calendar(identifier: .gregorian),
         cloudHours: [Day: Int]? = nil, seed: UInt64 = SkyIdentity.local) {
        self.init(dates.map { Day($0, zone: calendar.timeZone) }, instants: dates, calendar: calendar,
                  cloudHours: cloudHours, seed: seed)
    }

    // Gregorian day number for spacing only. The cutover and explicit
    // time-of-day inputs below retain Calendar's historical behavior.
    private static let priorDays = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    private static func ordinal(_ day: Day) -> Int {
        let y = day.year - 1
        let leap = day.year.isMultiple(of: 4) && (!day.year.isMultiple(of: 100) || day.year.isMultiple(of: 400))
        let before = y * 365 + y / 4 - y / 100 + y / 400
        return before + priorDays[day.month - 1] + day.number + (leap && day.month > 2 ? 1 : 0)
    }

    private init(_ days: [Day], instants: [Date]?, calendar: Calendar, cloudHours: [Day: Int]?,
                 seed: UInt64, largeScreen: Bool = false) {
        self.seed = seed
        var records: [Entry] = []
        records.reserveCapacity(days.count)
        var monthMap: [Int: [Int]] = [:]
        var yearMap: [Int: [Int]] = [:]
        // Accumulate in one direction, from the oldest entry. Even a subpixel
        // rounding change at a half-row can shift the brightest ridge sideways.
        var altitude: CGFloat = 0
        var opening = DaylightMap.first
        clouds = DaylightMap(.cloudDream, seed: seed, largeScreen: largeScreen)
        var previous = 0
        for i in days.indices.reversed() {
            let day = days[i], instant = instants?[i]
            let number = Self.ordinal(day)
            if let prior = records.last {
                let gap: Int
                if instants == nil && prior.year > 1582 {
                    gap = number - previous
                } else {
                    let date = instant ?? day.date(in: .gmt)
                    gap = calendar.dateComponents([.day], from: prior.date, to: date).day ?? 1
                }
                guard gap > 0 else { continue }
                if cloudHours != nil {
                    // Skip one opening after a gap of at least three days.
                    opening += gap >= 3 ? 2 : 1
                    altitude = clouds.opening(opening).y - Self.horizon
                } else {
                    let extra = min(0.125, log2(CGFloat(gap)) * 0.037)
                    altitude += Self.spacing[(records.count - 1) % Self.spacing.count] + extra
                }
            }
            previous = number
            var entry = Entry(civil: day, instant: instant, altitude: altitude)
            if let cloudHours {
                entry.opening = opening
                let hour = cloudHours[day]
                entry.cloudTone = hour.map(CloudOpening.Tone.init)
                    ?? CloudOpening.all[clouds.bank(opening / 5).slot(opening % 5)].tone
            }
            records.append(entry)
        }
        records.reverse()
        for i in records.indices {
            let entry = records[i]
            records[i].distance = altitude - entry.altitude
            if monthMap[entry.period] == nil {
                yearMap[entry.year, default: []].append(entry.period)
            }
            monthMap[entry.period, default: []].append(i)
        }
        entries = records
        byMonth = monthMap
        byYear = yearMap
        periods = monthMap.keys.sorted(by: >)
        years = yearMap.keys.sorted(by: >)
    }

    var last: CGFloat { entries.last?.distance ?? 0 }

    // The opening of First Light belongs to this window, not the shared strip.
    // Keep its altitude when newer entries arrive. Inserting older days changes
    // the altitude of the bookmarked day and the opening by the same amount.
    private var openingAltitude: CGFloat?
    var fieldOrigin: CGFloat { last - (openingAltitude ?? 0) }
    private(set) var baseline = SkyTimeline.horizon

    mutating func frameFirstLight(_ enabled: Bool, centered: Bool = true, keeping old: SkyTimeline? = nil,
                                  from before: CGFloat = 0, to after: CGFloat = 0, worldScroll: CGFloat = 0) {
        // Phones keep their seven positions. The wider projection frames its central axis.
        baseline = enabled && centered ? Self.wideHorizon : Self.horizon
        guard enabled else { openingAltitude = nil; return }
        // A selector may already be showing a patch far from the first screen.
        guard let old, let anchor = old.openingAltitude else {
            openingAltitude = last - after + worldScroll
            return
        }
        let shift = (last - after) - (old.last - before)
        // Do not let subtraction noise move an existing light across a pixel row.
        openingAltitude = abs(shift) < 1e-9 ? anchor : anchor + shift
    }

    // Cloud hours change the distance between days. Keep the fraction of
    // the gap, even when the closest day would change in the other layout.
    func matchingScroll(_ position: CGFloat, in previous: SkyTimeline) -> CGFloat {
        guard entries.count == previous.entries.count, !entries.isEmpty else { return position }
        let end = previous.lowerBound(position)
        if end == 0 { return position }
        if end == entries.count { return last + (position - previous.last) }
        let start = previous.entries[end - 1].distance
        let fraction = (position - start) / (previous.entries[end].distance - start)
        return mix(entries[end - 1].distance, entries[end].distance, fraction)
    }

    func bookmark(_ index: Int, at scroll: CGFloat, time: CGFloat, fromMonth: Bool = false) -> SkyBookmark {
        let day = entries[index]
        return SkyBookmark(day: day.civil, offset: scroll - day.distance, time: time, fromMonth: fromMonth,
                           lightOffset: openingAltitude.map { day.altitude - $0 })
    }

    mutating func restoreFirstLight(_ mark: SkyBookmark) {
        guard openingAltitude != nil, let offset = mark.lightOffset, let entry = entries.first(where: { $0.civil == mark.day }) else { return }
        openingAltitude = entry.altitude - offset
    }

    func rank(_ index: Int) -> Int { entries.count - 1 - index }

    // The same seed positions both visible lights and dates entering during a pinch.
    func suggested(_ index: Int, theme: SkyTheme) -> CGPoint {
        let slot = rank(index)
        var x = pointX(theme == .cloudDream ? entries[index].opening : slot, theme: theme)
        if theme == .fragments {
            let detail = SkyIdentity.mix(seed &+ UInt64(slot))
            x += (CGFloat(detail & 1023) / 1023 - 0.5) * 0.098
            if seed & 1 != 0 { x = 1 - x }
        } else if theme.isRiver || theme == .whiteNebula {
            let value = entries[index].lightKey(seed: seed)
            x += (CGFloat(value & 1023) / 1023 - 0.5) * 0.096
            if seed & 1 != 0 { x = 1 - x }
            x = min(0.79, max(0.21, x))
        }
        return CGPoint(x: x, y: baseline + (entries[index].altitude - (openingAltitude ?? 0)))
    }

    func freedom(_ index: Int) -> ClosedRange<CGFloat> {
        func room(_ gap: CGFloat) -> CGFloat { min(0.043, max(0, (gap - 0.108) * 0.5)) }
        let here = entries[index].altitude
        let above = index + 1 < entries.count ? here - entries[index + 1].altitude : 1
        // Use the minimum future distance below, even before that page exists.
        // A close neighbour on one side still leaves the other side available.
        let below = Self.spacing[rank(index) % Self.spacing.count]
        return -room(above)...room(below)
    }

    func focus(_ day: Day?) -> Int? {
        guard !entries.isEmpty else { return nil }
        guard let day else { return 0 }
        return entries.firstIndex(where: { $0.civil == day }) ?? 0
    }

    private func lowerBound(_ value: CGFloat) -> Int {
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].distance < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The seven-slot ceiling applies to interactive days, not decorative dust or the month overview.
    func visible(at scroll: CGFloat) -> Range<Int> {
        let top = baseline + scroll
        let start = lowerBound(top - 1.01)
        let end = min(start + 7, lowerBound(top + 0.01))
        return start..<end
    }

    func centered(at scroll: CGFloat) -> Int? {
        guard !entries.isEmpty else { return nil }
        let i = lowerBound(scroll)
        if i == 0 { return 0 }
        if i == entries.count { return i - 1 }
        return entries[i].distance - scroll < scroll - entries[i - 1].distance ? i : i - 1
    }

    func adjacent(to index: Int, level: SkyLevel, older: Bool) -> Int? {
        guard entries.indices.contains(index), level != .home else { return nil }
        let entry = entries[index]
        let order = level == .month ? periods : years
        guard let i = order.firstIndex(of: level == .month ? entry.period : entry.year) else { return nil }
        let next = i + (older ? 1 : -1)
        guard order.indices.contains(next) else { return nil }
        let period = level == .month ? order[next] : byYear[order[next]]?.first
        return period.flatMap { byMonth[$0]?.first }
    }

    /// A short year uses the available space even when all entries are in winter.
    func monthPoint(_ period: Int) -> CGPoint {
        let months = byYear[period / 100] ?? []
        if months.count < 10, let i = months.firstIndex(of: period) {
            let slot = months.count - 1 - i
            if months.count == 4 {
                return [CGPoint(x: 0.36, y: 0.27), CGPoint(x: 0.742, y: 0.418),
                        CGPoint(x: 0.234, y: 0.602), CGPoint(x: 0.621, y: 0.774)][slot]
            }
            return Self.dayPoint(month: 0, index: slot, total: months.count)
        }
        let loci: [(CGFloat, CGFloat)] = [
            (0.222,0.242), (0.504,0.198), (0.793,0.262), (0.167,0.438),
            (0.405,0.357), (0.688,0.435), (0.333,0.560), (0.532,0.652),
            (0.801,0.608), (0.179,0.774), (0.418,0.848), (0.742,0.800)
        ]
        let pair = loci[period % 100 - 1]
        return CGPoint(x: pair.0, y: pair.1)
    }

    /// Stagger short rows and distribute the remainder instead of crowding one edge.
    static func dayPoint(month: Int, index: Int, total: Int) -> CGPoint {
        guard total > 1 else { return CGPoint(x: 0.49, y: 0.49) }
        let rows = Int((sqrt(CGFloat(total)) * 1.405).rounded())
        let row = ((index+1) * rows - 1) / total
        let start = row * total / rows
        let count = (row+1) * total / rows - start
        let step: CGFloat = count == 4 ? 0.218 : count == 3 ? 0.30 : 0.412
        let sway: CGFloat = count == 4 ? 0.012 : count == 3 ? 0.042 : count == 2 ? 0.096 : 0.205
        let phase = CGFloat(row)*2.33 + CGFloat(month)*0.71
        let base = 0.5 + (CGFloat(index - start) - CGFloat(count - 1)*0.5) * step
        let x = base + sway*sin(phase) + (0.018 + CGFloat(4-count)*0.006)*cos(CGFloat(index)*4.536 + CGFloat(month)*8.722)
        let height = min(0.258, 0.624 / CGFloat(rows-1))
        let wave = 0.736*sin(CGFloat(index)*2.711 + CGFloat(month) + phase) + 0.264*sin(CGFloat(index)*4.892 - CGFloat(month))
        let ripple: CGFloat = count == 1 ? 0.09 : rows <= 4 ? 0.33 : rows == 5 ? 0.203 : rows == 6 ? 0.154 : 0.094
        let amplitude: CGFloat = row == 0 ? 0.021 : row == rows - 1 ? 0.03 : 0.051
        let y = 0.548 + (CGFloat(row)-CGFloat(rows-1)*0.5)*height + min(amplitude, height*ripple)*wave
        return CGPoint(x: x, y: y)
    }

    private func pointX(_ index: Int, theme: SkyTheme) -> CGFloat {
        let points: [CGFloat]
        switch theme {
        case .nebula: points = [0.688,0.30,0.704,0.482,0.23,0.654,0.323,0.496,0.722,0.34,0.55,0.278]
        case .galaxy: points = [0.286,0.727,0.256,0.573,0.319,0.653,0.447,0.273,0.676,0.52,0.335,0.68]
        case .whiteNebula: points = [0.237,0.564,0.787,0.294,0.593,0.151,0.677,0.324,0.682,0.51,0.764]
        case .cloudDream: return clouds.opening(index).x
        case .glass, .mist: points = [0.301,0.702,0.386,0.698,0.518,0.208,0.669,0.354,0.737,0.491,0.732]
        case .fragments: points = [0.549,0.27,0.707,0.451,0.246,0.636,0.303,0.712,0.476,0.258,0.673,0.39]
        }
        return points[index % points.count]
    }
}
