import Foundation
import CryptoKit

struct SyncAgreement: Codable, Equatable, Sendable {
    let folderID: String
    var installation: UUID
    var link: FolderLink?
    var candidates: Int?
    var recoverGaps: Bool?
    var joiningDrafts: Set<Day>?

    // A picker may outlive a reconnect in another window. Bind the user's
    // confirmation to the old connection, independent of its changing counters.
    struct Connection: Equatable, Sendable {
        let folderID: String?
        let installation: UUID?
        let link: FolderLink?

        init(_ plan: SyncAgreement?) {
            folderID = plan?.folderID
            installation = plan?.installation
            link = plan?.link
        }
    }

    func objectID(for day: Day) -> String {
        let source = Data((installation.uuidString + day.description).utf8)
        return "entry-" + SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
    }
}

/// Counts committed day snapshots, not page reads, retries or peer acknowledgements.
struct SyncChanges: Equatable, Sendable {
    var received = 0
    var written = 0
    var deletions = 0
    var originals = 0
}

private struct RequiredAsset {
    let file: MediaFile
    let proof: AttachmentProof?
    var stamp: LocalMediaStamp?
    var id: String { "media-" + file.id.uuidString }
}

extension JournalStore {
    static let folderPlan = "folder.sync.v1"

    func agreement() throws -> SyncAgreement? {
        try db.metadata(Self.folderPlan, as: SyncAgreement.self)
    }

    private func changeConnection(replacing previous: SyncAgreement.Connection?,
                                  _ change: (SyncAgreement?) throws -> Void) throws {
        try Task.checkCancellation()
        guard writing == nil, session == nil, !synchronizing, !db.writesReserved else { throw JournalFailure.busy }
        try db.transaction {
            let current = try agreement()
            if let previous, SyncAgreement.Connection(current) != previous { throw FolderFailure.changedFolder }
            try change(current)
            try Task.checkCancellation()
        }
    }

    func prepareKeyRecovery(replacing previous: SyncAgreement.Connection) throws {
        try changeConnection(replacing: previous) { _ in
            try FolderWriter.prepareRecovery(in: folder, disconnected: previous.link == nil)
        }
    }

    /// Renew the same writer only when both the folder and this local copy still match.
    func chooseSync(folderID: String, link: FolderLink?, reselected: Bool = false,
                    replacing previous: SyncAgreement.Connection? = nil) throws {
        try changeConnection(replacing: previous) { current in
            let reset = current?.folderID != folderID
            guard !reset || (link != nil && (current?.link == nil || previous != nil)) else {
                throw FolderFailure.changedFolder
            }
            var plan = SyncAgreement(folderID: folderID, installation: UUID(), link: link)
            if let current, !reset {
                plan = current
                plan.link = link
                if reselected || (current.link == nil && link != nil) { plan.recoverGaps = true }
            }
            if link != nil, try !FolderWriter.claim(folder, db: db), !reset {
                plan.installation = UUID()
            }
            try db.prepareSync(reset: reset)
            if reset {
                try db.markAllChanged()
                // Only the open drafts that existed before pairing. A later
                // edit makes the entire day dirty, including old paragraphs.
                let open = try db.days(unsealedOnly: true)
                if !open.isEmpty { plan.joiningDrafts = Set(open) }
            }
            try Task.checkCancellation()
            try db.setMetadata(Self.folderPlan, plan)
        }
    }

    func synchronize(with remote: any SyncRepository, cipher: SyncCipher, constrained: Bool = false,
                     preparingCleanup: Bool = false, didMerge: @Sendable () async -> Void = {}) async throws {
        var changes = SyncChanges()
        try await synchronize(with: remote, cipher: cipher, constrained: constrained,
                              preparingCleanup: preparingCleanup, changes: &changes, didMerge: didMerge)
    }

    func synchronize(with remote: any SyncRepository, cipher: SyncCipher, constrained: Bool = false,
                     preparingCleanup: Bool = false, changes: inout SyncChanges,
                     didMerge: @Sendable () async -> Void = {}) async throws {
        var pass = SyncPass()
        // Completed transactions survive a later failure on a different day.
        defer { changes = pass.changes }
        let connection = ObjectIdentifier(db), external = try db.externalVersion
        guard var plan = try agreement(), plan.link != nil else { return }
        guard plan.folderID == cipher.folderID else { throw FolderFailure.invalidSecret }
        guard !db.writesReserved, !synchronizing, writing == nil, session == nil else { throw JournalFailure.busy }
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }
        var version = db.contentVersion
        func stillCurrent() throws {
            try Task.checkCancellation()
            guard ObjectIdentifier(db) == connection, session == nil, db.contentVersion == version,
                  try db.externalVersion == external else { throw JournalFailure.busy }
            guard try agreement() == plan else { throw FolderFailure.changedFolder }
        }

