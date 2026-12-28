import Foundation

/// A civil date, independent of the time zone in which a later lookup happens.
public struct Day: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    public let year: Int
    public let month: Int
    public let number: Int

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    public init(_ instant: Date, zone: TimeZone = .current) {
        let c = Self.calendar(zone).dateComponents([.year, .month, .day], from: instant)
        year = c.year!
        month = c.month!
        number = c.day!
    }

    public init?(_ key: String) {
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

    public var description: String { String(format: "%04d-%02d-%02d", year, month, number) }

    // The sky index already contains only visible days, newest first. Match
    // the civil date exactly, including February 29, irrespective of stamps.
    public func pastYears(in days: [Day]) -> [Day] {
        days.filter { $0.year < year && $0.month == month && $0.number == number }
    }

    public func date(in zone: TimeZone = .current) -> Date {
        let dc = DateComponents(year: year, month: month, day: number, hour: 12)
        return Self.calendar(zone).date(from: dc) ?? Self.calendar(.gmt).date(from: dc)!
    }

    public static func < (lhs: Day, rhs: Day) -> Bool {
        (lhs.year, lhs.month, lhs.number) < (rhs.year, rhs.month, rhs.number)
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let day = Day(try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "无效日期")
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }
}

public struct WritingWindow: Sendable {
    public let today, yesterday: Day
    public let preferred: Day

    public init(now: Date = .now, zone: TimeZone = .current) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        today = Day(now, zone: zone)
        yesterday = Day(c.date(byAdding: .day, value: -1, to: now)!, zone: zone)
        preferred = c.component(.hour, from: now) < 5 ? yesterday : today
    }

    public func includes(_ day: Day) -> Bool { day == today || day == yesterday }
    public func other(than day: Day) -> Day { day == today ? yesterday : today }
}

public struct JournalEntry: Codable, Equatable, Sendable {
    public let day: Day
    public var passages: [Passage]
    public private(set) var sealedAt: Date?
    public private(set) var removals: [UUID: Date]
    public var late: [Passage]
    // Only a deliberate seal freezes the original versions. A natural cutoff
    // closes the editor without invalidating another device's last live session.
    public private(set) var fixedIDs: Set<UUID>?
    public private(set) var fixedAt: [UUID: Date]? // Only for passages sealed independently after the first seal.
    // An independently sealed version may land on the second page. The
    // original page can also hold a seal (or a deletion) for the same ID.
    public private(set) var fixedLateAt: [UUID: Date]?
    // Positive evidence that a late version was still a draft when folded
    // into the sealed day. Older writers omitted some independent seals.
    public private(set) var unsealedLate: Set<UUID>?
    // A later effective revision of the same writing, without changing the
    // original stamp. Used for restored, moved or coalesced identical copies.
    public private(set) var restored: [UUID: Date]?

    public init(day: Day, passages: [Passage] = [], sealedAt: Date? = nil,
                removals: [UUID: Date] = [:], late: [Passage] = []) {
        self.day = day
        self.passages = passages
        self.sealedAt = sealedAt
        self.removals = removals
        self.late = late
    }

    public var manualSeal: Date? { fixedIDs == nil ? nil : sealedAt }
    // Search results specify the page because the same ID can occur on both.
    // Only a newly merged writing visit asks to locate a passage by ID.
    public func readingPage(late requested: Bool, containing merged: UUID? = nil)
        -> (late: Bool, passages: [Passage]) {
        let additional = !late.isEmpty && (passages.isEmpty || requested ||
            merged.map { id in late.contains { $0.id == id } } == true)
        return (additional, additional ? late : passages)
    }

    public var additionalTitle: String {
        if let sealedAt, late.contains(where: { ($0.beganAt ?? .distantFuture) <= sealedAt }) {
            return "另存的落笔"
        }
        return "封存后"
    }

    public mutating func seal(at date: Date, automatic: Bool = false) {
        guard sealedAt == nil else { return }
        if !automatic { fixedIDs = Set(passages.map(\.id)).union(removals.keys) }
        sealedAt = date
    }

    // A closed editor and an immutable version are different facts. For an
    // old second page we might have no timestamp for an independent seal.
    private func protectsLate(_ id: UUID) -> Bool {
        manualSeal != nil && unsealedLate?.contains(id) != true
    }

