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
    private(set) var fixedAt: [UUID: Date]? // Only for passages sealed independently after the first seal.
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
            versions[passage.id] = max(versions[passage.id] ?? .distantPast, now.advanced(past: prior))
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
        var content = parts.filter { !$0.isEmpty }
        let indices = Dictionary(uniqueKeysWithValues: content.indices.map { (content[$0].id, $0) })
        for old in passages {
            let seen = max(old.revision, restored?[old.id] ?? .distantPast)
            if let index = indices[old.id] {
                // Finishing an autosaved draft may resubmit the editor's older stamp.
                if content[index].sameWriting(as: old) {
                    content[index].modifiedAt = old.modifiedAt
                } else if content[index].revision <= seen {
                    content[index].modifiedAt = now.advanced(past: seen)
                }
            } else {
                removals[old.id] = now.advanced(past: max(seen, removals[old.id] ?? .distantPast))
                restored?[old.id] = nil
            }
        }
        if restored?.isEmpty == true { restored = nil }
        for i in content.indices {
            if let removed = removals.removeValue(forKey: content[i].id) {
                content[i].modifiedAt = content[i].revision.advanced(past: removed)
            }
        }
        passages = content
    }

    /// Multiple devices may submit the same snapshot. A merge must be idempotent.
    func merging(_ other: Self) -> Self {
        guard day == other.day, self != other else { return self }
        var result = JournalEntry(day: day)
        let sources = [self, other]
        let seal = sources.compactMap(\.manualSeal).min()
        result.sealedAt = seal ?? sources.compactMap(\.sealedAt).min()
        // A later seal may freeze an independent passage that the first
        // device never saw. Keep its own cutoff across replay, even when a
        // third device supplies a conflicting seal or an old deletion.
        var fixed = [UUID: Date]()
        var picked = [UUID: Passage]()
        if let seal {
            for source in sources {
                guard let date = source.manualSeal, let ids = source.fixedIDs else { continue }
                for p in source.passages where ids.contains(p.id) {
                    let when = source.fixedAt?[p.id] ?? date
                    guard when == seal || p.revision <= seal else { continue }
                    if let first = fixed[p.id], first < when { continue }
                    let equal = fixed[p.id] == when
                    fixed[p.id] = when
                    picked[p.id] = equal ? p.preferred(over: picked[p.id], before: when) : p
                }
            }
            for source in sources {
                guard let date = source.manualSeal, let ids = source.fixedIDs else { continue }
                for (id, removed) in source.removals where ids.contains(id) && (date == seal || removed <= seal) {
                    let when = source.fixedAt?[id] ?? date
                    if when < fixed[id] ?? .distantFuture {
                        fixed[id] = when
                        picked[id] = nil
                    }
                }
            }
            result.fixedIDs = Set(fixed.keys)
            let later = fixed.filter { $0.value != seal }
            result.fixedAt = later.isEmpty ? nil : later
        }
        var restored = [UUID: Date]()
        for source in sources {
            restored.merge(source.restored ?? [:], uniquingKeysWith: max)
            for (id, time) in source.removals where picked[id] == nil {
                // A deletion explicitly sealed on this device can have a logical
                // revision later than its wall-clock seal after a clock correction.
                guard time <= (seal ?? .distantFuture) ||
                    (source.manualSeal == seal && source.fixedIDs?.contains(id) == true) else { continue }
                result.removals[id] = max(time, result.removals[id] ?? .distantPast)
            }
        }
        var separate = [UUID: Passage]()
        var latest = [UUID: Passage]()
        for source in sources {
            for p in source.passages + source.late {
                guard p.beganAt != nil else { continue }
                if fixed[p.id] != nil {
                    let original = picked[p.id]
                    if let original {
                        guard p.revision >= original.revision, !p.sameWriting(as: original) else { continue }
                    } else {
                        guard let removed = result.removals[p.id], p.revision > removed else { continue }
                    }
                    separate[p.id] = p.preferred(over: separate[p.id], before: nil)
                    continue
                }
                if let deletion = result.removals[p.id], deletion >= max(p.revision, restored[p.id] ?? .distantPast) { continue }
                // Unsealed replicas already coalesce an edit and its draft.
                // Choose that same winner before deciding which page owns it.
                latest[p.id] = p.preferred(over: latest[p.id], before: nil)
            }
        }
        // A recovered recording or a new locked visit can have a clock
        // earlier than the seal. Replaying it must not rewrite the original.
        let alreadySeparate = Set(sources.flatMap { $0.late.map(\.id) })
        for (id, p) in latest {
            let afterSeal = seal.map { p.revision > $0 || (p.beganAt ?? .distantFuture) > $0 } ?? false
            if alreadySeparate.contains(id) || afterSeal {
                separate[id] = p
            } else {
                picked[id] = p
            }
        }
        restored = restored.filter { picked[$0.key] != nil || separate[$0.key] != nil }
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

extension Date {
    /// Only local mutations advance the version. Never retime a replay or its original stamp.
    func advanced(past prior: Date?) -> Date {
        guard let prior, self <= prior else { return self }
        return prior.addingTimeInterval(0.001)
    }
}

extension Passage {
    var revision: Date { modifiedAt ?? beganAt ?? .distantPast }

    fileprivate func sameWriting(as original: Passage?) -> Bool {
        blocks == original?.blocks && city == original?.city && place == original?.place
    }

    fileprivate func preferred(over old: Passage?, before seal: Date?) -> Passage {
        guard let old else { return self }
        let newTime = revision, oldTime = old.revision
        if let seal, (oldTime <= seal) != (newTime <= seal) { return oldTime <= seal ? old : self }
        if oldTime != newTime { return oldTime > newTime ? old : self }
        return old == self || old.tieBreak > tieBreak ? old : self
    }

    private var tieBreak: String {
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

extension JournalEntry {
    /// Check record structure and identity before syncing or restoring an entry.
    func validate() throws {
        guard late.isEmpty || sealedAt != nil else { throw JournalFailure.invalid }
        if let fixedAt {
            guard let seal = manualSeal, let fixedIDs, fixedAt.allSatisfy({
                fixedIDs.contains($0.key) && $0.value > seal && $0.value.timeIntervalSinceReferenceDate.isFinite
            }) else { throw JournalFailure.invalid }
        }
        // An offline revision and the original can share identities on their
        // separate, read-only pages. A page itself cannot contain duplicates.
        try Self.validatePage(passages)
        try Self.validatePage(late)
    }

    private static func validatePage(_ page: [Passage]) throws {
        var ids = Set<UUID>()
        for p in page {
            guard ids.insert(p.id).inserted, !p.isEmpty, let first = p.beganAt,
                  first.timeIntervalSinceReferenceDate.isFinite, abs(Double(p.offsetSeconds)) <= 64800 else {
                throw JournalFailure.invalid
            }
            for block in p.blocks {
                guard ids.insert(block.id).inserted, (block.kind == .text) == block.assets.isEmpty,
                      block.styles == nil || block.validStyles != nil else {
                    throw JournalFailure.invalid
                }
                for file in block.assets {
                    guard ids.insert(file.id).inserted, file.width >= 0, file.height >= 0,
                          file.duration.isFinite, file.duration >= 0, file.waveform.allSatisfy(\.isFinite) else {
                        throw JournalFailure.invalid
                    }
                }
            }
        }
    }
}
