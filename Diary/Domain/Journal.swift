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
    // An independently sealed version may land on the second page. The
    // original page can also hold a seal (or a deletion) for the same ID.
    private(set) var fixedLateAt: [UUID: Date]?
    // Positive evidence that a late version was still a draft when folded
    // into the sealed day. Older writers omitted some independent seals.
    private(set) var unsealedLate: Set<UUID>?
    // A later effective revision of the same writing, without changing the
    // original stamp. Used for restored, moved or coalesced identical copies.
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

    // A closed editor and an immutable version are different facts. For an
    // old second page we might have no timestamp for an independent seal.
    private func protectsLate(_ id: UUID) -> Bool {
        manualSeal != nil && unsealedLate?.contains(id) != true
    }

    // An original can occupy the same ID as a later draft (or its
    // tombstone). It stays visible independently of any draft decision.
    var draftProtection: (locked: Set<UUID>, originals: [Passage]) {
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
    mutating func appendUnsealed(_ additions: [Passage]) {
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
    mutating func reinstating(over missing: Self?, at now: Date) {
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

    func sameContent(as other: Self) -> Bool {
        day == other.day && sealedAt == other.sealedAt && fixedIDs == other.fixedIDs &&
            fixedAt == other.fixedAt && fixedLateAt == other.fixedLateAt && removals == other.removals &&
            passages == other.passages && late == other.late
    }

    func matchesBackup(_ saved: Self) -> Bool {
        guard sameContent(as: saved) else { return false }
        // Reinstating a missing day creates a local receipt. Re-reading that
        // backup must still be a no-op, but never ignore a newer saved receipt.
        return saved.restored?.allSatisfy { id, time in
            if let current = restored?[id] { return current >= time }
            return false
        } ?? true
    }

    // Repair cannot import day metadata. Natural expiry and unrelated
    // tombstones don't change the identity of either page's originals.
    func matchesOriginals(in saved: Self) -> Bool {
        guard day == saved.day, !media.isEmpty, passages == saved.passages, late == saved.late,
              manualSeal == saved.manualSeal, fixedIDs == saved.fixedIDs,
              fixedAt == saved.fixedAt, fixedLateAt == saved.fixedLateAt else { return false }
        return (passages + late).allSatisfy { removals[$0.id] == saved.removals[$0.id] }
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

    // The same ID can be live on two days after an offline edit raced a
    // move. Only coalesce identical writing, including its original stamp.
    mutating func move(_ id: UUID, to target: inout Self, in window: WritingWindow) throws {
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
    func merging(_ other: Self) -> Self {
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

    // Each page has one slot per passage ID. Check the original snapshots,
    // not just the last pair, before acknowledging or pruning any media.
    func preservesSeals(from sources: [Self]) -> Bool {
        guard sources.contains(where: { $0.manualSeal != nil }) else { return true }
        let originals = Dictionary(uniqueKeysWithValues: passages.map { ($0.id, $0) })
        let additional = Dictionary(uniqueKeysWithValues: late.map { ($0.id, $0) })
        func retained(_ p: Passage) -> Bool {
            p.sameStampedWriting(as: originals[p.id]) || p.sameStampedWriting(as: additional[p.id])
        }
        for source in sources {
            if let ids = source.fixedIDs {
                for p in source.passages where ids.contains(p.id) && !retained(p) { return false }
                // FolderHistory must still prove that an edit or deletion
                // descends from the draft before the replacement can commit.
                for p in source.late where source.protectsLate(p.id) && !retained(p) { return false }
            }
            guard let fixedLateAt else { continue }
            for p in source.passages + source.late where fixedLateAt[p.id] != nil {
                // A newer offline edit also needs a free slot.
                let clock = max(p.revision, source.restored?[p.id] ?? .distantPast)
                if let frozen = additional[p.id], clock >= frozen.revision,
                   removals[p.id].map({ $0 >= clock }) != true, !retained(p) { return false }
            }
        }
        return true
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

enum JournalFailure: LocalizedError {
    case sealed, expired, empty, invalid, busy, storage(String), unavailableMedia
    case moveConflict(Day)
    var errorDescription: String? {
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
    func validate() throws {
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