    // An original can occupy the same ID as a later draft (or its
    // tombstone). It stays visible independently of any draft decision.
    public var draftProtection: (locked: Set<UUID>, originals: [Passage]) {
        guard let fixedIDs else { return ([], []) }
        let held = Set(late.lazy.filter { protectsLate($0.id) }.map(\.id))
        var locked = fixedIDs.union(held)
        if let unsealedLate { locked.subtract(unsealedLate) }
        let originals = passages.filter {
            fixedIDs.contains($0.id) && !held.contains($0.id) &&
                (unsealedLate?.contains($0.id) == true || removals[$0.id] != nil)
        }
        locked.subtract(originals.map(\.id))
        return (locked, originals)
    }

    // New locked visits, recovered recordings and confirmed extra drafts
    // cannot enter a closed original page, even after a clock correction.
    public mutating func appendUnsealed(_ additions: [Passage]) {
        guard !additions.isEmpty else { return }
        if sealedAt == nil {
            passages += additions
            passages.sort(by: Passage.chronological)
        } else {
            late += additions
            late.sort(by: Passage.chronological)
            if manualSeal != nil { unsealedLate = (unsealedLate ?? []).union(additions.map(\.id)) }
        }
    }

    // A restored passage defeats stale deletion notices without changing its
    // actual writing time, last edit or identity on the other devices.
    public mutating func reinstating(over missing: Self?, at now: Date) {
        // A seal freezes this backup's pages, not everything that ever
        // existed on that day. Keep deletions outside both restored pages.
        var deleted = missing?.removals ?? [:]
        var versions = restored ?? [:]
        for id in Set((passages + late).map(\.id)) {
            let prior = deleted.removeValue(forKey: id)
            if manualSeal != nil {
                // A seal already protects the original. A receipt dated today
                // would also silence an unseen edit destined for the other page.
                guard let prior else { continue }
                versions[id] = max(versions[id] ?? .distantPast, prior.nextRevision)
            } else {
                let removal = removals.removeValue(forKey: id)
                let latest = max(prior ?? .distantPast, removal ?? .distantPast)
                versions[id] = max(versions[id] ?? .distantPast, now.advanced(past: latest))
            }
        }
        removals.merge(deleted, uniquingKeysWith: max)
        restored = versions.isEmpty ? nil : versions
    }

    private func samePagesAndSeals(as other: Self) -> Bool {
        day == other.day && manualSeal == other.manualSeal && fixedIDs == other.fixedIDs &&
            fixedAt == other.fixedAt && fixedLateAt == other.fixedLateAt &&
            (unsealedLate ?? []) == (other.unsealedLate ?? []) &&
            passages == other.passages && late == other.late
    }

    public func matchesBackup(_ saved: Self) -> Bool {
        guard sealedAt == saved.sealedAt, removals == saved.removals, samePagesAndSeals(as: saved) else { return false }
        // Reinstating a missing day creates a local receipt. Re-reading that
        // backup must still be a no-op, but never ignore a newer saved receipt.
        return saved.restored?.allSatisfy { id, time in
            if let current = restored?[id] { return current >= time }
            return false
        } ?? true
    }

    // Repair cannot import day metadata. Natural expiry and unrelated
    // tombstones don't change the identity of either page's originals.
    public func matchesOriginals(in saved: Self) -> Bool {
        guard !media.isEmpty, samePagesAndSeals(as: saved) else { return false }
        return (passages + late).allSatisfy { removals[$0.id] == saved.removals[$0.id] }
    }

    public var media: [MediaFile] { (passages + late).flatMap(\.media) }
    public var isEmpty: Bool { passages.isEmpty && late.isEmpty }
    public var cloudHour: Int? {
        let source = passages.isEmpty ? late : passages
        let timed = source.lazy.filter { $0.beganAt != nil && $0.dateOnly != true }
        guard let first = timed.min(by: Passage.chronological), let time = first.beganAt,
              let zone = TimeZone(secondsFromGMT: first.offsetSeconds) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.component(.hour, from: time)
    }

    public func editable(in window: WritingWindow) -> Bool { sealedAt == nil && window.includes(day) }

