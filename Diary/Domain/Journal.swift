import Foundation

/// A civil date, independent of the time zone in which a later lookup happens.
struct Day: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    let year: Int
    let month: Int
    let number: Int

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    init(_ instant: Date, zone: TimeZone = .current) {
        let c = Self.calendar(zone).dateComponents([.year, .month, .day], from: instant)
        year = c.year!
        month = c.month!
        number = c.day!
    }

    init?(_ key: String) {
        // Parse canonical YYYY-MM-DD keys without formatting every date on launch.
        guard key.utf8.count == 10 else { return nil }
        var digits = 0
        for (i, byte) in key.utf8.enumerated() {
            if i == 4 || i == 7 {
                guard byte == 45 else { return nil }
            } else {
                guard (48...57).contains(byte) else { return nil }
                digits = digits * 10 + Int(byte - 48)
            }
        }
        year = digits / 10_000
        month = digits / 100 % 100
        number = digits % 100
        guard year > 0, (1...12).contains(month), (1...31).contains(number) else { return nil }
        // Preserve Foundation's handling of month ends and the Gregorian cutover.
        if number > 28 || year <= 1582 {
            guard Day(date(in: .gmt), zone: .gmt) == self else { return nil }
        }
    }

    var description: String { String(format: "%04d-%02d-%02d", year, month, number) }

    // The sky index already contains only visible days, newest first. Match
    // the civil date exactly, including February 29, irrespective of stamps.
    func pastYears(in days: [Day]) -> [Day] {
        days.filter { $0.year < year && $0.month == month && $0.number == number }
    }

    func date(in zone: TimeZone = .current) -> Date {
        let dc = DateComponents(year: year, month: month, day: number, hour: 12)
        return Self.calendar(zone).date(from: dc) ?? Self.calendar(.gmt).date(from: dc)!
    }

    static func < (lhs: Day, rhs: Day) -> Bool {
        (lhs.year, lhs.month, lhs.number) < (rhs.year, rhs.month, rhs.number)
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let day = Day(try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "无效日期")
        }
        self = day
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }
}

struct WritingWindow: Sendable {
    let today, yesterday: Day
    let preferred: Day

    init(now: Date = .now, zone: TimeZone = .current) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        today = Day(now, zone: zone)
        yesterday = Day(c.date(byAdding: .day, value: -1, to: now)!, zone: zone)
        preferred = c.component(.hour, from: now) < 5 ? yesterday : today
    }

    func includes(_ day: Day) -> Bool { day == today || day == yesterday }
    func other(than day: Day) -> Day { day == today ? yesterday : today }
}

struct JournalEntry: Codable, Equatable, Sendable {
    let day: Day
    var passages: [Passage] = []
    var sealedAt: Date?
    var removals: [UUID: Date] = [:]
    var late: [Passage] = []
    // Only a deliberate seal freezes the original versions. A natural cutoff
    // closes the editor without invalidating another device's last live session.
    private(set) var fixedIDs: Set<UUID>?
    private(set) var restored: [UUID: Date]?
    var manualSeal: Date? { fixedIDs == nil ? nil : sealedAt }
    var additionalTitle: String {
        if let sealedAt, late.contains(where: { ($0.beganAt ?? .distantFuture) <= sealedAt }) {
            return "另存的落笔"
        }
        return "封存后"
    }

    mutating func seal(at date: Date, automatic: Bool = false) {
        guard sealedAt == nil else { return }
        if !automatic { fixedIDs = Set(passages.map(\.id)).union(removals.keys) }
        sealedAt = date
    }

    // A restored passage defeats stale deletion notices without changing its
    // actual writing time, last edit or identity on the other devices.
    mutating func reinstating(over missing: Self?, at now: Date) {
        guard manualSeal == nil else { return }
        let deleted = missing?.removals ?? [:]
        removals.merge(deleted, uniquingKeysWith: max)
        var versions = restored ?? [:]
        for passage in passages {
            let prior = removals.removeValue(forKey: passage.id)
            versions[passage.id] = max(now, (prior ?? .distantPast).addingTimeInterval(0.001))
        }
        restored = versions.isEmpty ? nil : versions
    }

    func sameContent(as other: Self) -> Bool {
        day == other.day && passages == other.passages && late == other.late
    }

    var media: [MediaFile] { (passages + late).flatMap(\.media) }
    var isEmpty: Bool { passages.isEmpty && late.isEmpty }
    var cloudHour: Int? {
        let source = passages.isEmpty ? late : passages
        let timed = source.lazy.filter { $0.beganAt != nil && $0.dateOnly != true }
        guard let first = timed.min(by: Passage.chronological), let time = first.beganAt,
              let zone = TimeZone(secondsFromGMT: first.offsetSeconds) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.component(.hour, from: time)
    }