        try await remote.verify(cipher)
        try stillCurrent()
        let available = try await remote.inventory()
        try stillCurrent()
        try db.ensureSyncSchema()
        let seen = try db.knownPages()
        let missing = seen.subtracting(available.pages)
        let arrivals = available.pages.subtracting(seen)
        var pendingError: Error? = available.hasInvalidPage ? FolderFailure.invalidObject : nil
        if !arrivals.isEmpty {
            let issue = try await stagePages(arrivals.sorted(), remote: remote, cipher: cipher, check: stillCurrent)
            pendingError = pendingError ?? issue
        }

        let legacy = try !missing.isEmpty && db.transaction { try db.relinkMissingPages(missing) }
        if try legacy || ((preparingCleanup || !missing.isEmpty) && db.hasUnknownSources) {
            // Only old indexes can have verified pages with unknown owners.
            let issue = try await stagePages(available.pages.intersection(seen).sorted(), remote: remote,
                                             cipher: cipher, check: stillCurrent)
            pendingError = pendingError ?? issue
            if !missing.isEmpty { _ = try db.transaction { try db.relinkMissingPages(missing) } }
        }
        let incompletePages = pendingError != nil
        let days = try db.stagedDays()
        // Resolve the writer once, before interpreting any passage clocks.
        // A rolled-back legacy database can meet its own future revision.
        try stillCurrent()
        let expected = plan
        plan = try db.transaction {
            guard try db.externalVersion == external else { throw JournalFailure.busy }
            if try FolderWriter.claim(folder, db: db), try !db.hasLaterPublication(of: expected) { return expected }
            var replacement = expected
            replacement.installation = UUID()
            try db.setMetadata(Self.folderPlan, replacement)
            return replacement
        }
        var unreported = false
        var lastReport: ContinuousClock.Instant?
        func reported() throws {
            unreported = false
            lastReport = .now
            // The reader's refresh can itself seal expired days.
            version = db.contentVersion
            try stillCurrent()
        }