    // The same ID can be live on two days after an offline edit raced a
    // move. Only coalesce identical writing, including its original stamp.
    public mutating func move(_ id: UUID, to target: inout Self, in window: WritingWindow) throws {
        guard day != target.day, editable(in: window), target.editable(in: window),
              let part = passages.first(where: { $0.id == id }) else { throw JournalFailure.sealed }
        let existing = target.passages.first { $0.id == id }
        if let existing, !part.sameStampedWriting(as: existing) { throw JournalFailure.moveConflict(target.day) }

        // A move withdraws the version the user saw. A later arrival from
        // another device must still beat it, even after an offline round trip.
        let seen = max(part.revision, restored?[id] ?? .distantPast)
        var destination = target
        if existing == nil {
            destination.passages.append(part)
            destination.passages.sort(by: Passage.chronological)
        }
        let prior = destination.removals.removeValue(forKey: id)
        let required = max(seen, prior?.nextRevision ?? .distantPast)
        if required > max((existing ?? part).revision, destination.restored?[id] ?? .distantPast) {
            var versions = destination.restored ?? [:]
            versions[id] = required
            destination.restored = versions
        }
        // In particular, moving two unrelated passages that share a media ID
        // cannot make a previously readable page impossible to back up.
        try destination.validate()
        passages.removeAll { $0.id == id }
        restored?[id] = nil
        if restored?.isEmpty == true { restored = nil }
        removals[id] = max(removals[id] ?? .distantPast, seen.nextRevision)
        target = destination
    }

    public mutating func setContent(_ parts: [Passage], at now: Date) throws {
        guard sealedAt == nil else { throw JournalFailure.sealed }
        var content = parts.filter { !$0.isEmpty }
        var indices = [UUID: Int]()
        for i in content.indices {
            guard indices.updateValue(i, forKey: content[i].id) == nil else { throw JournalFailure.invalid }
        }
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

    private struct Frozen {
        let passage: Passage
        let at: Date

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.at != rhs.at { return lhs.at < rhs.at }
            return lhs.passage != rhs.passage &&
                lhs.passage.preferred(over: rhs.passage, before: lhs.at) == lhs.passage
        }
    }

