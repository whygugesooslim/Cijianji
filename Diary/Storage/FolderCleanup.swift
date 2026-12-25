import CryptoKit
import Foundation

/// Explicit maintenance only. Existing readers already understand the
/// replacement pages. Their encrypted snapshots are copied byte for byte.
struct FolderCleanup: Sendable {
    let archive: URL?
    let progress = Progress(totalUnitCount: -1)
}

struct CleanupResult: Sendable {
    let removed: Set<String>
    let added: Set<String>
    let locations: [String: String]
    let archived: Set<UUID>
}

extension JournalStore {
    func tidy(_ remote: FolderVault, cipher: SyncCipher, request: FolderCleanup, at now: Date = .now) async throws -> CleanupResult {
        guard canMaintainLibrary, writing == nil, !synchronizing,
              let plan = try agreement(), plan.link != nil, plan.folderID == cipher.folderID,
              plan.recoverGaps != true, try db.stagedDays().isEmpty,
              try db.query("SELECT 1 FROM days WHERE dirty=1 LIMIT 1") == 0 else { throw JournalFailure.busy }
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }
        let version = db.contentVersion
        let candidates: [UUID: AttachmentProof] = try request.archive == nil ? [:] : db.transaction { try db.proofs(for: db.orphanCandidates(at: now)) }
        let result = try await remote.tidy(known: db.knownPages(), candidates: candidates, cipher: cipher,
                                           request: request, at: now) {
            try await self.checkCleanup(plan: plan, version: version)
        }
        try checkCleanup(plan: plan, version: version)
        // An interruption before this checkpoint is safe. The next inventory
        // finds equal heads in the replacements before considering missing pages.
        try db.transaction {
            try db.forgetPages(result.removed)
            for page in result.added { try db.rememberPage(page) }
            for (owner, page) in result.locations {
                try db.query("UPDATE folder_sources SET page=?2 WHERE id=?1 AND page<>?2", key: owner, text: page)
            }
            for id in result.archived { try db.query("DELETE FROM folder_files WHERE id=?", key: id.uuidString) }
            var updated = plan
            updated.candidates = try db.orphanCandidates(at: now).count
            try db.setMetadata(Self.folderPlan, updated)
        }
        return result
    }

    private func checkCleanup(plan: SyncAgreement, version: UInt64) throws {
        try Task.checkCancellation()
        guard session == nil, db.contentVersion == version, try agreement() == plan else { throw JournalFailure.busy }
    }
}

extension FolderVault {
    private struct Head {
        let revision: Int64
        let digest: SHA256.Digest
        var page: String
        let width: Int
        let candidateIDs: Set<UUID>
    }