        if !days.isEmpty || incompletePages {
            do {
                try await remote.verify(cipher)
                try stillCurrent()
                var remaining = days[...]
                while let first = remaining.first {
                    var batch = [IncomingDay]()
                    var bytes = 0
                    while let next = remaining.first, next.hasMedia == first.hasMedia,
                          batch.isEmpty || (!readerWaiting && batch.count < 32 && bytes + next.bytes <= 2 << 20) {
                        try Task.checkCancellation()
                        let local = try db.entry(next.day)
                        let incoming = try db.snapshots(next.day, cipher: cipher)
                        bytes += next.bytes
                        remaining.removeFirst()
                        do {
                            batch.append(try combine(local, incoming, plan: plan))
                        } catch let issue as FolderFailure {
                            // Neither acknowledge the incoming heads nor publish
                            // over them. Their pending references protect media.
                            switch issue {
                            case .sealConflict, .writingConflict: pendingError = pendingError ?? issue
                            default: throw issue
                            }
                        }
                    }
                    var files = [UUID: RequiredAsset]()
                    var failed = [UUID: Error]()
                    for item in batch where !item.merged.media.isEmpty {
                        for file in item.merged.media {
                            try Task.checkCancellation()
                            do { try require(file, items: item.items, into: &files) }
                            catch JournalFailure.invalid { failed[file.id] = JournalFailure.invalid }
                        }
                    }
                    if !files.isEmpty {
                        let unique = files.values.filter { failed[$0.file.id] == nil }.sorted { $0.id < $1.id }
                        let failures = try await download(unique, remote: remote, cipher: cipher,
                                                    constrained: constrained, check: stillCurrent)
                        failed.merge(failures) { first, _ in first }
                        try await remote.verify(cipher)
                        try stillCurrent()
                    }
                    if pendingError == nil { pendingError = failed.values.first }
                    // Never expose a partial day. One damaged original leaves only
                    // its dependents in the inbox, including their protected files.
                    var ready = batch.filter { day in
                        failed.isEmpty || !day.merged.media.contains { failed[$0.id] != nil }
                    }[...]
                    while !ready.isEmpty {
                        var received = 0, deletions = 0
                        try db.transaction {
                            guard try db.externalVersion == external else { throw JournalFailure.busy }
                            repeat {
                                try Task.checkCancellation()
                                let day = ready.removeFirst()
                                for item in day.items { try db.finishIncoming(item) }
                                try day.history.save(day.merged.day, to: db)
                                if !incompletePages, plan.joiningDrafts?.remove(day.merged.day) != nil {
                                    if plan.joiningDrafts?.isEmpty == true { plan.joiningDrafts = nil }
                                    try db.setMetadata(Self.folderPlan, plan)
                                }
                                let covered = day.items.contains { $0.snapshot.entry == day.merged }
                                if day.local != day.merged {
                                    // A prior download is not a local edit. The same
                                    // heads can arrive together or in separate passes.
                                    let pending = try day.local != nil && !covered && db.needsUpload(day.merged.day)
                                    try db.put(day.merged, dirty: pending)
                                    if day.merged.isEmpty { deletions += 1 } else { received += 1 }
                                } else if covered {
                                    // Published just before the last process stopped.
                                    // Its verified page is the missing acknowledgement.
                                    try db.acknowledge(day.merged)
                                }
                            } while !ready.isEmpty && !readerWaiting
                        }
                        pass.changes.received += received
                        pass.changes.deletions += deletions
                        if version != db.contentVersion { version = db.contentVersion; unreported = true }
                        // A refresh may seal any other day. Never carry a
                        // precomputed merge across that change of version.
                        if ready.isEmpty, unreported, lastReport.map({ $0.duration(to: .now) >= .milliseconds(350) }) ?? true {
                            await didMerge()
                            try reported()
                        }
                        await Task.yield()
                        try stillCurrent()
                    }
                }
                if unreported { await didMerge(); try reported() }
            } catch {
                if unreported { await didMerge() }
                throw error
            }
        }