    func editable(in window: WritingWindow) -> Bool { sealedAt == nil && window.includes(day) }

    mutating func setContent(_ parts: [Passage], at now: Date) {
        let content = parts.filter { !$0.isEmpty }
        let keep = Set(content.map(\.id))
        for item in passages where !keep.contains(item.id) {
            removals[item.id] = now
            restored?[item.id] = nil
        }
        if restored?.isEmpty == true { restored = nil }
        for id in keep { removals[id] = nil }
        passages = content
    }

    /// Multiple devices may submit the same snapshot. A merge must be idempotent.
    func merging(_ other: Self) -> Self {
        guard day == other.day, self != other else { return self }
        var result = JournalEntry(day: day)
        let sources = [self, other]
        let seal = sources.compactMap(\.manualSeal).min()
        result.sealedAt = seal ?? sources.compactMap(\.sealedAt).min()
        let originals = sources.filter { seal != nil && $0.manualSeal == seal }
        let locked = Set(originals.flatMap { $0.fixedIDs ?? [] })
        if seal != nil { result.fixedIDs = locked }
        var picked = [UUID: Passage]()
        for source in originals {
            for part in source.passages where source.fixedIDs?.contains(part.id) == true {
                picked[part.id] = part.preferred(over: picked[part.id], before: seal)
            }
        }
        let protected = Set(picked.keys)
        var restored = [UUID: Date]()
        for source in sources {
            restored.merge(source.restored ?? [:], uniquingKeysWith: max)
            for (id, time) in source.removals where !protected.contains(id) && time <= (seal ?? .distantFuture) {
                result.removals[id] = max(time, result.removals[id] ?? .distantPast)
            }
        }
        var separate = [UUID: Passage]()
        for source in sources {
            for p in source.passages + source.late {
                guard let started = p.beganAt else { continue }
                let updated = p.modifiedAt ?? started
                if locked.contains(p.id) {
                    // A later offline edit of the same passage can be read on
                    // the separate page, but never displaces the sealed version.
                    let original = picked[p.id]
                    let last = original?.modifiedAt ?? original?.beganAt ?? result.removals[p.id] ?? .distantFuture
                    if updated > last && !p.sameWriting(as: original) {
                        separate[p.id] = p.preferred(over: separate[p.id], before: nil)
                    }
                    continue
                }
                if let deletion = result.removals[p.id], deletion >= max(updated, restored[p.id] ?? .distantPast) { continue }
                if let seal, started > seal {
                    separate[p.id] = p.preferred(over: separate[p.id], before: nil)
                } else {
                    picked[p.id] = p.preferred(over: picked[p.id], before: seal)
                }
            }
        }
        restored = restored.filter { picked[$0.key] != nil }
        result.restored = restored.isEmpty ? nil : restored
        result.passages = picked.values.sorted(by: Passage.chronological)
        result.late = separate.values.sorted(by: Passage.chronological)
        return result
    }
}

extension Passage {
    static func chronological(_ a: Passage, _ b: Passage) -> Bool {
        ((a.beganAt ?? .distantPast), a.id.uuidString) < ((b.beganAt ?? .distantPast), b.id.uuidString)
    }
}

private extension Passage {
    func sameWriting(as original: Passage?) -> Bool {
        blocks == original?.blocks && city == original?.city && place == original?.place
    }

    func preferred(over old: Passage?, before seal: Date?) -> Passage {
        guard let old else { return self }
        let newTime = modifiedAt ?? beganAt ?? .distantPast
        let oldTime = old.modifiedAt ?? old.beganAt ?? .distantPast
        if let seal, (oldTime <= seal) != (newTime <= seal) { return oldTime <= seal ? old : self }
        if oldTime != newTime { return oldTime > newTime ? old : self }
        return old == self || old.tieBreak > tieBreak ? old : self
    }

    var tieBreak: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self).base64EncodedString()) ?? ""
    }
}

enum JournalFailure: LocalizedError {
    case sealed, expired, empty, invalid, busy, storage(String), unavailableMedia
    var errorDescription: String? {
        switch self {
        case .sealed: "这一天已封存，无法更改。"
        case .expired: "这次书写已经结束。"
        case .empty: "先留下一点内容再封存。"
        case .invalid: "这份记录无法读取，原有内容已保留。"
        case .busy: "请先完成当前书写。"
        case .storage(let detail): "本机保存遇到问题。\(detail)"
        case .unavailableMedia: "有媒体尚未下载完成，请稍后再试。"
        }
    }
}
