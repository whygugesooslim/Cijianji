import Foundation
import CryptoKit

struct SyncAgreement: Codable, Equatable, Sendable {
    let folderID: String
    let installation: UUID
    var link: FolderLink?
    var candidates: Int?
    var recoverGaps: Bool?

    func objectID(for day: Day) -> String {
        let source = Data((installation.uuidString + day.description).utf8)
        return "entry-" + SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
    }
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

    /// Choosing the same folder renews its local authorization without starting a new replica.
    func chooseSync(folderID: String, link: FolderLink?, recoverGaps: Bool = false) throws {
        try Task.checkCancellation()
        guard writing == nil, session == nil else { throw JournalFailure.busy }
        let current = try agreement()
        let reset = current?.folderID != folderID
        guard !reset || (current?.link == nil && link != nil) else { throw FolderFailure.changedFolder }
        var plan = SyncAgreement(folderID: folderID, installation: UUID(), link: link)
        if let current, !reset {
            plan = current
            plan.link = link
            if recoverGaps || (current.link == nil && link != nil) { plan.recoverGaps = true }
        }
        try db.transaction {
            try db.prepareSync(reset: reset)
            if reset { try db.markAllChanged() }
            try Task.checkCancellation()
            try db.setMetadata(Self.folderPlan, plan)
        }
    }