    /// Multiple devices may submit the same snapshot. A merge must be idempotent.
    public func merging(_ other: Self) -> Self {
        guard day == other.day, self != other else { return self }
        var result = JournalEntry(day: day)
        let sources = [self, other]
        let seal = sources.compactMap(\.manualSeal).min()
        result.sealedAt = seal ?? sources.compactMap(\.sealedAt).min()
        // Resolve explicit seals per passage before classifying either page.
        // A third replica can move the day's boundary earlier at any time.
        var fixed = [UUID: Date]()
        var picked = [UUID: Passage]()
        var separate = [UUID: Passage]()
        var fixedLate = [UUID: Date]()
        if let seal {
            var versions = [UUID: [Frozen]]()
            for source in sources {
                guard let date = source.manualSeal, let ids = source.fixedIDs else { continue }
                for p in source.passages where ids.contains(p.id) {
                    versions[p.id, default: []].append(Frozen(passage: p, at: source.fixedAt?[p.id] ?? date))
                }
                for p in source.late {
                    guard let when = source.fixedLateAt?[p.id] else { continue }
                    versions[p.id, default: []].append(Frozen(passage: p, at: when))
                }
                for id in ids {
                    let when = source.fixedAt?[id] ?? date
                    fixed[id] = min(when, fixed[id] ?? when)
                }
            }
            for (id, records) in versions {
                guard let first = records.min(by: Frozen.precedes) else { continue }
                // An earlier sealed deletion keeps the original page empty,
                // but cannot destroy another device's independently sealed text.
                let deletedFirst = fixed[id].map { $0 < first.at } ?? false
                if !deletedFirst { fixed[id] = nil }
                if !deletedFirst && (first.at == seal || first.passage.revision <= seal) {
                    picked[id] = first.passage
                    fixed[id] = first.at
                    if let other = records.lazy.filter({ !$0.passage.sameStampedWriting(as: first.passage) })
                        .min(by: Frozen.precedes) {
                        separate[id] = other.passage
                        fixedLate[id] = other.at
                    }
                } else {
                    separate[id] = first.passage
                    fixedLate[id] = first.at
                }
            }
            result.fixedIDs = Set(fixed.keys)
            let later = fixed.filter { $0.value != seal }
            result.fixedAt = later.isEmpty ? nil : later
            result.fixedLateAt = fixedLate.isEmpty ? nil : fixedLate
        }
        // Compare the edit or restore of each candidate before applying a
        // deletion. A restore cannot lend its date to another device's draft.
        var latest = [UUID: (passage: Passage, clock: Date, late: Bool)]()
        for source in sources {
            result.removals.merge(source.removals, uniquingKeysWith: max)
            let receiptsOnLate = source.restored == nil ? [] : Set(source.late.map(\.id))
            func record(_ p: Passage, late: Bool) {
                let receipt = late || !receiptsOnLate.contains(p.id) ? source.restored?[p.id] : nil
                let clock = max(p.revision, receipt ?? .distantPast)
                if let prior = latest[p.id] {
                    if prior.passage == p {
                        latest[p.id] = (p, max(prior.clock, clock), prior.late || late)
                        return
                    }
                    if clock < prior.clock || (clock == prior.clock && !p.winsTie(with: prior.passage, at: clock)) {
                        return
                    }
                }
                latest[p.id] = (p, clock, late)
            }
            for p in source.passages { record(p, late: false) }
            for p in source.late { record(p, late: true) }
        }
        // A recovered recording or locked visit must stay on its own page,
        // even after a clock correction. Keep frozen content and its stamps.
        var restored = [UUID: Date]()
        for (id, version) in latest {
            if let deletion = result.removals[id], deletion >= version.clock { continue }
            result.removals[id] = nil
            let p = version.passage
            if fixedLate[id] == nil && !p.sameStampedWriting(as: picked[id]) {
                let afterSeal = seal.map { p.revision > $0 || (p.beganAt ?? .distantFuture) > $0 } ?? false
                if fixed[id] != nil || version.late || afterSeal {
                    separate[id] = p
                } else {
                    picked[id] = p
                }
            }
            // When the same words were saved again, the page keeps the
            // original timestamp but must still beat intermediate edits.
            guard let stored = separate[id] ?? picked[id], version.clock > stored.revision else { continue }
            if fixedLate[id] != nil {
                if let original = picked[id], version.clock <= original.revision { continue }
                guard p.sameStampedWriting(as: stored) || p.sameStampedWriting(as: picked[id]) else { continue }
            }
            restored[id] = version.clock
        }
        result.restored = restored.isEmpty ? nil : restored
        result.passages = picked.values.sorted(by: Passage.chronological)
        result.late = separate.values.sorted(by: Passage.chronological)
        if seal != nil, !separate.isEmpty {
            var drafts = Set(separate.keys).subtracting(fixedLate.keys)
            for source in sources {
                for p in source.late where source.protectsLate(p.id) {
                    // Replaying the same writing on an unsealed peer does not
                    // make an old, possibly sealed version safe to discard.
                    if p.sameStampedWriting(as: separate[p.id]) { drafts.remove(p.id) }
                }
            }
            if !drafts.isEmpty { result.unsealedLate = drafts }
        }
        return result
    }

    /// Two valid versions can reuse a photo on distinct passages after a
    /// prior keep-all. This candidate needs review and is never a valid page.
    public struct SharedOriginals: Error {
        public let candidate: JournalEntry
        public let passages: Set<UUID>
    }

