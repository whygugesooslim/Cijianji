import DiaryDomain
import Foundation
import Synchronization

struct EditSession: Sendable {
    // The editor, background saves and a recovered window share one ticket.
    // Keep failed IDs even if a lock or a scroll purges the decoded images.
    final class ImageFailures: Sendable {
        private let ids = Mutex(Set<UUID>())
        func record(_ id: UUID) { ids.withLock { _ = $0.insert(id) } }
        var snapshot: Set<UUID> { ids.withLock { $0 } }
    }

    let id = UUID()
    let imageFailures = ImageFailures()
    var entry: JournalEntry
    var day: Day { entry.day }
}

struct EditConflict: LocalizedError {
    var errorDescription: String? { "这一天在别处有了改动。本次编辑尚未保存。" }
}

enum SaveMode { case draft, finish, seal }

extension MediaVault {
    struct IncompleteSeal: LocalizedError {
        var errorDescription: String? { "有附件缺失或损坏，暂不能封存。可点「完成」保存退出，补回原件后再试。" }
    }

    // Read each header before taking the database write lock. Cached images
    // cannot establish the presence of originals, including audio and drawings.
    @concurrent fileprivate func requireOriginals(_ files: [MediaFile], failedImages: Set<UUID>) async throws {
        try checkDirectory()
        for file in files {
            try Task.checkCancellation()
            guard !session.locked else { throw CancellationError() }
            do {
                let input = try reader(for: file)
                defer { input.close() }
                guard input.mediaSize > 0 else { throw IncompleteSeal() }
                if failedImages.contains(file.id) { _ = try thumbnail(file, pixels: 1) }
            } catch JournalFailure.invalid, CocoaError.fileReadCorruptFile { throw IncompleteSeal() }
            catch JournalFailure.unavailableMedia {
                if try isMissing(file.fileName) { throw IncompleteSeal() }
                throw JournalFailure.unavailableMedia
            }
        }
    }
}

enum MediaFilter: Int, CaseIterable, Sendable {
    case all = 0, photo = 1, audio = 2, drawing = 4
    var title: String {
        switch self {
        case .all: "全部"
        case .photo: "照片"
        case .audio: "录音"
        case .drawing: "手绘"
        }
    }

    static func kinds(_ parts: [Passage]) -> Int {
        var mask = 0
        for part in parts {
            for block in part.blocks where !block.assets.isEmpty {
                switch block.kind {
                case .photo: mask |= photo.rawValue
                case .audio: mask |= audio.rawValue
                case .drawing: mask |= drawing.rawValue
                case .text: break
                }
            }
        }
        return mask
    }
}

struct Match: Identifiable, Hashable, Sendable {
    let id: Day
    let excerpt: String
    let late: Bool
    var highlighted = IndexSet()
    // Snapshot only. Each passage has three search fields (body, city, place).
    // The excerpt flattens newlines, so keep the first fragment's original
    // byte offset and character marks for a reader displaying the source.
    struct Source: Hashable, Sendable {
        let part: Int
        let offset: Int
        let marks: IndexSet
    }
    var source: Source?
    var passageIndex: Int? { source.map { $0.part / 3 } }

    func passage(in entry: JournalEntry) -> Passage? {
        guard id == entry.day, let passageIndex else { return nil }
        let index = late ? passageIndex - entry.passages.count : passageIndex
        let parts = late ? entry.late : entry.passages
        return parts.indices.contains(index) ? parts[index] : nil
    }
}