    func synchronize(with remote: any SyncRepository, cipher: SyncCipher, constrained: Bool = false,
                     preparingCleanup: Bool = false, didMerge: @Sendable () async -> Void = {}) async throws {
        guard var plan = try agreement(), plan.link != nil else { return }
        guard plan.folderID == cipher.folderID else { throw FolderFailure.invalidSecret }
        guard !synchronizing, writing == nil, session == nil else { throw JournalFailure.busy }
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }
        var version = db.contentVersion
        func stillCurrent() throws {
            try Task.checkCancellation()
            guard session == nil, db.contentVersion == version else { throw JournalFailure.busy }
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
        if !arrivals.isEmpty {
            try await stagePages(arrivals.sorted(), remote: remote, cipher: cipher, check: stillCurrent)
        }

        if try (preparingCleanup || !missing.isEmpty) &&
            (db.hasUnknownSources || (!missing.isEmpty && !db.currentPages().isDisjoint(with: missing))) {
            // Fill legacy owner mappings on explicit cleanup. A repacked
            // head may also be known before its previous page disappears.
            try await stagePages(available.pages.intersection(seen).sorted(), remote: remote, cipher: cipher,
                                 check: stillCurrent)
        }
        let days = try db.stagedDays()
        var pendingError: Error?
        var unreported = false
        var lastReport: ContinuousClock.Instant?
        func reported() throws {
            unreported = false
            lastReport = .now
            // The reader's refresh can itself seal expired days.
            version = db.contentVersion
            try stillCurrent()
        }

        if !days.isEmpty {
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
                        let merged = try combine(local, incoming)
                        batch.append(IncomingDay(local: local, items: incoming, merged: merged))
                        bytes += next.bytes
                        remaining.removeFirst()
                    }
                    var files = [UUID: RequiredAsset]()
                    var failed = [UUID: Error]()
                    for item in batch where !item.merged.media.isEmpty {
                        for file in item.merged.media {
                            try Task.checkCancellation()
                            do { try require(file, from: item, into: &files) }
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
                        try db.transaction {
                            repeat {
                                try Task.checkCancellation()
                                let day = ready.removeFirst()
                                for item in day.items { try db.finishIncoming(item) }
                                let covered = day.items.contains { $0.snapshot.entry == day.merged }
                                if day.local != day.merged {
                                    try db.put(day.merged, dirty: day.local != nil && !covered)
                                } else if covered {
                                    // Published just before the last process stopped.
                                    // Its verified page is the missing acknowledgement.
                                    try db.acknowledge(day.merged)
                                }
                            } while !ready.isEmpty && !readerWaiting
                        }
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
        if !missing.isEmpty || plan.recoverGaps == true {
            // A missing historical page is harmless only if all its heads
            // are accounted for. A reselected folder can be reseeded from
            // the merged library without clearing any inbox or tombstones.
            let incomplete = try !missing.isEmpty &&
                (db.hasUnknownSources || !db.currentPages().isDisjoint(with: missing))
            guard !incomplete || plan.recoverGaps == true else { throw FolderFailure.missingPage }
            if incomplete, let pendingError { throw pendingError }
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
        let dirty = try db.days(visibleOnly: false, changedOnly: true).filter { !blocked.contains($0) }
        var outgoing = Publication()
        if !dirty.isEmpty {
            try await upload(dirty, plan: plan, originals: available.originals, remote: remote,
                             cipher: cipher, constrained: constrained, state: &outgoing, check: stillCurrent)
            try stillCurrent()
        }
        // A peer may have moved an orphan while this device was offline
        // or its new reference was still in transit. Repair without a new page.
        for file in try db.missingOriginals(among: available.originals, sent: outgoing.handled)
            where FileManager.default.fileExists(atPath: media.url(for: file).path) {
            try await uploadMedia([file], remote: remote, cipher: cipher, state: &outgoing, check: stillCurrent)
            try stillCurrent()
        }
        if let error = pendingError ?? outgoing.problem { throw error }
        if !dirty.isEmpty || !days.isEmpty || plan.candidates != 0 || db.hasOrphans {
            try db.transaction {
                let count = try db.orphanCandidates(at: .now).count
                if plan.candidates != count {
                    plan.candidates = count
                    try db.setMetadata(Self.folderPlan, plan)
                }
            }
        }
    }

    private struct IncomingDay {
        let local: JournalEntry?
        let items: [SyncIncoming]
        let merged: JournalEntry
    }

    /// Small immutable pages share a journal commit. A read failure still
    /// checkpoints the preceding complete pages, never the failing one.
    private func stagePages(_ pages: [String], remote: any SyncRepository, cipher: SyncCipher,
                            check: () throws -> Void) async throws {
        var batch = [(String, [String: Data])]()
        var bytes = 0, entries = 0
        func flush() throws {
            guard !batch.isEmpty else { return }
            try check()
            try db.transaction {
                for (page, records) in batch { try db.stage(records, page: page, cipher: cipher) }
            }
            batch.removeAll(keepingCapacity: true)
            bytes = 0
            entries = 0
        }
        var remaining = pages[...]
        while !remaining.isEmpty {
            try check()
            let ids = Array(remaining.prefix(8))
            let results: SyncResults<[String: Data]>
            do { results = try await remote.readPages(ids) }
            catch { try flush(); throw error }
            try check()
            guard let first = ids.first, results[first] != nil else { throw FolderFailure.invalidObject }
            for page in ids {
                guard let result = results[page] else { break }
                let records: [String: Data]
                do { records = try result.get() }
                catch { try flush(); throw error }
                remaining.removeFirst()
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
    }

    private func combine(_ local: JournalEntry?, _ items: [SyncIncoming]) throws -> JournalEntry {
        var result = local
        for item in items {
            let next = item.snapshot.entry
            result = result?.merging(next) ?? next
        }
        guard let result else { throw JournalFailure.invalid }
        try result.validate()
        return result
    }

    private func require(_ file: MediaFile, from day: IncomingDay, into files: inout [UUID: RequiredAsset]) throws {
        var proof = files[file.id]?.proof
        if let previous = files[file.id], previous.file.fileName != file.fileName { throw JournalFailure.invalid }
        for item in day.items {
            guard let current = item.snapshot.proofs[file.id.uuidString] else { continue }
            guard current.fileName == file.fileName, proof == nil || current == proof else { throw JournalFailure.invalid }
            proof = current
        }
        if let cached = try db.verified(file) {
            guard proof == nil || cached.proof == proof else { throw JournalFailure.invalid }
            proof = cached.proof
        }
        guard proof?.size != 0 else { throw JournalFailure.invalid }
        files[file.id] = RequiredAsset(file: file, proof: proof)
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

    private struct Publication {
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
                        cipher: SyncCipher, constrained: Bool, state: inout Publication,
                        check: () throws -> Void) async throws {
        let revision = try db.nextFolderRevision()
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

    private func publish(_ days: ArraySlice<Day>, revision: Int64, state: inout Publication,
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
            let snapshot = SyncSnapshot(entry: entry, proofs: proofs, revision: revision)
            let value = try cipher.snapshot(snapshot, id: id)
            if !entries.isEmpty, entries.count >= 32 || bytes + value.count > 2 << 20 {
                try await uploadEntries(entries, payloads, remote: remote, check: check)
                entries.removeAll()
                payloads.removeAll()
                bytes = 0
            }
            entries[id] = snapshot
            payloads[id] = value
            bytes += value.count
        }
        if !entries.isEmpty {
            try await uploadEntries(entries, payloads, remote: remote, check: check)
        }
    }

    private func uploadMedia(_ group: [MediaFile], remote: any SyncRepository, cipher: SyncCipher,
                             state: inout Publication, check: () throws -> Void) async throws {
        var values = [String: SyncAsset]()
        var records = [RequiredAsset]()
        for file in group {
            try check()
            do {
                let stamp = try LocalMediaStamp(media.url(for: file))
                let (payload, proof) = try await cipher.encrypt(file, from: media)
                try check()
                guard proof.size > 0 else { throw FolderFailure.localOriginal }
                if let previous = try db.verified(file), previous.proof != proof { throw JournalFailure.invalid }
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
                               remote: any SyncRepository, check: () throws -> Void) async throws {
        try check()
        let page = try await remote.writePage(values)
        try check()
        try db.transaction {
            for (id, item) in entries {
                guard let payload = values[id],
                      try db.advance(id, snapshot: item, payload: payload, page: page) else { throw FolderFailure.invalidObject }
                try db.acknowledge(item.entry)
                try db.track(item.entry, owner: id)
            }
            try db.rememberPage(page)
        }
    }
}

private extension MediaVault {
    @concurrent func originalProof(_ file: MediaFile) async throws -> AttachmentProof {
        let size = try reader(for: file).mediaSize
        return try AttachmentProof(fileName: file.fileName, size: size, digest: Data(digest(url(for: file))))
    }
}