    /// Incoming entries are ordered by deliberate seal and source. A nil
    /// result means the available pages cannot preserve every sealed version.
    public static func merging(_ incoming: [Self], into local: Self?, joiningDraft: Bool) throws -> Self? {
        guard !incoming.isEmpty else { throw JournalFailure.invalid }
        var sources = incoming
        if let local { sources.insert(local, at: 0) }
        for source in sources { try source.validate() }
        if sources.count == 1 { return sources[0] }
        var result = sources[0]
        for next in sources.dropFirst() {
            guard result.day == next.day else { throw JournalFailure.invalid }
            result = result.merging(next)
        }
        // On first pairing a local paragraph can predate a peer's unrelated
        // seal. Protect it from a later live deletion with a replay receipt,
        // without claiming that the peer ever sealed this paragraph.
        if joiningDraft, let local, local.sealedAt == nil, let seal = result.manualSeal,
           !result.removals.isEmpty {
            let present = Set((result.passages + result.late).map(\.id))
            let saved = local.passages.filter { p in
                guard let deleted = result.removals[p.id], deleted > seal else { return false }
                return p.revision <= seal && !present.contains(p.id) && result.fixedIDs?.contains(p.id) != true
            }
            if !saved.isEmpty {
                var original = JournalEntry(day: local.day, passages: saved)
                original.reinstating(over: result, at: seal)
                result = result.merging(original)
            }
        }
        // A restored late passage can briefly share an original with the
        // main page before the seal puts it back on its own page.
        guard let checked = result.preservingSeals(from: sources) else { return nil }
        var shared = Set<UUID>(), frozen = false
        try checked.validate { first, second, late in
            // The sealed original can share a passage ID with an editable
            // draft or its deletion. Only the page with the collision counts.
            let writable = [first, second].filter {
                late ? !checked.protectsLate($0) : checked.fixedIDs?.contains($0) != true
            }
            if writable.isEmpty { frozen = true }
            shared.formUnion(writable)
        }
        if frozen { return nil }
        if !shared.isEmpty { throw SharedOriginals(candidate: checked, passages: shared) }
        return checked
    }

    // Each page has one slot per passage ID. Check the original snapshots,
    // not just the last pair, before acknowledging or pruning any media.
    public func preservingSeals(from sources: [Self]) -> Self? {
        guard sources.contains(where: { $0.manualSeal != nil }) else { return self }
        var result = self
        var returnToLate = Set<UUID>()
        let originals = Dictionary(uniqueKeysWithValues: passages.map { ($0.id, $0) })
        let additional = Dictionary(uniqueKeysWithValues: late.map { ($0.id, $0) })
        func retained(_ p: Passage) -> Bool {
            p.sameStampedWriting(as: originals[p.id]) || p.sameStampedWriting(as: additional[p.id])
        }
        for source in sources {
            if let ids = source.fixedIDs {
                for p in source.passages where ids.contains(p.id) && !retained(p) { return nil }
                for p in source.late where source.protectsLate(p.id) {
                    // A deletion can hide this version until another source
                    // restores it. The same ID alone need not be the same draft.
                    if p.sameStampedWriting(as: additional[p.id]) {
                        result.unsealedLate?.remove(p.id)
                    } else {
                        guard p.sameStampedWriting(as: originals[p.id]) else { return nil }
                        if fixedIDs?.contains(p.id) == true { continue }
                        // A replay from before the seal can land on the original
                        // page without having been frozen there. Keep the old
                        // page, without inventing a seal date or locking a variant.
                        guard manualSeal != nil, additional[p.id] == nil else { return nil }
                        returnToLate.insert(p.id)
                    }
                }
            }
            guard let fixedLateAt else { continue }
            for p in source.passages + source.late where fixedLateAt[p.id] != nil {
                // A newer offline edit also needs a free slot.
                let clock = max(p.revision, source.restored?[p.id] ?? .distantPast)
                if let frozen = additional[p.id], clock >= frozen.revision,
                   removals[p.id].map({ $0 >= clock }) != true, !retained(p) { return nil }
            }
        }
        if !returnToLate.isEmpty {
            result.late += passages.filter { returnToLate.contains($0.id) }
            result.passages.removeAll { returnToLate.contains($0.id) }
            result.late.sort(by: Passage.chronological)
            // Distinct pages can legally share block or media identifiers.
            guard (try? Self.validatePage(result.late)) != nil else { return nil }
        }
        if result.unsealedLate?.isEmpty == true { result.unsealedLate = nil }
        return result
    }
}

extension Passage {
    static func chronological(_ a: Passage, _ b: Passage) -> Bool {
        ((a.beganAt ?? .distantPast), a.id.uuidString) < ((b.beganAt ?? .distantPast), b.id.uuidString)
    }
}

extension Date {
    // Smallest representable successor, below even the 1 ms increment
    // used by an editor whose wall clock has moved backwards.
    var nextRevision: Date { Date(timeIntervalSinceReferenceDate: timeIntervalSinceReferenceDate.nextUp) }

    /// Only local mutations advance the version. Never retime a replay or its original stamp.
    public func advanced(past prior: Date?) -> Date {
        guard let prior, self <= prior else { return self }
        return prior.addingTimeInterval(0.001)
    }
}

