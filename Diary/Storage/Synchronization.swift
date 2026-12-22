import Foundation
import CryptoKit

struct SyncAgreement: Codable, Equatable, Sendable {
    let folderID: String
    let installation: UUID
    var link: FolderLink?
    var candidates: Int?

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
    private static let folderPlan = "folder.sync.v1"

    func agreement() throws -> SyncAgreement? {
        try db.metadata(Self.folderPlan, as: SyncAgreement.self)
    }

    /// Choosing the same folder renews its local authorization without starting a new replica.
    func chooseSync(folderID: String, link: FolderLink?) throws {
        try Task.checkCancellation()
        guard writing == nil, session == nil else { throw JournalFailure.busy }
        let current = try agreement()
        let reset = current?.folderID != folderID
        guard !reset || (current?.link == nil && link != nil) else { throw FolderFailure.changedFolder }
        var plan = SyncAgreement(folderID: folderID, installation: UUID(), link: link)
        if let current, !reset { plan = current; plan.link = link }
        try db.transaction {
            try db.prepareSync(reset: reset)
            if reset { try db.markAllChanged() }
            try Task.checkCancellation()
            try db.setMetadata(Self.folderPlan, plan)
        }
    }

    func synchronize(with remote: any SyncRepository, cipher: SyncCipher, constrained: Bool = false,
                     didMerge: @Sendable () async -> Void = {}) async throws {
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
        let seen = try db.knownPages()
        guard seen.isSubset(of: available.pages) else { throw FolderFailure.waiting }
        for page in available.pages.subtracting(seen).sorted() {
            let batch = try await remote.readPage(page)
            try stillCurrent()
            try db.transaction { try db.stage(batch, page: page, cipher: cipher) }
        }

        let days = try db.stagedDays()
        if !days.isEmpty {
            let files = try await requiredAssets(days, cipher: cipher, check: stillCurrent)
            try await download(files, remote: remote, cipher: cipher, constrained: constrained, check: stillCurrent)
            try await remote.verify(cipher)
            try stillCurrent()
            try await commitChanges(days, cipher: cipher, check: stillCurrent)
            if version != db.contentVersion {
                // Readers see the merge even if a later upload fails. Refresh may seal expired days.
                await didMerge()
                version = db.contentVersion
                try stillCurrent()
            }
        }
        let dirty = try db.days(visibleOnly: false, changedOnly: true)
        if !dirty.isEmpty {
            try await upload(dirty, plan: plan, originals: available.originals, remote: remote,
                             cipher: cipher, constrained: constrained, check: stillCurrent)
            try stillCurrent()
        }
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

    // A foreground read interrupts only this transaction. The validated pages are already durable.
    private func commitChanges(_ days: [Day], cipher: SyncCipher, check: () throws -> Void) async throws {
        struct ReaderWaiting: Error {}
        var quietPeriod = Duration.milliseconds(250)
        while true {
            do {
                return try db.transaction {
                    for day in days {
                        try Task.checkCancellation()
                        if readerWaiting { throw ReaderWaiting() }
                        let local = try db.entry(day)
                        let incoming = try db.snapshots(day, cipher: cipher)
                        let merged = try combine(local, incoming)
                        for item in incoming { try db.track(item.snapshot.entry, owner: item.id) }
                        if local != merged { try db.put(merged, dirty: local != nil) }
                    }
                    try db.clearStage()
                    try Task.checkCancellation()
                }
            } catch is ReaderWaiting {
                try await yieldToReaders(quietPeriod: quietPeriod)
                try check()
                quietPeriod = min(quietPeriod * 2, .seconds(2))
            }
        }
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

    private func requiredAssets(_ days: [Day], cipher: SyncCipher,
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
                files[file.id] = RequiredAsset(file: file, proof: proof)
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
    // previous acknowledgement. Never substitute a different file.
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

    private func download(_ files: [RequiredAsset], remote: any SyncRepository, cipher: SyncCipher,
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
                }
            } else {
                guard item.proof != nil else { throw JournalFailure.unavailableMedia }
                missing.append(item)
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
            var failure: Error?
            for item in group {
                do {
                    guard let result = received[item.id], let proof = item.proof else { throw JournalFailure.unavailableMedia }
                    try await cipher.receive(result.get(), file: item.file, proof: proof, into: media)
                    try check()
                    try db.confirm(item.file, proof: proof, stamp: LocalMediaStamp(media.url(for: item.file)))
                } catch {
                    try check()
                    if error is CancellationError { throw error }
                    failure = error
                }
            }
            if let failure { throw failure }
        }
    }

    private func fetch(_ group: [RequiredAsset], from remote: any SyncRepository) async throws -> SyncResults<SyncAsset> {
        var sizes = [String: UInt64]()
        for item in group {
            guard let proof = item.proof else { throw JournalFailure.unavailableMedia }
            sizes[item.id] = try FileFrames.encryptedSize(proof.size)
        }
        return try await remote.fetchMedia(sizes)
    }

    private func upload(_ dirty: [Day], plan: SyncAgreement, originals: Set<String>, remote: any SyncRepository,
                        cipher: SyncCipher, constrained: Bool, check: () throws -> Void) async throws {
        // The page listing also tells us which originals still exist, even for a caption-only edit.
        var scheduled = Set<UUID>()
        var group = [MediaFile]()
        var volume: UInt64 = 0
        let possible = try dirty.count > 32 ? db.daysWithPossibleMedia(changedOnly: true) : dirty
        for (index, day) in possible.enumerated() {
            if index > 0 && index.isMultiple(of: 16) { await Task.yield() }
            try check()
            guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
            for file in entry.media where scheduled.insert(file.id).inserted {
                let proof = try await verifiedProof(file, check: check)
                if proof != nil, originals.contains("media-" + file.id.uuidString) { continue }
                let stored = try FileFrames.regularSize(media.url(for: file))
                let size = try media.session.read() == nil ? FileFrames.encryptedSize(stored) : stored
                if !group.isEmpty, constrained || group.count >= mediaLimit ||
                    volume > Self.mediaBudget || size > Self.mediaBudget - volume {
                    try await uploadMedia(group, remote: remote, cipher: cipher, check: check)
                    group.removeAll(keepingCapacity: true)
                    volume = 0
                }
                group.append(file)
                volume += size
            }
        }
        if !group.isEmpty { try await uploadMedia(group, remote: remote, cipher: cipher, check: check) }

        var entries = [String: SyncSnapshot]()
        var payloads = [String: Data]()
        let revision = try db.nextFolderRevision()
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
                             check: () throws -> Void) async throws {
        var values = [String: SyncAsset]()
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
        let saved = try await remote.saveMedia(values)
        try check()
        func acknowledge(_ item: RequiredAsset) throws {
            guard let proof = item.proof, let stamp = item.stamp,
                  try LocalMediaStamp(media.url(for: item.file)) == stamp else { throw JournalFailure.invalid }
            try db.confirm(item.file, proof: proof, stamp: stamp)
        }
        var readBack = [RequiredAsset]()
        var failure: Error?
        for record in records {
            guard let result = saved[record.id] else { throw FolderFailure.invalidObject }
            switch result {
            case .success: try acknowledge(record)
            case .failure(FolderFailure.exists): readBack.append(record)
            case let .failure(error): failure = error
            }
        }
        if !readBack.isEmpty {
            let received = try await fetch(readBack, from: remote)
            try check()
            for record in readBack {
                guard let value = received[record.id], let proof = record.proof else { throw JournalFailure.unavailableMedia }
                try await cipher.receive(value.get(), file: record.file, proof: proof, into: nil)
                try check()
                try acknowledge(record)
            }
        }
        if let failure { throw failure }
    }

    private func uploadEntries(_ entries: [String: SyncSnapshot], _ values: [String: Data],
                               remote: any SyncRepository, check: () throws -> Void) async throws {
        try check()
        let page = try await remote.writePage(values)
        try check()
        try db.transaction {
            for (id, item) in entries {
                guard let payload = values[id],
                      try db.advance(id, revision: item.revision, payload: payload) else { throw FolderFailure.invalidObject }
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
