import Foundation
import CryptoKit

struct CloudAgreement: Codable, Equatable, Sendable {
    let account: String
    let installation: UUID
    var enabled: Bool
    var cursor: Data?
    var format: Int? = 2
    var legacyCursor: Data?
    var verifyingLegacy: Bool?
    var pendingLegacyCursor: Data?
    var candidates: Int?

    func objectID(for day: Day) -> String {
        let source = Data((installation.uuidString + day.description).utf8)
        return "entry-" + SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
    }
}

private struct RequiredAsset {
    let file: MediaFile
    let proof: AttachmentProof?
    var legacy = false
    var stamp: LocalMediaStamp?
    var id: String { "media-" + file.id.uuidString }
}

extension JournalStore {
    func agreement() throws -> CloudAgreement? {
        try db.metadata("sync.v2", as: CloudAgreement.self) ?? db.metadata("sync", as: CloudAgreement.self)
    }

    func chooseSync(enabled: Bool, account: String) throws {
        try Task.checkCancellation()
        let current = try agreement()
        let reset = current?.account != account || current?.format != 2
        var plan = CloudAgreement(account: account, installation: UUID(), enabled: enabled)
        if let current, !reset { plan = current }
        plan.enabled = enabled
        try db.transaction {
            try db.prepareSync(reset: reset)
            if reset { try db.markAllChanged() }
            if current?.format == nil, let current {
                // An old client must not accidentally reuse a V2 token or write
                // new plaintext snapshots after a downgrade on this device.
                struct Paused: Codable {
                    let account: String
                    let installation: UUID
                    var enabled = false
                    var media: [UUID] = []
                }
                try db.setMetadata("sync", Paused(account: current.account, installation: current.installation))
            }
            try Task.checkCancellation()
            try db.setMetadata("sync.v2", plan)
        }
    }

    func synchronize(with remote: any JournalCloud, cipher: CloudCipher, constrained: Bool = false,
                     didMerge: @Sendable () async -> Void = {}) async throws {
        guard var plan = try agreement(), plan.enabled else { return }
        guard plan.format == 2, plan.account == cipher.account else { throw CloudVault.Failure.invalidSecret }
        guard !synchronizing, session == nil else { throw JournalFailure.busy }
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }
        var version = db.contentVersion
        func stillCurrent() throws {
            try Task.checkCancellation()
            guard session == nil, db.contentVersion == version else { throw JournalFailure.busy }
            guard try agreement() == plan else { throw CloudVault.Failure.changedAccount }
        }
        guard try await remote.accountID() == plan.account else { throw CloudVault.Failure.changedAccount }
        try stillCurrent()
        guard let verifier = try await remote.verifier() else { throw CloudVault.Failure.resetKeys }
        try cipher.confirm(verifier)
        try stillCurrent()

        // The protected inbox keeps only one copy of each remote snapshot.
        // A restart resumes after the last validated page, never a partial page.
        let previousLegacy = plan.pendingLegacyCursor ?? plan.legacyCursor
        var stage = try db.metadata("sync.staged", as: CloudStaging.self)
            ?? CloudStaging(cursor: plan.cursor, legacy: previousLegacy, tracksMedia: true)
        for legacy in [true, false] {
            var cursor = legacy ? stage.legacy : stage.cursor
            var restarted = false
            while true {
                let batch: CloudBatch
                do { batch = try await remote.changes(since: cursor, legacy: legacy) }
                catch CloudVault.Failure.expiredToken where !restarted {
                    try stillCurrent()
                    restarted = true
                    cursor = nil
                    if legacy { stage.legacy = nil } else { stage.cursor = nil }
                    try db.transaction {
                        try db.restartStage(legacy: legacy)
                        try db.setMetadata("sync.staged", stage)
                    }
                    continue
                }
                try stillCurrent()
                guard !batch.more || (batch.token != nil && batch.token != cursor) else {
                    throw CloudVault.Failure.invalidObject
                }
                if batch.token != cursor || !batch.records.isEmpty {
                    cursor = batch.token
                    if legacy { stage.legacy = cursor } else { stage.cursor = cursor }
                    try db.transaction {
                        try db.stage(batch, legacy: legacy, cipher: cipher)
                        try db.setMetadata("sync.staged", stage)
                    }
                }
                if !batch.more { break }
            }
        }