extension Passage {
    public var revision: Date { modifiedAt ?? beganAt ?? .distantPast }

    fileprivate func sameWriting(as original: Passage?) -> Bool {
        blocks == original?.blocks && city == original?.city && place == original?.place
    }

    fileprivate func sameStampedWriting(as original: Passage?) -> Bool {
        beganAt == original?.beganAt && offsetSeconds == original?.offsetSeconds &&
            dateOnly == original?.dateOnly && sameWriting(as: original)
    }

    fileprivate func preferred(over old: Passage?, before seal: Date?) -> Passage {
        guard let old else { return self }
        let newTime = revision, oldTime = old.revision
        if let seal, (oldTime <= seal) != (newTime <= seal) { return oldTime <= seal ? old : self }
        if oldTime != newTime { return oldTime > newTime ? old : self }
        return old == self || old.tieBreak > tieBreak ? old : self
    }

    // A restored copy can have an older physical stamp than its logical
    // revision. Resolve a simultaneous edit by the same content on replay.
    fileprivate func winsTie(with other: Passage, at clock: Date) -> Bool {
        var a = self, b = other
        a.modifiedAt = clock
        b.modifiedAt = clock
        if a == b { return preferred(over: other, before: nil) == self }
        return a.tieBreak > b.tieBreak
    }

    private var tieBreak: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self).base64EncodedString()) ?? ""
    }
}

public enum JournalFailure: LocalizedError {
    case sealed, expired, empty, invalid, busy, storage(String), unavailableMedia
    case moveConflict(Day)
    public var errorDescription: String? {
        switch self {
        case .sealed: "这一天已封存，无法更改。"
        case .expired: "这次书写已经结束。"
        case .empty: "先留下一点内容再封存。"
        case .invalid: "这份记录无法读取，原有内容已保留。"
        case .busy: "请先完成当前书写。"
        case .storage(let detail): "本机保存遇到问题。\(detail)"
        case .unavailableMedia: "有媒体尚未下载完成，请稍后再试。"
        case .moveConflict(let day): "\(day) 已有这次落笔的另一版。两天的内容都已保留，本次未移动。"
        }
    }
}

extension JournalEntry {
    /// Check record structure and identity before syncing or restoring an entry.
    public func validate() throws {
        try validate(shared: nil)
    }

    private func validate(shared: ((UUID, UUID, Bool) -> Void)?) throws {
        guard sealedAt != nil || (late.isEmpty && fixedIDs == nil) else { throw JournalFailure.invalid }
        if let fixedAt {
            guard let seal = manualSeal, let fixedIDs, fixedAt.allSatisfy({
                fixedIDs.contains($0.key) && $0.value > seal && $0.value.timeIntervalSinceReferenceDate.isFinite
            }) else { throw JournalFailure.invalid }
        }
        if let drafts = unsealedLate {
            guard manualSeal != nil, drafts.isSubset(of: late.map(\.id)),
                  drafts.allSatisfy({ fixedLateAt?[$0] == nil }) else { throw JournalFailure.invalid }
        }
        if let fixedLateAt {
            let ids = Set(late.map(\.id))
            guard let seal = manualSeal, fixedLateAt.allSatisfy({
                ids.contains($0.key) && $0.value >= seal && $0.value.timeIntervalSinceReferenceDate.isFinite
            }) else { throw JournalFailure.invalid }
        }
        // An offline revision and the original can share identities on their
        // separate, read-only pages. A page itself cannot contain duplicates.
        try Self.validatePage(passages, shared: shared)
        try Self.validatePage(late, late: true, shared: shared)
    }

    private static func validatePage(_ page: [Passage], late: Bool = false,
                                     shared: ((UUID, UUID, Bool) -> Void)? = nil) throws {
        var ids = Set<UUID>()
        for (index, p) in page.enumerated() {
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
                    guard file.width >= 0, file.height >= 0,
                          file.duration.isFinite, file.duration >= 0, file.waveform.allSatisfy(\.isFinite) else {
                        throw JournalFailure.invalid
                    }
                    if !ids.insert(file.id).inserted {
                        guard let shared, let other = page[..<index].first(where: { $0.media.contains(file) }) else {
                            throw JournalFailure.invalid
                        }
                        shared(other.id, p.id, late)
                    }
                }
            }
        }
    }
}