actor JournalStore {
    let folder: URL
    nonisolated let writing: WritingInbox?
    var db: JournalDatabase {
        didSet { if let lease = db.lease { media.bind(to: lease) } }
    }
    nonisolated let media: MediaVault
    nonisolated let hadRecoveryKey: Bool
    private static let recoveryID = "local-recovery-v1"
    private(set) var session: EditSession? {
        didSet {
            if session == nil {
                media.endEditing()
                notifyIdle()
            }
        }
    }
    private var lastRevision = -1
    private var conflicted = false
    private var writingDay: Day?
    private var closing: Closing?
    private var activeTransfers = 0
    let transferIO = LibraryIO()
    private(set) var transferRevision = 0
    var synchronizing = false

    private struct Closing: Codable, Equatable {
        let day: Day
        let observed: Date
    }

    init(folder: URL, access: VaultSession = VaultSession(), writing: WritingInbox? = nil,
         lease: DirectoryLease? = nil) throws {
        self.folder = folder
        self.writing = writing
        db = try writing == nil ? LibraryProtection.open(folder, access: access, lease: lease) :
            JournalDatabase(folder: folder, memoryOnly: true)
        db.access = access
        media = MediaVault(directory: folder.appendingPathComponent("Media", isDirectory: true), session: access)
        if let lease = db.lease { media.bind(to: lease) }
        hadRecoveryKey = try db.query("SELECT 1 FROM meta WHERE key=?", key: Self.recoveryID) == 1
        // A process restart ends the old session, even if we have travelled
        // west and that date is again yesterday in the new time zone.
        if let prior = try db.metadata("closing", as: Closing.self) {
            try Self.finishClosing(prior, in: db)
        }
    }

    // Cancellation and relaunch must close the same day even after a clock
    // change. A failed write leaves the receipt intact for the next attempt.
    private static func finishClosing(_ prior: Closing, in db: JournalDatabase) throws {
        try db.transaction {
            guard try db.metadata("closing", as: Closing.self) == prior else { return }
            if var entry = try db.entry(prior.day), entry.sealedAt == nil, !entry.isEmpty {
                let last = entry.passages.compactMap(\.modifiedAt).max() ?? prior.observed
                entry.seal(at: max(prior.observed, last), automatic: true)
                try db.put(entry)
            }
            try db.clearClosing()
        }
    }

    // Local metadata is carried through protection swaps, never exported in a day or synchronized.
    func registerRecovery(_ fingerprint: Data, replacing: Bool = false) throws {
        try Task.checkCancellation()
        guard fingerprint.count == 32 else { throw LockIssue.invalidKey }
        if !replacing, let saved = try db.metadata(Self.recoveryID, as: Data.self) {
            guard saved == fingerprint else { throw LockIssue.invalidKey }
            return
        }
        try db.setMetadata(Self.recoveryID, fingerprint)
    }

    func matchesRecovery(_ fingerprint: Data) throws -> Bool {
        try db.metadata(Self.recoveryID, as: Data.self) == fingerprint
    }

    // A large final publication can still spill the rollback journal. Only
    // readers that hit this store's restore wait. Never retry across a lock.
    var restoreReaders: [UUID: AsyncStream<Void>.Continuation]?
    func readDuringRestore<T>(_ body: () async throws -> T) async throws -> T {
        let source = db, access = media.session.openID
        while true {
            do { return try await body() }
            catch JournalFailure.busy where restoreReaders != nil {
                let id = UUID(), waiter = AsyncStream<Void>.makeStream()
                restoreReaders?[id] = waiter.continuation
                for await _ in waiter.stream {}
                restoreReaders?[id] = nil
                try Task.checkCancellation()
                guard db === source, let access, access == media.session.openID else { throw CancellationError() }
            }
        }
    }

    func days() async throws -> [Day] { try await readDuringRestore { try db.days() } }
    func skyIndex() async throws -> ([Day], [Day: Int]?) {
        try await readDuringRestore { (try db.days(), db.cloudHours) }
    }
    func cloudHours() async throws -> [Day: Int] { try await readDuringRestore { try db.loadCloudHours() } }
    func entry(_ day: Day) async throws -> JournalEntry? { try await readDuringRestore { try db.entry(day) } }

    // The database actor may already be inside a long transaction. Signal
    // demand before queueing on it. Speculative page loads use entry directly.
    private nonisolated let readers = Mutex(0)

    private nonisolated func foreground<T: Sendable>(
        _ read: @Sendable (isolated JournalStore) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        readers.withLock { $0 += 1 }
        defer { readers.withLock { $0 -= 1 } }
        return try await read(self)
    }

    nonisolated func entryForReading(_ day: Day) async throws -> JournalEntry? {
        try await foreground { try await $0.entry(day) }
    }

    var readerWaiting: Bool { readers.withLock { $0 > 0 } }

    private func noteExpiry(_ window: WritingWindow, at now: Date) throws {
        guard closing == nil, let day = session?.day, day < window.yesterday else { return }
        let expiry = Closing(day: day, observed: now)
        try edit { try db.setMetadata("closing", expiry) }
        closing = expiry
    }

    private func finishAbandonedOpening() throws {
        guard session == nil, let closing else { return }
        try Self.finishClosing(closing, in: db)
        self.closing = nil
    }

    /// Keep a durable seal once an older day has been observed. A time-zone change
    /// can move the writing window back, but cannot reopen an already closed page.
    func settle(at now: Date = .now, zone: TimeZone = .current) async throws {
        try await readDuringRestore { try settleNow(at: now, zone: zone) }
    }

    private func settleNow(at now: Date, zone: TimeZone) throws {
        try finishAbandonedOpening()
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        let expired = try db.pendingSeals(before: window.yesterday).filter { $0 != session?.day }
        guard !expired.isEmpty else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        try db.transaction {
            for day in expired {
                guard var entry = try db.entry(day), !entry.isEmpty, entry.sealedAt == nil else { continue }
                let start = calendar.startOfDay(for: entry.day.date(in: zone))
                let cutoff = calendar.date(byAdding: .day, value: 2, to: start) ?? now
                let last = entry.passages.compactMap { $0.modifiedAt ?? $0.beganAt }.max() ?? cutoff
                entry.seal(at: max(cutoff, last), automatic: true)
                try db.put(entry)
            }
        }
    }

    func begin(_ requested: Day? = nil, at now: Date = .now, zone: TimeZone = .current) throws -> EditSession {
        guard session == nil, !db.writesReserved else { throw JournalFailure.busy }
        try settleNow(at: now, zone: zone)
        let window = WritingWindow(now: now, zone: zone)
        let first = requested ?? window.preferred
        if let writingDay, first != writingDay { throw JournalFailure.busy }
        var entry = try db.entry(first) ?? JournalEntry(day: first)
        if requested == nil && entry.sealedAt != nil {
            let second = window.other(than: first)
            entry = try db.entry(second) ?? JournalEntry(day: second)
        }
        guard entry.editable(in: window) else { throw JournalFailure.sealed }
        if writing != nil { writingDay = entry.day }
        return openSession(for: entry)
    }

    private func openSession(for entry: JournalEntry) -> EditSession {
        let ticket = EditSession(entry: entry)
        session = ticket
        lastRevision = -1
        conflicted = false
        return ticket
    }

    private func edit<T>(_ change: () throws -> T) throws -> T {
        guard let session else { throw JournalFailure.expired }
        guard !conflicted else { throw EditConflict() }
        // A locked visit owns a private encrypted snapshot. Its in-memory
        // database is intentionally empty until the writer taps Done.
        if writing != nil { return try db.transaction(change) }
        do { return try db.editTransaction(session, change) }
        catch let conflict as EditConflict {
            conflicted = true
            throw conflict
        }
    }

    // Retain the live editor and its media until the user has copied or
    // explicitly discarded the unsaved work. Never delete the other edit.
    func discardConflictedEdit(_ ticket: EditSession, access: UUID? = nil) throws {
        if let access, access != media.session.openID { throw CancellationError() }
        guard conflicted, session?.id == ticket.id else { throw JournalFailure.expired }
        session = nil
        closing = nil
    }

    // Recheck the exact destination after decoding. No suspension or
    // fallible operation between finishing the old day and opening the new.
    func changeDay(to target: JournalEntry, from ticket: EditSession, parts: [Passage], revision: Int,
                   at now: Date = .now, zone: TimeZone = .current,
                   access: UUID? = nil) throws -> (previous: JournalEntry, next: EditSession) {
        try Task.checkCancellation()
        if let access, access != media.session.openID { throw CancellationError() }
        guard writing == nil else { throw JournalFailure.busy }
        guard session?.id == ticket.id, target.day != ticket.day else { throw JournalFailure.expired }
        try settleNow(at: now, zone: zone)
        guard target.editable(in: WritingWindow(now: now, zone: zone)) else { throw JournalFailure.sealed }
        let previous = try commit(parts, in: ticket, revision: revision, mode: .finish, at: now, zone: zone,
                                  checking: target, access: access)
        return (previous, openSession(for: target))
    }

    func retainedDraftIfExpired(_ ticket: EditSession, at now: Date, zone: TimeZone) throws -> JournalEntry? {
        guard session?.id == ticket.id else { throw JournalFailure.expired }
        try noteExpiry(WritingWindow(now: now, zone: zone), at: now)
        return closing?.day == ticket.day ? session?.entry : nil
    }

    // A delayed image failure can arrive after the writing window closed.
    func abandonOpening(_ ticket: EditSession) throws {
        guard session?.id == ticket.id, lastRevision == -1 else { return }
        session = nil
        try finishAbandonedOpening()
    }

    // Locking may already have closed the database. Only release the exact
    // persisted draft (or an unchanged opening), without writing or sealing.
    func releaseLockedEdit(_ ticket: EditSession, revision: Int) throws {
        guard writing == nil, media.session.locked, !media.hasActiveWrites,
              session?.id == ticket.id, !conflicted, closing == nil, WritingWindow().includes(ticket.day),
              lastRevision == revision || (lastRevision == -1 && revision == 0) else {
            throw JournalFailure.busy
        }
        session = nil
    }

    struct DraftChanged: LocalizedError {
        var errorDescription: String? { "草稿已更新，尚未封存。请确认内容后重新封存。" }
    }

    #if DEBUG
    @TaskLocal static var didCheckOriginals: (@Sendable () async throws -> Void)?
    #endif

    func save(_ parts: [Passage], in ticket: EditSession, revision: Int, mode: SaveMode,
              at now: Date = .now, zone: TimeZone = .current, access: UUID? = nil) async throws -> JournalEntry {
        guard mode == .seal else {
            return try commit(parts, in: ticket, revision: revision, mode: mode, at: now, zone: zone, access: access)
        }
        try Task.checkCancellation()
        guard let grant = access ?? media.session.openID, grant == media.session.openID else { throw CancellationError() }
        guard let current = session, current.id == ticket.id, revision > lastRevision else { throw JournalFailure.expired }
        guard writing == nil else { throw JournalFailure.busy }
        try noteExpiry(WritingWindow(now: now, zone: zone), at: now)
        try db.checkAccess()
        let content = parts.filter { !$0.isEmpty }
        guard !content.isEmpty else { throw JournalFailure.empty }
        let files = (content + current.entry.late).flatMap(\.media)
        let failed = ticket.imageFailures.snapshot
        if !files.isEmpty {
            let source = db, version = lastRevision
            try await media.borrowing(grant).requireOriginals(files, failedImages: failed)
            #if DEBUG
            try await Self.didCheckOriginals?()
            #endif
            try Task.checkCancellation()
            guard source === db, grant == media.session.openID else { throw CancellationError() }
            guard session?.id == ticket.id else { throw JournalFailure.expired }
            // A move changes the live entry without advancing the save revision.
            guard version == lastRevision, current.entry == session?.entry else { throw DraftChanged() }
        }
        return try commit(parts, in: ticket, revision: revision, mode: .seal, at: now, zone: zone,
                          access: grant, verified: (files, failed))
    }

    // The day switch must commit the old draft and open its destination without yielding.
    private func commit(_ parts: [Passage], in ticket: EditSession, revision: Int, mode: SaveMode,
                        at now: Date, zone: TimeZone, checking target: JournalEntry? = nil, access: UUID?,
                        verified: (files: [MediaFile], failed: Set<UUID>)? = nil) throws -> JournalEntry {
        func checkRequest() throws {
            guard let access else { return }
            try Task.checkCancellation()
            guard access == media.session.openID else { throw CancellationError() }
            if let verified {
                let newFailures = ticket.imageFailures.snapshot.subtracting(verified.failed)
                if !newFailures.isEmpty, verified.files.contains(where: { newFailures.contains($0.id) }) {
                    throw MediaVault.IncompleteSeal()
                }
            }
        }
        try checkRequest()
        guard session?.id == ticket.id, revision > lastRevision else { throw JournalFailure.expired }
        try noteExpiry(WritingWindow(now: now, zone: zone), at: now)
        try db.checkAccess()
        guard let previousEntry = session?.entry else { throw JournalFailure.expired }
        var entry = previousEntry
        let previous = try Dictionary(entry.passages.map { ($0.id, $0) }) { _, _ in throw JournalFailure.invalid }
        var normalized: [Passage] = []
        for var p in parts where !p.isEmpty {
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
        // The last live session can finish writing past midnight. Clearing
        // every block cannot silently delete a now read-only day.
        let expired = closing?.day == ticket.day
        if !expired || !normalized.isEmpty {
            try entry.setContent(normalized, at: now)
        }
        if mode == .seal {
            guard let verified, entry.media == verified.files else { throw MediaVault.IncompleteSeal() }
        }
        if !entry.isEmpty && (mode == .seal || (mode == .finish && expired)) {
            entry.seal(at: now, automatic: mode != .seal)
        }
        if let writing {
            if entry != previousEntry { try writing.save(entry, session: media.session) }
            // While typing, the session already holds this revision. Store the
            // encrypted snapshot once and only build the transient reader on Done.
            if mode == .draft {
                lastRevision = revision
                session?.entry = entry
                return entry
            }
        }
        let originals = media.pendingProofs(for: entry)
        try edit {
            if let target, (try db.entry(target.day) ?? JournalEntry(day: target.day)) != target {
                throw JournalFailure.busy
            }
            if expired && mode != .draft {
                if !entry.isEmpty || !entry.removals.isEmpty { try db.put(entry, originals: originals) }
                try db.clearClosing()
            } else if entry != previousEntry || writing != nil || !originals.isEmpty {
                try db.put(entry, draft: mode == .draft, originals: originals)
            } else if mode == .finish {
                try db.finishIndex(entry)
            }
            try checkRequest()
        }
        if expired && mode != .draft { closing = nil }
        media.committed(originals)
        lastRevision = revision
        if mode == .draft { session?.entry = entry }
        else { session = nil }
        return entry
    }

    func remove(_ ticket: EditSession, at now: Date = .now, zone: TimeZone = .current, access: UUID? = nil) throws {
        if let access, access != media.session.openID { throw CancellationError() }
        guard writing == nil else { throw JournalFailure.busy }
        guard let current = session, current.id == ticket.id else { throw JournalFailure.expired }
        var entry = current.entry
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        guard closing == nil, entry.editable(in: window) else { throw JournalFailure.sealed }
        try entry.setContent([], at: now)
        try edit {
            try db.put(entry)
            if let access, access != media.session.openID { throw CancellationError() }
        }
        session = nil
    }

    func move(_ id: UUID, in ticket: EditSession, at now: Date = .now,
              zone: TimeZone = .current) throws -> JournalEntry {
        guard writing == nil else { throw JournalFailure.busy }
        guard let current = session, current.id == ticket.id else { throw JournalFailure.expired }
        let window = WritingWindow(now: now, zone: zone)
        try noteExpiry(window, at: now)
        guard closing == nil else { throw JournalFailure.sealed }
        let other = window.other(than: current.day)
        let updated = try edit {
            var from = current.entry
            let previous = try db.entry(other) ?? JournalEntry(day: other)
            var to = previous
            try from.move(id, to: &to, in: window)
            if try agreement() != nil { try FolderHistory.noteMove(id, from: from, in: db) }
            try db.put(from)
            if previous != to { try db.put(to) }
            return from
        }
        session?.entry = updated
        return updated
    }

    // A paused pass keeps its place in the database. Only the end of an
    // edit or a transfer can wake it. An unresolved reference or a different
    // connection's file lease must not trigger a retry loop.
    private var idleWaiters = [UUID: AsyncStream<Void>.Continuation]()

    private func notifyIdle() {
        guard session == nil, activeTransfers == 0, !idleWaiters.isEmpty else { return }
        for waiter in idleWaiters.values { waiter.finish() }
        idleWaiters.removeAll()
    }

    func maintainLibrary() async throws -> Bool {
        let source = db, access = media.session.openID
        while true {
            try Task.checkCancellation()
            guard db === source, let access, media.session.openID == access else { throw CancellationError() }
            let transfer = transferRevision
            if try await prepareIndex(), try await pruneMedia() { return true }
            if session == nil, activeTransfers == 0 {
                // A transfer that began and ended during a yield invalidated
                // the old file list. It has already sent its idle notification.
                if transfer != transferRevision { continue }
                return false
            }
            let id = UUID(), waiter = AsyncStream<Void>.makeStream()
            idleWaiters[id] = waiter.continuation
            for await _ in waiter.stream {}
            idleWaiters[id] = nil
        }
    }

    @discardableResult
    func prepareIndex() async throws -> Bool {
        while canMaintainLibrary, !Task.isCancelled, try db.indexBatch() {
            await Task.yield()
        }
        while canMaintainLibrary, !Task.isCancelled, try db.upgradeSpelling() {
            await Task.yield()
        }
        try Task.checkCancellation()
        return canMaintainLibrary
    }

    func matches(_ term: String, media: MediaFilter = .all, dates: ClosedRange<Day>? = nil,
                 limit: Int? = nil) async throws -> [Match] {
        try await readDuringRestore { try db.matches(term, media: media, dates: dates, limit: limit) }
    }

    // A prefix of exact hits is final even before all days have been scanned.
    // Release the SQL cursor between complete days so a read or save can proceed.
    nonisolated func searchResults(_ term: String, media: MediaFilter = .all, dates: ClosedRange<Day>? = nil,
                                   first: Int = 24) -> AsyncThrowingStream<[Match], Error> {
        AsyncThrowingStream { stream in
            let search = Task {
                do {
                    try await foreground { store in
                        try await store.readDuringRestore {
                            try await store.publish(term, media: media, dates: dates, first: max(1, first), into: stream)
                        }
                    }
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in search.cancel() }
        }
    }

    private func publish(_ term: String, media: MediaFilter, dates: ClosedRange<Day>?, first: Int,
                         into stream: AsyncThrowingStream<[Match], Error>.Continuation) async throws {
        let search = JournalQuery(term), source = db
        guard !search.empty || media != .all || dates != nil else { stream.yield([]); return }
        var version = db.contentVersion
        var hits = JournalDatabase.SearchHits()
        var before: Day?
        var count = 64
        var shown = 0
        while let window = try db.searchWindow(dates, before: before, count: count) {
            let start = ContinuousClock.now
            try db.collect(search, media: media, dates: window.dates, limit: first, into: &hits) { rows in
                shown = rows.count
                stream.yield(rows)
            }
            guard window.more else { break }
            before = window.dates.lowerBound
            // A page of multilingual long entries costs more than a page of
            // literal misses. Adapt only the next batch, never delay a result.
            let elapsed = ContinuousClock.now - start
            if elapsed > .milliseconds(12) { count = max(4, count / 2) }
            else if elapsed < .milliseconds(3) { count = min(128, count * 2) }
            await Task.yield()
            try Task.checkCancellation()
            guard db === source else { throw CancellationError() }
            if db.contentVersion != version {
                // Never combine excerpts from opposite sides of a local edit.
                version = db.contentVersion
                hits = JournalDatabase.SearchHits()
                before = nil
                shown = 0
            }
        }
        let all = hits.all
        if shown == 0 || all.count > shown { stream.yield(all) }
    }

    func beginTransfer() {
        transferRevision &+= 1
        activeTransfers += 1
    }

    func endTransfer() {
        activeTransfers = max(0, activeTransfers - 1)
        notifyIdle()
    }

    var canMaintainLibrary: Bool { session == nil && activeTransfers == 0 && !media.hasActiveWrites }

    /// Only collect when no editing, backup/restore, media write, or cloud download is active.
    @discardableResult
    func pruneMedia() async throws -> Bool {
        try Task.checkCancellation()
        guard canMaintainLibrary else { return false }
        guard FileManager.default.fileExists(atPath: media.directory.path) else { return true }
        guard try RecordingDraft.pending(in: folder).isEmpty else { return false }
        let source = db, version = try db.version, transfer = transferRevision
        guard let staged = try db.stagedMediaIDs(),
              let retained = try db.mediaReferences() else { return false }
        for (index, file) in try media.storedFiles(includingPartial: true).enumerated() {
            // A large folder must not keep the editor waiting. Even a
            // transfer that finished during a yield invalidates this list.
            if index > 0 && index.isMultiple(of: 64) {
                await Task.yield()
                guard db === source, try db.version == version, transfer == transferRevision else { return false }
            }
            try Task.checkCancellation()
            guard canMaintainLibrary, !media.session.locked else { return false }
            if !MediaVault.isPartial(file) {
                let name = file.lastPathComponent
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      !staged.contains(id.uuidString), !retained.contains(name),
                      MediaFile(id: id, name: name).fileName == name else { continue }
            }
            // Unregistered originals have no SQLite version yet. Keep the file
            // reservation and the database write lock just for the removal.
            do {
                let lease = try DirectoryLease(media.directory, exclusive: true)
                defer { withExtendedLifetime(lease) {} }
                guard canMaintainLibrary, try RecordingDraft.pending(in: folder).isEmpty else { return false }
                guard (try? FileFrames.regularSize(file)) != nil else { continue }
                try db.transaction(ifCurrent: version) { try media.removeOriginal(at: file) }
            } catch JournalFailure.busy { return false }
        }
        return true
    }
}