        if pendingError == nil, !days.isEmpty { try db.clearStage() }
        // A missing current head still requires explicit reselection, even
        // if a different page failed. Never reseed from a partial inventory.
        let incomplete = try !missing.isEmpty &&
            (db.hasUnknownSources || !db.currentPages().isDisjoint(with: missing))
        if incomplete, case FolderFailure.waiting? = pendingError { throw FolderFailure.waiting }
        guard !incomplete || plan.recoverGaps == true else { throw FolderFailure.missingPage }
        if incomplete, let pendingError { throw pendingError }
        if !incompletePages && (!missing.isEmpty || plan.recoverGaps == true) {
            try await remote.verify(cipher)
            try stillCurrent()
            try db.transaction {
                try db.forgetPages(missing)
                if incomplete {
                    try db.reseedMissingSources()
                    try db.markAllChanged()
                }
                if plan.recoverGaps == true {
                    plan.recoverGaps = nil
                    try db.setMetadata(Self.folderPlan, plan)
                }
            }
        }
        if preparingCleanup, pendingError == nil { try db.retireOwnReferences(plan) }
        let blocked = try pendingError == nil ? Set<Day>() : Set(db.stagedDays().map(\.day))
        // An interrupted day keeps its first-merge rule through a restart.
        if !incompletePages, let drafts = plan.joiningDrafts, !drafts.isSubset(of: blocked) {
            let waiting = drafts.intersection(blocked)
            plan.joiningDrafts = waiting.isEmpty ? nil : waiting
            try db.setMetadata(Self.folderPlan, plan)
        }
        let dirty = try db.days(visibleOnly: false, changedOnly: true).filter { !blocked.contains($0) }
        if !dirty.isEmpty {
            try await upload(dirty, plan: plan, originals: available.originals, remote: remote,
                             cipher: cipher, constrained: constrained, state: &pass, check: stillCurrent)
            try stillCurrent()
        }
        // A peer may have moved an orphan while this device was offline
        // or its new reference was still in transit. Repair without a new page.
        for file in try db.missingOriginals(among: available.originals, sent: pass.handled)
            where FileManager.default.fileExists(atPath: media.url(for: file).path) {
            try await uploadMedia([file], remote: remote, cipher: cipher, state: &pass, check: stillCurrent)
            try stillCurrent()
        }
        if let error = pendingError ?? pass.problem { throw error }
        if !dirty.isEmpty || !days.isEmpty || plan.candidates != 0 || db.hasOrphans {
            try db.transaction {
                let count = try db.orphanCandidates(at: .now, present: available.originals).count
                if plan.candidates != count {
                    plan.candidates = count
                    try db.setMetadata(Self.folderPlan, plan)
                }
            }
        }
    }

    struct IncomingDay {
        let local: JournalEntry?
        let items: [SyncIncoming]
        let merged: JournalEntry
        let history: FolderHistory
        let branches: [UUID: [Data: Passage]]
    }

    /// Only errors attributable to one immutable page may be deferred.
    /// Cancellation, database, access and folder identity errors remain fatal.
    private static func pageIssue(_ error: Error) throws -> Error {
        try Task.checkCancellation()
        switch error {
        case FolderFailure.invalidObject, FolderFailure.waiting, JournalFailure.invalid: return error
        case CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile: return FolderFailure.waiting
        case is DecodingError, BackupCipher.Failure.invalidData, CocoaError.fileReadCorruptFile:
            return FolderFailure.invalidObject
        default: throw error
        }
    }

    /// Pages share a commit, but no partial page may change a head, its media
    /// references or the inbox. Unacknowledged pages return on the next sync.
    private func stagePages(_ pages: [String], remote: any SyncRepository, cipher: SyncCipher,
                            check: () throws -> Void) async throws -> Error? {
        var batch = [(String, [String: Data])]()
        var bytes = 0, entries = 0
        var problem: Error?
        func flush() throws {
            guard !batch.isEmpty else { return }
            try check()
            try db.transaction {
                for (page, records) in batch {
                    try db.execute("SAVEPOINT sync_page")
                    do { try db.stage(records, page: page, cipher: cipher) }
                    catch {
                        let issue = try Self.pageIssue(error)
                        try db.execute("ROLLBACK TO sync_page")
                        problem = problem ?? issue
                    }
                    try db.execute("RELEASE sync_page")
                }
            }
            batch.removeAll(keepingCapacity: true)
            bytes = 0
            entries = 0
        }
        var remaining = pages[...]
        var individual = 0
        while !remaining.isEmpty {
            try check()
            let ids = Array(remaining.prefix(individual > 0 ? 1 : 8))
            let results: SyncResults<[String: Data]>
            do { results = try await remote.readPages(ids) }
            catch {
                try flush()
                let issue = try Self.pageIssue(error)
                // A provider can fail the coordinated group before naming a file.
                if ids.count > 1 { individual = ids.count; continue }
                results = [ids[0]: .failure(issue)]
            }
            try check()
            guard let first = ids.first, results[first] != nil else { throw FolderFailure.invalidObject }
            for page in ids {
                guard let result = results[page] else { break }
                remaining.removeFirst()
                if individual > 0 { individual -= 1 }
                let records: [String: Data]
                do { records = try result.get() }
                catch {
                    try flush()
                    let issue = try Self.pageIssue(error)
                    problem = problem ?? issue
                    continue
                }
                let count = records.values.reduce(0) { $0 + $1.count }
                if batch.count == 8 || bytes + count > 2 << 20 || entries + records.count > 32 || readerWaiting {
                    try flush()
                }
                batch.append((page, records))
                bytes += count
                entries += records.count
                if entries >= 32 || bytes >= 2 << 20 { try flush() }
            }
        }
        try flush()
        return problem
    }

    // Automatic sync, review and confirmation all decide from the same
    // sealed versions, first-pairing state and per-passage history.
    func combine(_ local: JournalEntry?, _ items: [SyncIncoming], plan: SyncAgreement,
                 keeping: Bool = false) throws -> IncomingDay {
        var result = local
        for item in items {
            let next = item.snapshot.entry
            result = result?.merging(next) ?? next
        }
        guard var result else { throw JournalFailure.invalid }
        // On first pairing a local paragraph can predate a peer's unrelated
        // seal. Protect it from a later live deletion with a replay receipt,
        // without claiming that the peer ever sealed this paragraph.
        if plan.joiningDrafts?.contains(result.day) == true, let local, local.sealedAt == nil, let seal = result.manualSeal,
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
        try result.validate()
        var sources = items.map(\.snapshot.entry)
        if let local { sources.append(local) }
        guard result.preservesSeals(from: sources) else { throw FolderFailure.sealConflict(result.day) }
        let decision = try FolderHistory.read(result.day, from: db)
            .merging(local, with: items, result: result, owner: plan.objectID(for: result.day), db: db, keeping: keeping)
        return IncomingDay(local: local, items: items, merged: result, history: decision.history, branches: decision.branches)
    }

    private func require(_ file: MediaFile, items: [SyncIncoming], into files: inout [UUID: RequiredAsset]) throws {
        var proof = files[file.id]?.proof
        if let previous = files[file.id], previous.file.fileName != file.fileName { throw JournalFailure.invalid }
        for item in items {
            guard let current = item.snapshot.proofs[file.id.uuidString] else { continue }
            guard current.fileName == file.fileName, proof == nil || current == proof else { throw JournalFailure.invalid }
            proof = current
        }
        if let known = try db.originalRecord(file.id, named: file.fileName) {
            guard proof == nil || known.proof == proof else { throw JournalFailure.invalid }
            // A purely local reference has not yet been sent to this folder.
            if proof == nil && known.stamp != nil { proof = known.proof }
        }
        guard proof?.size != 0 else { throw JournalFailure.invalid }
        files[file.id] = RequiredAsset(file: file, proof: proof)
    }

    // A reviewed page may reference a local-only original, an incoming original
    // or both. Reuse the normal bounded download path and compare every proof.
    func reviewOriginals(_ originals: [MediaFile], items: [SyncIncoming], remote: any SyncRepository,
                         cipher: SyncCipher, check: () throws -> Void) async throws -> [UUID: AttachmentProof] {
        var files = [UUID: RequiredAsset]()
        for file in originals {
            try require(file, items: items, into: &files)
        }
        let failures = try await download(Array(files.values), remote: remote, cipher: cipher,
                                          constrained: true, check: check)
        if let error = failures.values.first { throw error }
        try check()
        var proofs = [UUID: AttachmentProof]()
        for (id, item) in files {
            guard let proof = try db.originalProof(item.file.fileName),
                  item.proof == nil || item.proof == proof else { throw FolderFailure.localOriginal }
            proofs[id] = proof
        }
        return proofs
    }

    // Two originals per request, or one large file. Encryption and I/O run
    // off the store actor, so opening the editor can cancel the next batch.
    private var mediaLimit: Int {
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? 1 : 2
    }
    private static let mediaBudget: UInt64 = 8 << 20

    // If an original changed on disk, verify its bytes before reusing a
    // previous acknowledgement. Never substitute a different file.
    private func verifiedProof(_ file: MediaFile, expected: AttachmentProof? = nil,
                               check: () throws -> Void) async throws -> AttachmentProof? {
        let cached = try db.verified(file)
        guard let proof = expected ?? cached?.proof else { return nil }
        guard proof.size > 0 else { throw FolderFailure.localOriginal }
        guard cached == nil || cached?.proof == proof else { throw JournalFailure.invalid }
        let url = media.url(for: file)
        let stamp = try LocalMediaStamp(url)
        if cached?.stamp != stamp {
            guard try await media.originalProof(file) == proof, try LocalMediaStamp(url) == stamp else {
                throw JournalFailure.invalid
            }
            try check()
            try db.confirm(file, proof: proof, stamp: stamp)
        }
        return proof
    }

    private func download(_ files: [RequiredAsset], remote: any SyncRepository, cipher: SyncCipher,
                          constrained: Bool, check: () throws -> Void) async throws -> [UUID: Error] {
        var failed = [UUID: Error]()
        var missing = [RequiredAsset]()
        for (index, item) in files.enumerated() {
            try Task.checkCancellation()
            if index > 0 && index.isMultiple(of: 32) {
                await Task.yield()
                try check()
            }
            let local = media.url(for: item.file)
            do {
                if FileManager.default.fileExists(atPath: local.path) {
                    if let proof = item.proof {
                        _ = try await verifiedProof(item.file, expected: proof, check: check)
                    }
                } else {
                    guard item.proof != nil else { throw JournalFailure.unavailableMedia }
                    missing.append(item)
                }
            } catch {
                try check()
                if error is CancellationError { throw error }
                failed[item.file.id] = error
            }
        }
        var waiting = ArraySlice(missing)
        while let first = waiting.popFirst() {
            try check()
            var group = [first]
            if let next = waiting.first, !constrained, mediaLimit > 1,
               let a = first.proof?.size, let b = next.proof?.size {
                let bytes = try FileFrames.encryptedSize(a)
                let more = try FileFrames.encryptedSize(b)
                if bytes <= Self.mediaBudget, more <= Self.mediaBudget - bytes {
                    group.append(waiting.removeFirst())
                }
            }
            let received = try await fetch(group, from: remote)
            try check()
            for item in group {
                do {
                    guard let result = received[item.id], let proof = item.proof else { throw JournalFailure.unavailableMedia }
                    try await cipher.receive(result.get(), file: item.file, proof: proof, into: media)
                    try check()
                    try db.confirm(item.file, proof: proof, stamp: LocalMediaStamp(media.url(for: item.file)))
                } catch {
                    try check()
                    if error is CancellationError { throw error }
                    failed[item.file.id] = error
                }
            }
        }
        return failed
    }

    private func fetch(_ group: [RequiredAsset], from remote: any SyncRepository) async throws -> SyncResults<SyncAsset> {
        var sizes = [String: UInt64]()
        for item in group {
            guard let proof = item.proof else { throw JournalFailure.unavailableMedia }
            sizes[item.id] = try FileFrames.encryptedSize(proof.size)
        }
        return try await remote.fetchMedia(sizes)
    }

    private struct SyncPass {
        var changes = SyncChanges()
        var handled = Set<UUID>()
        var blocked = Set<UUID>()
        var problem: Error?

        mutating func postpone(_ file: MediaFile, _ error: Error) throws {
            // Only per-file failures may pass. Stop immediately on a changed
            // folder, a locked store, cancellation or a failed transaction.
            let reason: Error
            switch error {
            case JournalFailure.unavailableMedia, BackupCipher.Failure.invalidData,
                 CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile:
                reason = FolderFailure.localOriginal
            case JournalFailure.invalid, FolderFailure.localOriginal,
                 FolderFailure.waiting, FolderFailure.invalidObject:
                reason = error
            default: throw error
            }
            blocked.insert(file.id)
            if problem == nil { problem = reason }
        }
    }

    private func upload(_ dirty: [Day], plan: SyncAgreement, originals: Set<String>, remote: any SyncRepository,
                        cipher: SyncCipher, constrained: Bool, state: inout SyncPass,
                        check: () throws -> Void) async throws {
        let revision = try db.nextFolderRevision(in: folder)
        // Publish complete text batches before handling a long media backlog.
        // A small edit stays in one page and avoids the extra index scan.
        let split = dirty.count > 32
        let possible = split ? Set(try db.daysWithPossibleMedia(changedOnly: true)) : []
        var remaining = dirty[...]
        if split {
            try await publish(dirty.filter { !possible.contains($0) }[...], revision: revision, state: &state,
                              plan: plan, remote: remote, cipher: cipher, check: check)
            remaining = dirty.filter { possible.contains($0) }[...]
        }
        while !remaining.isEmpty {
            try check()
            let batch = remaining.prefix(32)
            var group = [MediaFile]()
            var volume: UInt64 = 0
            for day in batch {
                try check()
                guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
                for file in entry.media where state.handled.insert(file.id).inserted {
                    let size: UInt64
                    do {
                        let proof = try await verifiedProof(file, check: check)
                        if proof != nil, originals.contains("media-" + file.id.uuidString) { continue }
                        let stored = try FileFrames.regularSize(media.url(for: file))
                        guard stored > 0 else { throw FolderFailure.localOriginal }
                        size = try media.session.read() == nil ? FileFrames.encryptedSize(stored) : stored
                    } catch {
                        try check()
                        try state.postpone(file, error)
                        continue
                    }
                    if !group.isEmpty, constrained || group.count >= mediaLimit ||
                        volume > Self.mediaBudget || size > Self.mediaBudget - volume {
                        try await uploadMedia(group, remote: remote, cipher: cipher, state: &state, check: check)
                        group.removeAll(keepingCapacity: true)
                        volume = 0
                    }
                    group.append(file)
                    volume += size
                }
            }
            if !group.isEmpty {
                try await uploadMedia(group, remote: remote, cipher: cipher, state: &state, check: check)
            }
            try await publish(batch, revision: revision, state: &state, plan: plan,
                              remote: remote, cipher: cipher, check: check)
            remaining.removeFirst(batch.count)
        }
    }

    private func publish(_ days: ArraySlice<Day>, revision: Int64, state: inout SyncPass,
                         plan: SyncAgreement, remote: any SyncRepository,
                         cipher: SyncCipher, check: () throws -> Void) async throws {
        var entries = [String: SyncSnapshot]()
        var payloads = [String: Data]()
        var bytes = 0
        dates: for (index, day) in days.enumerated() {
            if index > 0 && index.isMultiple(of: 16) { await Task.yield() }
            try check()
            guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
            var proofs = [String: AttachmentProof]()
            for file in entry.media {
                if state.blocked.contains(file.id) { continue dates }
                do {
                    guard let proof = try await verifiedProof(file, check: check) else { throw FolderFailure.localOriginal }
                    proofs[file.id.uuidString] = proof
                } catch {
                    try check()
                    try state.postpone(file, error)
                    continue dates
                }
            }
            let id = plan.objectID(for: day)
            let snapshot = try FolderHistory.read(day, from: db)
                .publishing(entry, proofs: proofs, owner: id, revision: revision)
            let value = try cipher.snapshot(snapshot, id: id)
            if !entries.isEmpty, entries.count >= 32 || bytes + value.count > 2 << 20 {
                try await uploadEntries(entries, payloads, remote: remote, changes: &state.changes, check: check)
                entries.removeAll()
                payloads.removeAll()
                bytes = 0
            }
            entries[id] = snapshot
            payloads[id] = value
            bytes += value.count
        }
        if !entries.isEmpty {
            try await uploadEntries(entries, payloads, remote: remote, changes: &state.changes, check: check)
        }
    }

    private func uploadMedia(_ group: [MediaFile], remote: any SyncRepository, cipher: SyncCipher,
                             state: inout SyncPass, check: () throws -> Void) async throws {
        var values = [String: SyncAsset]()
        var records = [RequiredAsset]()
        for file in group {
            try check()
            do {
                let stamp = try LocalMediaStamp(media.url(for: file))
                let expected = try db.originalProof(file.fileName)
                let (payload, proof) = try await cipher.encrypt(file, from: media, expected: expected)
                try check()
                let item = RequiredAsset(file: file, proof: proof, stamp: stamp)
                records.append(item)
                values[item.id] = payload
            } catch {
                try check()
                try state.postpone(file, error)
            }
        }
        guard !records.isEmpty else { return }
        try check()
        let saved = try await remote.saveMedia(values)
        try check()
        func acknowledge(_ item: RequiredAsset) throws {
            guard let proof = item.proof, let stamp = item.stamp,
                  try LocalMediaStamp(media.url(for: item.file)) == stamp else { throw JournalFailure.invalid }
            try db.confirm(item.file, proof: proof, stamp: stamp)
        }
        var readBack = [RequiredAsset]()
        for record in records {
            guard let result = saved[record.id] else { throw FolderFailure.invalidObject }
            do {
                try result.get()
                try acknowledge(record)
                state.changes.originals += 1
            } catch FolderFailure.exists {
                readBack.append(record)
            } catch { try state.postpone(record.file, error) }
        }
        if !readBack.isEmpty {
            let received = try await fetch(readBack, from: remote)
            try check()
            for record in readBack {
                do {
                    guard let value = received[record.id], let proof = record.proof else { throw FolderFailure.invalidObject }
                    try await cipher.receive(value.get(), file: record.file, proof: proof, into: nil)
                    try check()
                    try acknowledge(record)
                } catch {
                    try check()
                    try state.postpone(record.file, error)
                }
            }
        }
    }

    private func uploadEntries(_ entries: [String: SyncSnapshot], _ values: [String: Data],
                               remote: any SyncRepository, changes: inout SyncChanges,
                               check: () throws -> Void) async throws {
        try check()
        let page = try await remote.writePage(values)
        let copy = FolderPage(id: page, width: values.count)
        try check()
        var deletions = 0
        try db.transaction {
            try check()
            for (id, item) in entries {
                guard let payload = values[id],
                      try db.advance(id, snapshot: item, payload: payload, page: copy) else { throw FolderFailure.invalidObject }
                try db.acknowledge(item.entry)
                try FolderHistory.acknowledge(item, in: db)
                try db.track(item.entry, owner: id)
                if item.entry.isEmpty { deletions += 1 }
            }
            try db.rememberPage(page)
        }
        changes.written += entries.count - deletions
        changes.deletions += deletions
    }
}

private extension MediaVault {
    @concurrent func originalProof(_ file: MediaFile) async throws -> AttachmentProof {
        try proof(file.fileName)
    }
}
