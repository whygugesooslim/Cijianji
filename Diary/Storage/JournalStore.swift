import Foundation

struct EditSession: Sendable {
    let id = UUID()
    let entry: JournalEntry
    var day: Day { entry.day }
}

enum SaveMode { case draft, finish, seal }
struct Match: Identifiable, Sendable {
    let id: Day
    let excerpt: String
    let late: Bool
}

actor JournalStore {
    let db: JournalDatabase
    nonisolated let media: MediaVault
    private(set) var session: EditSession?
    private var lastRevision = -1
    private var closing = false

    private struct Closing: Codable {
        let day: Day
        let observed: Date
    }

    init(folder: URL) throws {
        db = try JournalDatabase(folder: folder)
        media = MediaVault(directory: folder.appendingPathComponent("Media", isDirectory: true))
        // A process restart ends the old session, even if we have travelled
        // west and that date is again yesterday in the new time zone.
        if let prior = try db.metadata("closing", as: Closing.self) {
            if var entry = try db.entry(prior.day), entry.sealedAt == nil, !entry.isEmpty {
                let last = entry.passages.compactMap(\.modifiedAt).max() ?? prior.observed
                entry.seal(at: max(prior.observed, last), automatic: true)
                try db.put(entry)
            }
            try db.clearClosing()
        }
    }

    func days() throws -> [Day] { try db.days() }
    func skyIndex() throws -> ([Day], [Day: Int]?) { (try db.days(), db.cloudHours) }
    func cloudHours() throws -> [Day: Int] { try db.loadCloudHours() }
    func entry(_ day: Day) throws -> JournalEntry? { try db.entry(day) }

    private func noteExpiry(_ window: WritingWindow, at now: Date) throws {
        guard !closing, let day = session?.day, day < window.yesterday else { return }
        try db.setMetadata("closing", Closing(day: day, observed: now))
        closing = true
    }

    /// Keep a durable seal once an older day has been observed. A time-zone change
    /// can move the writing window back, but cannot reopen an already closed page.
    func settle(at now: Date = .now, zone: TimeZone = .current) throws {
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        let expired = try db.pendingSeals(before: window.yesterday).filter { $0.day != session?.day }
        guard !expired.isEmpty else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        try db.transaction {
            for var entry in expired {
                let start = calendar.startOfDay(for: entry.day.date(in: zone))
                let cutoff = calendar.date(byAdding: .day, value: 2, to: start) ?? now
                let last = entry.passages.compactMap { $0.modifiedAt ?? $0.beganAt }.max() ?? cutoff
                entry.seal(at: max(cutoff, last), automatic: true)
                try db.put(entry)
            }
        }
    }

    func begin(_ requested: Day? = nil, at now: Date = .now, zone: TimeZone = .current) throws -> EditSession {
        guard session == nil else { throw JournalFailure.busy }
        try settle(at: now, zone: zone)
        let window = WritingWindow(now: now, zone: zone)
        let first = requested ?? window.preferred
        var entry = try db.entry(first) ?? JournalEntry(day: first)
        if requested == nil && entry.sealedAt != nil {
            let second = window.other(than: first)
            entry = try db.entry(second) ?? JournalEntry(day: second)
        }
        guard entry.editable(in: window) else { throw JournalFailure.sealed }
        let ticket = EditSession(entry: entry)
        session = ticket
        lastRevision = -1
        return ticket
    }

    // Only this live session may finish yesterday's work after midnight.
    func save(_ parts: [Passage], in ticket: EditSession, revision: Int, mode: SaveMode,
              at now: Date = .now, zone: TimeZone = .current) throws -> JournalEntry {
        guard session?.id == ticket.id, revision > lastRevision else { throw JournalFailure.expired }
        try noteExpiry(WritingWindow(now: now, zone: zone), at: now)
        var entry = try db.entry(ticket.day) ?? JournalEntry(day: ticket.day)
        guard entry.sealedAt == nil else { throw JournalFailure.sealed }
        let previous = Dictionary(uniqueKeysWithValues: entry.passages.map { ($0.id, $0) })
        var ids = Set<UUID>()
        var normalized: [Passage] = []
        for var p in parts where !p.isEmpty {
            guard ids.insert(p.id).inserted else { throw JournalFailure.invalid }
            if let old = previous[p.id] {
                p.beganAt = old.beganAt
                p.offsetSeconds = old.offsetSeconds
                p.dateOnly = old.dateOnly
            } else if p.beganAt == nil {
                p.beganAt = now
                p.offsetSeconds = zone.secondsFromGMT(for: now)
            }
            p.modifiedAt = p.modifiedAt ?? p.beganAt
            if p.city == nil { p.place = nil }
            normalized.append(p.groupingPhotos)
        }
        if mode == .seal && normalized.isEmpty { throw JournalFailure.empty }
        // The last live session can finish writing past midnight. Clearing
        // every block cannot silently delete a now read-only day.
        if !closing || !normalized.isEmpty {
            entry.setContent(normalized, at: now)
        }
        if !entry.isEmpty && (mode == .seal || (mode == .finish && closing)) {
            entry.seal(at: now, automatic: mode != .seal)
        }
        if closing && mode != .draft {
            try db.transaction {
                if !entry.isEmpty || !entry.removals.isEmpty { try db.put(entry) }
                try db.clearClosing()
            }
            closing = false
        } else if !entry.isEmpty || !entry.removals.isEmpty {
            try db.put(entry)
        }
        lastRevision = revision
        if mode != .draft { session = nil }
        return entry
    }

    func remove(_ ticket: EditSession, at now: Date = .now, zone: TimeZone = .current) throws {
        guard session?.id == ticket.id else { throw JournalFailure.expired }
        var entry = try db.entry(ticket.day) ?? ticket.entry
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        guard !closing, entry.editable(in: window) else { throw JournalFailure.sealed }
        entry.setContent([], at: now)
        try db.put(entry)
        session = nil
    }

    func move(_ id: UUID, in ticket: EditSession, at now: Date = .now,
              zone: TimeZone = .current) throws -> JournalEntry {
        guard session?.id == ticket.id else { throw JournalFailure.expired }
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        guard !closing else { throw JournalFailure.sealed }
        let other = window.other(than: ticket.day)
        return try db.transaction {
            guard var from = try db.entry(ticket.day), from.editable(in: window),
                  let part = from.passages.first(where: { $0.id == id }) else { throw JournalFailure.sealed }
            var to = try db.entry(other) ?? JournalEntry(day: other)
            guard to.editable(in: window) else { throw JournalFailure.sealed }
            from.setContent(from.passages.filter { $0.id != id }, at: now)
            var moved = part
            moved.modifiedAt = now
            to.setContent((to.passages.filter { $0.id != id } + [moved]).sorted {
                ($0.beganAt ?? now) < ($1.beganAt ?? now)
            }, at: now)
            try db.put(from)
            try db.put(to)
            return from
        }
    }

    func matches(_ term: String) throws -> [Match] {
        let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return [] }
        var matches: [Match] = []
        for day in try db.days() {
            try Task.checkCancellation()
            guard let diary = try db.entry(day) else { continue }
            for (index, passage) in (diary.passages + diary.late).enumerated() {
                let text = passage.plainText
                guard let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                let left = text[..<range.lowerBound].suffix(8)
                let right = text[range.lowerBound...].prefix(58)
                let snippet = String(left + right).replacingOccurrences(of: "\n", with: " ")
                matches.append(Match(id: day, excerpt: snippet, late: index >= diary.passages.count))
                break
            }
        }
        return matches
    }

    /// Deferred collection keeps in-flight editor attachments intact.
    func pruneMedia() throws {
        guard session == nil, FileManager.default.fileExists(atPath: media.directory.path) else { return }
        var retained = Set<String>()
        for day in try db.days() {
            if let item = try db.entry(day) { retained.formUnion(item.media.map(\.fileName)) }
        }
        for file in try FileManager.default.contentsOfDirectory(at: media.directory, includingPropertiesForKeys: nil) {
            guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { continue }
            if !retained.contains(file.lastPathComponent) { try FileManager.default.removeItem(at: file) }
        }
    }
}