    /// Never retain the history's payloads in memory. Keep the latest digest
    /// per owner and one bounded pack, including tombstones and independent seals.
    func tidy(known: Set<String>, candidates: [UUID: AttachmentProof], cipher: SyncCipher,
              request: FolderCleanup, at now: Date = .now,
              check: @Sendable () async throws -> Void) async throws -> CleanupResult {
        try verify(cipher)
        let initial = try access.names()
        guard try inventory(initial).completePages == known else { throw FolderFailure.waiting }
        let partials = initial.filter { $0.hasSuffix(".partial") }
        let archive = try request.archive.map { try FolderAccess($0) }
        let marker = "Cijian.retired"
        if let archive {
            guard archive.independent(of: access) else { throw FolderFailure.occupied }
            let names = try archive.names()
            if !names.isEmpty {
                guard names.contains(marker),
                      try archive.read(marker, limit: 4096, { try Data(contentsOf: $0) }) == markerData else {
                    throw FolderFailure.occupied
                }
            }
        }
        let progress = request.progress
        progress.totalUnitCount = Int64(2 * known.count + candidates.count + 1)
        func live() throws {
            try Task.checkCancellation()
            if progress.isCancelled { throw CancellationError() }
        }

        var heads = [String: Head]()
        var stamps = [String: LocalMediaStamp]()
        for page in known.sorted() {
            try live()
            let records = try readPage(page) { stamps[page] = try LocalMediaStamp($0) }
            for (owner, payload) in records {
                let snapshot = try cipher.readSnapshot(payload, id: owner)
                let digest = SHA256.hash(data: payload)
                if let prior = heads[owner] {
                    if prior.revision > snapshot.revision { continue }
                    if prior.revision == snapshot.revision {
                        guard prior.digest == digest else { throw FolderFailure.invalidObject }
                        // A common total order prevents concurrent cleanups from
                        // choosing opposite copies of the same revision.
                        if prior.width > records.count || (prior.width == records.count && prior.page < page) { continue }
                    }
                }
                let held = Set(snapshot.entry.media.lazy.map(\.id).filter { candidates[$0] != nil })
                heads[owner] = Head(revision: snapshot.revision, digest: digest, page: page,
                                    width: records.count, candidateIDs: held)
            }
            progress.completedUnitCount += 1
        }

        var added = Set<String>()
        var pack = [String: Data]()
        var bytes = 0
        func flush() throws {
            defer { pack.removeAll(keepingCapacity: true); bytes = 0 }
            guard pack.count > 1 else { return }
            let id = try writePage(pack)
            let verified = try readPage(id) { stamps[id] = try LocalMediaStamp($0) }
            guard verified == pack else { throw FolderFailure.invalidObject }
            for owner in pack.keys { heads[owner]?.page = id }
            added.insert(id)
        }
        for owner in heads.keys.sorted() {
            try live()
            guard let head = heads[owner], head.width == 1 else { continue }
            guard let payload = try readPage(head.page)[owner] else { throw FolderFailure.invalidObject }
            if pack.count == 32 || bytes + payload.count > 2 << 20 { try flush() }
            if payload.count <= 2 << 20 { pack[owner] = payload; bytes += payload.count }
        }
        try flush()

        let locations = heads.mapValues(\.page)
        let keep = Set(locations.values)
        let removed = known.subtracting(keep)
        var remaining = known.union(added)
        try await check()
        try verify(cipher)
        guard try inventory().completePages == remaining else { throw FolderFailure.waiting }
        for (index, page) in removed.sorted().enumerated() {
            try live()
            if index > 0 && index.isMultiple(of: 16) { try await check() }
            let owners = try readPage(page).keys
            guard let stamp = stamps[page] else { throw FolderFailure.invalidObject }
            try access.retire("page-\(page).cij", stamp: stamp, marker: Self.marker, expected: markerData) {
                for owner in owners {
                    guard let replacement = locations[owner], replacement != page, let current = stamps[replacement] else {
                        throw FolderFailure.invalidObject
                    }
                    try access.requireUnchanged("page-\(replacement).cij", stamp: current)
                }
            }
            remaining.remove(page)
            progress.completedUnitCount += 1
        }
        progress.completedUnitCount = Int64(2 * known.count)
        var archived = Set<UUID>()
        if let archive, !candidates.isEmpty {
            let held = Set(heads.values.flatMap(\.candidateIDs))
            if try archive.names().isEmpty {
                try archive.publish(marker, marker: marker, expected: nil) {
                    try markerData.write(to: $0, options: .withoutOverwriting)
                }
            }
            guard try archive.read(marker, limit: 4096, { try Data(contentsOf: $0) }) == markerData else {
                throw FolderFailure.occupied
            }
            for (id, proof) in candidates where !held.contains(id) {
                try live()
                try await check()
                try moveUnused(id, proof: proof, cipher: cipher, to: archive, marker: marker,
                               pages: remaining, progress: progress)
                archived.insert(id)
                progress.completedUnitCount += 1
            }
        }
        if !partials.isEmpty {
            try await check()
            let cutoff = now.addingTimeInterval(-30 * 86_400)
            for name in partials {
                try live()
                try access.retirePartial(name, before: cutoff, marker: Self.marker, expected: markerData,
                                         checking: live)
            }
        }
        progress.completedUnitCount = progress.totalUnitCount
        return CleanupResult(removed: removed, added: added, locations: locations, archived: archived)
    }

    // Another device can publish a previously unseen reference while offline.
    // Keep a verified, separately located ciphertext in its original name.
    private func moveUnused(_ id: UUID, proof: AttachmentProof, cipher: SyncCipher, to archive: FolderAccess,
                            marker: String, pages: Set<String>, progress: Progress) throws {
        let name = "media-" + id.uuidString + ".cij"
        let file = MediaFile(id: id, name: proof.fileName)
        let bytes = try FileFrames.encryptedSize(proof.size)
        let original: LocalMediaStamp?
        do {
            original = try access.read(name, limit: bytes) { url in
                let stamp = try LocalMediaStamp(url)
                guard stamp.bytes == bytes else { throw FolderFailure.invalidObject }
                do {
                    try archive.publish(name, marker: marker, expected: markerData) { target in
                        try FileManager.default.copyItem(at: url, to: target)
                    }
                } catch FolderFailure.exists {
                    // A retry must never discard different bytes under a reused name.
                    try archive.read(name, limit: bytes) { prior in
                        let a = try FileHandle(forReadingFrom: url)
                        defer { try? a.close() }
                        let b = try FileHandle(forReadingFrom: prior)
                        defer { try? b.close() }
                        try FileFrames.chunks(bytes) { n in
                            try Task.checkCancellation()
                            guard try FileFrames.exactly(n, from: a) == FileFrames.exactly(n, from: b) else {
                                throw FolderFailure.invalidObject
                            }
                        }
                    }
                }
                return stamp
            }
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            // The last run may have moved it before the local acknowledgement.
            original = nil
        }
        let copy = try archive.read(name, limit: bytes) { url in
            try cipher.checkOriginal(at: url, file: file, proof: proof)
            return try LocalMediaStamp(url)
        }
        let list = try inventory()
        guard try list.completePages == pages else { throw FolderFailure.waiting }
        guard let original else {
            guard !list.originals.contains("media-" + id.uuidString) else { throw FolderFailure.waiting }
            return
        }
        try access.retire(name, stamp: original, marker: Self.marker, expected: markerData) {
            if progress.isCancelled { throw CancellationError() }
            try archive.requireUnchanged(name, stamp: copy)
        }
    }
}