        let days = try db.stagedDays()
        if !days.isEmpty {
            let files = try await requiredAssets(days, cipher: cipher, check: stillCurrent)
            try await download(files, remote: remote, cipher: cipher, constrained: constrained, check: stillCurrent)
            try stillCurrent()
        }
        let staged = try db.metadata("sync.staged", as: CloudStaging.self)
        if !days.isEmpty || stage.cursor != plan.cursor || stage.legacy != previousLegacy || staged != nil {
            plan = try await commitChanges(days, stage: stage, plan: plan, cipher: cipher, check: stillCurrent)
            if version != db.contentVersion {
                // Committed pages must be visible even if an upload later fails.
                // Refresh may seal expired days. Take the outgoing snapshot afterwards.
                await didMerge()
                version = db.contentVersion
                try stillCurrent()
            }
        }
        let dirty = try db.days(visibleOnly: false, changedOnly: true)
        try await upload(dirty, plan: plan, remote: remote, cipher: cipher, constrained: constrained, check: stillCurrent)
        try stillCurrent()
        if !dirty.isEmpty || !days.isEmpty || plan.verifyingLegacy == true || plan.candidates != 0 || db.hasOrphans {
            try db.transaction {
                let count = try db.orphanCandidates(at: .now).count
                if plan.verifyingLegacy == true || plan.candidates != count {
                    if let verified = plan.pendingLegacyCursor { plan.legacyCursor = verified }
                    plan.verifyingLegacy = nil
                    plan.pendingLegacyCursor = nil
                    plan.candidates = count
                    try db.setMetadata("sync.v2", plan)
                }
            }
        }
    }

    // Keep the final cursor, all days and their references atomic. A tap
    // interrupts only this local transaction, never a validated download.
    private func commitChanges(_ days: [Day], stage: CloudStaging, plan: CloudAgreement,
                               cipher: CloudCipher, check: () throws -> Void) async throws -> CloudAgreement {
        struct ReaderWaiting: Error {}
        var quietPeriod = Duration.milliseconds(250)
        while true {
            do {
                return try db.transaction {
                    var next = plan
                    for day in days {
                        try Task.checkCancellation()
                        if readerWaiting { throw ReaderWaiting() }
                        let local = try db.entry(day)
                        let incoming = try db.snapshots(day, cipher: cipher)
                        let merged = try combine(local, incoming)
                        let migrating = incoming.contains(where: \.legacy)
                        if migrating { next.verifyingLegacy = true }
                        for item in incoming { try db.track(item.snapshot.entry, owner: item.id) }
                        if local != merged || migrating {
                            try db.put(merged, dirty: migrating || local != nil)
                        }
                    }
                    next.cursor = stage.cursor
                    if next.verifyingLegacy == true { next.pendingLegacyCursor = stage.legacy }
                    else { next.legacyCursor = stage.legacy }
                    try db.clearStage()
                    try Task.checkCancellation()
                    try db.setMetadata("sync.v2", next)
                    return next
                }
            } catch is ReaderWaiting {
                try await yieldToReaders(quietPeriod: quietPeriod)
                try check()
                quietPeriod = min(quietPeriod * 2, .seconds(2))
            }
        }
    }

    private func combine(_ local: JournalEntry?, _ items: [CloudIncoming]) throws -> JournalEntry {
        var result = local
        for item in items {
            let next = item.snapshot.entry
            result = result?.merging(next) ?? next
        }
        guard let result else { throw JournalFailure.invalid }
        try result.validate()
        return result
    }

    private func requiredAssets(_ days: [Day], cipher: CloudCipher,
                                check: () throws -> Void) async throws -> [RequiredAsset] {
        var files = [UUID: RequiredAsset]()
        for (index, day) in days.enumerated() {
            try Task.checkCancellation()
            if index > 0 && index.isMultiple(of: 16) {
                await Task.yield()
                try check()
            }
            let incoming = try db.snapshots(day, cipher: cipher)
            let merged = try combine(db.entry(day), incoming)
            let legacyIDs = Set(incoming.filter(\.legacy).flatMap { $0.snapshot.entry.media.map(\.id) })
            for file in merged.media {
                var proof = files[file.id]?.proof
                if let previous = files[file.id], previous.file.fileName != file.fileName { throw JournalFailure.invalid }
                for item in incoming {
                    guard let current = item.snapshot.proofs[file.id.uuidString] else { continue }
                    guard current.fileName == file.fileName, proof == nil || current == proof else {
                        throw JournalFailure.invalid
                    }
                    proof = current
                }
                if let cached = try db.verified(file) {
                    guard proof == nil || cached.proof == proof else { throw JournalFailure.invalid }
                    proof = cached.proof
                }
                let legacy = legacyIDs.contains(file.id) || files[file.id]?.legacy == true
                files[file.id] = RequiredAsset(file: file, proof: proof, legacy: proof == nil && legacy)
            }
        }
        return files.values.sorted { $0.id < $1.id }
    }

    // Two originals per request, or one large file. Encryption and I/O run
    // off the store actor, so opening the editor can cancel the next batch.
    private var mediaLimit: Int {
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? 1 : 2
    }
    private static let mediaBudget: UInt64 = 8 << 20

    // If an original changed on disk, verify its bytes before reusing a
    // previous cloud acknowledgement. Never substitute a different file.
    private func verifiedProof(_ file: MediaFile, expected: AttachmentProof? = nil,
                               check: () throws -> Void) async throws -> AttachmentProof? {
        let cached = try db.verified(file)
        guard let proof = expected ?? cached?.proof else { return nil }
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

    private func download(_ files: [RequiredAsset], remote: any JournalCloud, cipher: CloudCipher,
                          constrained: Bool, check: () throws -> Void) async throws {
        var missing = [RequiredAsset]()
        for (index, item) in files.enumerated() {
            try Task.checkCancellation()
            if index > 0 && index.isMultiple(of: 32) {
                await Task.yield()
                try check()
            }
            let local = media.url(for: item.file)
            if FileManager.default.fileExists(atPath: local.path) {
                if let proof = item.proof {
                    _ = try await verifiedProof(item.file, expected: proof, check: check)
                } else if item.legacy {
                    // A V1 snapshot has no signed digest. Compare a colliding
                    // local UUID with the old original before migrating it.
                    let proof = try await media.originalProof(item.file)
                    try check()
                    missing.append(RequiredAsset(file: item.file, proof: proof, legacy: true))
                }
            } else {
                guard item.proof != nil || item.legacy else { throw JournalFailure.unavailableMedia }
                missing.append(item)
            }
        }
        for legacy in [false, true] {
            var waiting = ArraySlice(missing.filter { $0.legacy == legacy })
            while let first = waiting.first {
                try check()
                var group = [first]
                waiting.removeFirst()
                if let next = waiting.first, !constrained, mediaLimit > 1,
                   let a = first.proof?.size, let b = next.proof?.size {
                    let bytes = try legacy ? a : FileFrames.encryptedSize(a)
                    let more = try legacy ? b : FileFrames.encryptedSize(b)
                    if bytes <= Self.mediaBudget, more <= Self.mediaBudget - bytes {
                        group.append(waiting.removeFirst())
                    }
                }
                let received = try await remote.fetch(group.map(\.id), legacy: legacy)
                try check()
                var failure: Error?
                for item in group {
                    do {
                        guard let result = received[item.id] else { throw JournalFailure.unavailableMedia }
                        let comparing = legacy && item.proof != nil
                        try await cipher.receive(result.get(), file: item.file, proof: item.proof, legacy: legacy,
                                                 into: comparing ? nil : media)
                        try check()
                        if !legacy, let proof = item.proof {
                            try db.confirm(item.file, proof: proof, stamp: LocalMediaStamp(media.url(for: item.file)))
                        }
                    } catch {
                        try check()
                        if error is CancellationError { throw error }
                        failure = error
                    }
                }
                if let failure { throw failure }
            }
        }
    }

    private func upload(_ dirty: [Day], plan: CloudAgreement, remote: any JournalCloud, cipher: CloudCipher,
                        constrained: Bool, check: () throws -> Void) async throws {
        // Only new references to previously confirmed originals need a
        // presence check. Editing a caption never fetches the attachment.
        var candidates = [RequiredAsset]()
        var scheduled = Set<UUID>()
        // On a first sync, let the existing reference index skip text-only
        // JSON. A small edit is cheaper to inspect than scanning all dates.
        let possible = try dirty.count > 32 ? db.daysWithPossibleMedia(changedOnly: true) : dirty
        for (index, day) in possible.enumerated() {
            if index > 0 && index.isMultiple(of: 16) { await Task.yield() }
            try check()
            guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
            let files = entry.media
            guard !files.isEmpty else { continue }
            let owner = plan.objectID(for: day)
            for file in files where !scheduled.contains(file.id) {
                let proof = try await verifiedProof(file, check: check)
                if proof != nil, try db.tracks(file, owner: owner) { continue }
                // A previously tracked reference cannot stand in for a new
                // reference to the same original in an older day.
                scheduled.insert(file.id)
                candidates.append(RequiredAsset(file: file, proof: proof))
                if candidates.count == 32 {
                    try await ensureMedia(candidates, verify: plan.verifyingLegacy == true, remote: remote,
                                          cipher: cipher, constrained: constrained, check: check)
                    candidates.removeAll(keepingCapacity: true)
                }
            }
        }
        try await ensureMedia(candidates, verify: plan.verifyingLegacy == true, remote: remote,
                              cipher: cipher, constrained: constrained, check: check)

        var entries = [String: CloudSnapshot]()
        var payloads = [String: CloudPayload]()
        var bytes = 0
        for (index, day) in dirty.enumerated() {
            if index > 0 && index.isMultiple(of: 16) { await Task.yield() }
            try check()
            guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
            var proofs = [String: AttachmentProof]()
            for file in entry.media {
                guard let proof = try await verifiedProof(file, check: check) else { throw JournalFailure.unavailableMedia }
                proofs[file.id.uuidString] = proof
            }
            let id = plan.objectID(for: day)
            let snapshot = CloudSnapshot(entry: entry, proofs: proofs)
            let value = try cipher.snapshot(snapshot, id: id)
            let size: Int
            switch value {
            case let .inline(data): size = data.count
            case let .asset(asset): size = Int(clamping: try FileFrames.regularSize(asset.url))
            }
            if !entries.isEmpty, entries.count >= 32 || bytes + size > 2 << 20 {
                try await uploadEntries(entries, payloads, verify: plan.verifyingLegacy == true,
                                        remote: remote, cipher: cipher, check: check)
                entries.removeAll()
                payloads.removeAll()
                bytes = 0
            }
            entries[id] = snapshot
            payloads[id] = value
            bytes += size
        }
        if !entries.isEmpty {
            try await uploadEntries(entries, payloads, verify: plan.verifyingLegacy == true,
                                    remote: remote, cipher: cipher, check: check)
        }
    }

    private func ensureMedia(_ candidates: [RequiredAsset], verify: Bool, remote: any JournalCloud,
                             cipher: CloudCipher, constrained: Bool, check: () throws -> Void) async throws {
        let reused = candidates.compactMap { $0.proof == nil ? nil : $0.id }
        let missing = reused.isEmpty ? [] : try await remote.missingMedia(reused)
        try check()
        var group = [MediaFile]()
        var volume: UInt64 = 0
        for item in candidates where item.proof == nil || missing.contains(item.id) {
            let stored = try FileFrames.regularSize(media.url(for: item.file))
            // The local library may be plaintext. V2 always sends frames.
            let size = try media.session.read() == nil ? FileFrames.encryptedSize(stored) : stored
            if !group.isEmpty, constrained || group.count >= mediaLimit ||
                volume > Self.mediaBudget || size > Self.mediaBudget - volume {
                try await uploadMedia(group, verify: verify, remote: remote, cipher: cipher, check: check)
                group.removeAll(keepingCapacity: true)
                volume = 0
            }
            group.append(item.file)
            volume += size
        }
        if !group.isEmpty {
            try await uploadMedia(group, verify: verify, remote: remote, cipher: cipher, check: check)
        }
    }

    private func uploadMedia(_ group: [MediaFile], verify: Bool, remote: any JournalCloud, cipher: CloudCipher,
                             check: () throws -> Void) async throws {
        var values = [String: CloudPayload]()
        var records = [RequiredAsset]()
        for file in group {
            try check()
            let stamp = try LocalMediaStamp(media.url(for: file))
            let (payload, proof) = try await cipher.encrypt(file, from: media)
            try check()
            if let previous = try db.verified(file), previous.proof != proof { throw JournalFailure.invalid }
            let item = RequiredAsset(file: file, proof: proof, stamp: stamp)
            records.append(item)
            values[item.id] = payload
        }
        try check()
        let saved = try await remote.save(values)
        try check()
        func acknowledge(_ item: RequiredAsset) throws {
            guard let proof = item.proof, let stamp = item.stamp,
                  try LocalMediaStamp(media.url(for: item.file)) == stamp else { throw JournalFailure.invalid }
            try db.confirm(item.file, proof: proof, stamp: stamp)
        }
        var readBack = [RequiredAsset]()
        var failure: Error?
        for record in records {
            guard let result = saved[record.id] else { throw CloudVault.Failure.invalidObject }
            switch result {
            case .success:
                if verify { readBack.append(record) }
                else { try acknowledge(record) }
            case .failure(CloudVault.Failure.exists): readBack.append(record)
            case let .failure(error): failure = error
            }
        }
        if !readBack.isEmpty {
            let received = try await remote.fetch(readBack.map(\.id), legacy: false)
            try check()
            for record in readBack {
                guard let value = received[record.id], let proof = record.proof else { throw JournalFailure.unavailableMedia }
                try await cipher.receive(value.get(), file: record.file, proof: proof, legacy: false, into: nil)
                try check()
                try acknowledge(record)
            }
        }
        if let failure { throw failure }
    }

    private func uploadEntries(_ entries: [String: CloudSnapshot], _ values: [String: CloudPayload],
                               verify: Bool, remote: any JournalCloud, cipher: CloudCipher,
                               check: () throws -> Void) async throws {
        let saved = try await remote.save(values)
        try check()
        var accepted = [String]()
        var failure: Error?
        for key in entries.keys {
            guard let result = saved[key] else { throw CloudVault.Failure.invalidObject }
            switch result {
            case .success: accepted.append(key)
            case let .failure(error): failure = error
            }
        }
        if verify, !accepted.isEmpty {
            let result = try await remote.fetch(accepted, legacy: false)
            try check()
            for id in accepted {
                guard let value = result[id] else { throw CloudVault.Failure.invalidObject }
                let bytes = try cipher.open(value.get().body(), id: id)
                guard try JSONDecoder().decode(CloudSnapshot.self, from: bytes) == entries[id] else {
                    throw CloudVault.Failure.invalidObject
                }
            }
        }
        try db.transaction {
            for id in accepted {
                guard let item = entries[id] else { throw CloudVault.Failure.invalidObject }
                try db.acknowledge(item.entry)
                try db.track(item.entry, owner: id)
            }
        }
        if let failure { throw failure }
    }
}

private extension MediaVault {
    @concurrent func originalProof(_ file: MediaFile) async throws -> AttachmentProof {
        let size = try reader(for: file).mediaSize
        return try AttachmentProof(fileName: file.fileName, size: size, digest: Data(digest(url(for: file))))
    }
}

extension JournalEntry {
    /// Validate an entire record before importing it or creating SwiftUI identities.
    func validate() throws {
        guard late.isEmpty || sealedAt != nil else { throw JournalFailure.invalid }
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
