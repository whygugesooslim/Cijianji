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
    let locations: [String: FolderPage]
    let archived: Set<UUID>
    let absent: Set<UUID>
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
        let version = db.contentVersion, external = try db.externalVersion
        let candidates: [UUID: AttachmentProof] = try request.archive == nil ? [:] : db.transaction { try db.proofs(for: db.orphanCandidates(at: now)) }
        let result = try await remote.tidy(known: db.knownPages(), candidates: candidates, cipher: cipher,
                                           request: request, at: now) {
            try await self.checkCleanup(plan: plan, version: version, external: external)
        }
        try checkCleanup(plan: plan, version: version, external: external)
        // An interruption before this checkpoint is safe. The next inventory
        // finds equal heads in the replacements before considering missing pages.
        try db.transaction {
            guard try db.externalVersion == external else { throw JournalFailure.busy }
            try db.forgetPages(result.removed)
            for page in result.added { try db.rememberPage(page) }
            for (owner, page) in result.locations {
                try db.rememberCopy(page, owner: owner)
                try db.query("UPDATE folder_sources SET page=?2 WHERE id=?1 AND page<>?2", key: owner, text: page.id)
            }
            for id in result.archived.union(result.absent) {
                try db.query("DELETE FROM folder_files WHERE id=?", key: id.uuidString)
            }
            var updated = plan
            updated.candidates = try db.orphanCandidates(at: now).count
            try db.setMetadata(Self.folderPlan, updated)
        }
        return result
    }

    private func checkCleanup(plan: SyncAgreement, version: UInt64, external: Int64) throws {
        try Task.checkCancellation()
        guard session == nil, db.contentVersion == version, try db.externalVersion == external,
              try agreement() == plan else { throw JournalFailure.busy }
    }
}

extension FolderVault {
    private struct Head {
        let revision: Int64
        let digest: SHA256.Digest
        var page: FolderPage
        let candidateIDs: Set<UUID>
    }

    /// Never retain the history's payloads in memory. Keep the latest digest
    /// per owner and one bounded pack, including tombstones and independent seals.
    func tidy(known: Set<String>, candidates: [UUID: AttachmentProof], cipher: SyncCipher,
              request: FolderCleanup, at now: Date = .now,
              check: @Sendable () async throws -> Void) async throws -> CleanupResult {
        try await verify(cipher)
        let initial = try await access.names()
        let available = try inventory(initial)
        guard try available.completePages == known else { throw FolderFailure.waiting }
        let partials = initial.filter { $0.hasSuffix(".partial") }
        let archive = try request.archive.map { try FolderAccess($0) }
        let marker = "Cijian.retired"
        if let archive {
            guard archive.independent(of: access) else { throw FolderFailure.occupied }
            let names = try await archive.names()
            if !names.isEmpty {
                guard names.contains(marker),
                      try await archive.read(marker, limit: 4096, { try Data(contentsOf: $0) }) == markerData else {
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
            let records = try await readPage(page) { stamps[page] = try LocalMediaStamp($0) }
            let copy = FolderPage(id: page, width: records.count)
            for (owner, payload) in records {
                let snapshot = try cipher.readSnapshot(payload, id: owner)
                let digest = SHA256.hash(data: payload)
                if let prior = heads[owner] {
                    if prior.revision > snapshot.revision { continue }
                    if prior.revision == snapshot.revision {
                        guard prior.digest == digest else { throw FolderFailure.invalidObject }
                        if prior.page.preferred(to: copy) { continue }
                    }
                }
                let held = Set(snapshot.entry.media.lazy.map(\.id).filter { candidates[$0] != nil })
                heads[owner] = Head(revision: snapshot.revision, digest: digest, page: copy, candidateIDs: held)
            }
            progress.completedUnitCount += 1
        }

        var added = Set<String>()
        var pack = [String: Data]()
        var bytes = 0
        func flush(_ vault: isolated FolderVault) async throws {
            defer { pack.removeAll(keepingCapacity: true); bytes = 0 }
            guard let first = pack.keys.first else { return }
            if pack.count == 1, heads[first]?.page.width == 1 { return }
            let id = try await vault.writePage(pack)
            let verified = try await vault.readPage(id) { stamps[id] = try LocalMediaStamp($0) }
            guard verified == pack else { throw FolderFailure.invalidObject }
            for owner in pack.keys { heads[owner]?.page = FolderPage(id: id, width: pack.count) }
            if !known.contains(id) { added.insert(id) }
        }
        // Count live records per page after choosing all heads. Unchanged
        // packs need no rewrite. A mixed pack may have only one survivor.
        var groups = [String: [String]]()
        for (owner, head) in heads { groups[head.page.id, default: []].append(owner) }
        for page in groups.keys.sorted() {
            try live()
            guard let owners = groups[page], let first = owners.first, let head = heads[first] else { continue }
            if owners.count > 1, owners.count == head.page.width { continue }
            let records = try await readPage(page)
            for owner in owners.sorted() {
                guard let payload = records[owner] else { throw FolderFailure.invalidObject }
                if pack.count == 32 || bytes + payload.count > 2 << 20 { try await flush(self) }
                pack[owner] = payload
                bytes += payload.count
            }
        }
        try await flush(self)

        let locations = heads.mapValues(\.page)
        let keep = Set(locations.values.map(\.id))
        let removed = known.subtracting(keep)
        var remaining = known.union(added)
        try await check()
        try await verify(cipher)
        guard try await inventory().completePages == remaining else { throw FolderFailure.waiting }
        for (index, page) in removed.sorted().enumerated() {
            try live()
            if index > 0 && index.isMultiple(of: 16) { try await check() }
            let owners = try await readPage(page).keys
            guard let stamp = stamps[page] else { throw FolderFailure.invalidObject }
            try await access.retire("page-\(page).cij", stamp: stamp, marker: Self.marker, expected: markerData) {
                for owner in owners {
                    guard let replacement = locations[owner]?.id, replacement != page, let current = stamps[replacement] else {
                        throw FolderFailure.invalidObject
                    }
                    try access.requireUnchanged("page-\(replacement).cij", stamp: current)
                }
            }
            remaining.remove(page)
            progress.completedUnitCount += 1
        }
        progress.completedUnitCount = Int64(2 * known.count)
        var archived = Set<UUID>(), absent = Set<UUID>()
        if let archive, !candidates.isEmpty {
            let held = Set(heads.values.flatMap(\.candidateIDs))
            let destination = try await archive.names()
            let eligible = candidates.filter { !held.contains($0.key) }
            let needsArchive = eligible.keys.contains { available.originals.contains("media-" + $0.uuidString) }
            if needsArchive, destination.isEmpty {
                try await archive.publish(marker, marker: marker, expected: nil) {
                    try markerData.write(to: $0, options: .withoutOverwriting)
                }
            }
            if needsArchive || !destination.isEmpty,
               try await archive.read(marker, limit: 4096, { try Data(contentsOf: $0) }) != markerData {
                throw FolderFailure.occupied
            }
            var verified = [FolderAccess.ArchivedFile]()
            for (id, proof) in eligible {
                try live()
                try await check()
                let key = "media-" + id.uuidString
                let resuming = destination.contains(key + ".cij")
                if !available.originals.contains(key), !resuming {
                    // A peer or a previous interrupted run used another
                    // archive. Do not claim to have copied its file here.
                    absent.insert(id)
                    continue
                }
                if let receipt = try await copyUnused(id, proof: proof, cipher: cipher, to: archive, marker: marker, resuming: resuming) {
                    verified.append(receipt)
                } else {
                    absent.insert(id)
                    if !resuming { continue }
                }
                archived.insert(id)
                progress.completedUnitCount += 1
            }
            try live()
            try await check()
            let expected = remaining
            try await access.retireArchived(verified, to: archive, marker: marker, expected: markerData,
                                              progress: progress) { names in
                guard try self.inventory(names).completePages == expected else { throw FolderFailure.waiting }
            }
            if !absent.isEmpty {
                let latest = try await inventory()
                guard try latest.completePages == expected else { throw FolderFailure.waiting }
                guard absent.allSatisfy({ !latest.originals.contains("media-" + $0.uuidString) }) else {
                    throw FolderFailure.waiting
                }
                absent.subtract(archived)
            }
        }
        if !partials.isEmpty {
            try await check()
            let cutoff = now.addingTimeInterval(-30 * 86_400)
            for name in partials {
                try live()
                try await access.retirePartial(name, before: cutoff, marker: Self.marker, expected: markerData,
                                         checking: live)
            }
        }
        progress.completedUnitCount = progress.totalUnitCount
        return CleanupResult(removed: removed, added: added, locations: locations, archived: archived, absent: absent)
    }

    // Another device can publish a previously unseen reference while offline.
    // Keep a verified, separately located ciphertext in its original name.
    private func copyUnused(_ id: UUID, proof: AttachmentProof, cipher: SyncCipher, to archive: FolderAccess,
                            marker: String, resuming: Bool) async throws -> FolderAccess.ArchivedFile? {
        let name = "media-" + id.uuidString + ".cij"
        let file = MediaFile(id: id, name: proof.fileName)
        let bytes = try FileFrames.encryptedSize(proof.size)
        let source: (LocalMediaStamp, SyncAsset)?
        do {
            // End the source read before involving the second provider.
            source = try await access.read(name, limit: bytes) { url in
                let stamp = try LocalMediaStamp(url)
                guard stamp.bytes == bytes else { throw FolderFailure.invalidObject }
                return (stamp, try SyncAsset(copying: url))
            }
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            if !resuming { return nil }
            source = nil
        }
        if let (_, asset) = source {
            do {
                try await archive.publish(name, marker: marker, expected: markerData) { target in
                    try FileManager.default.copyItem(at: asset.url, to: target)
                }
            } catch FolderFailure.exists {
                try await archive.read(name, limit: bytes) { prior in
                    let a = try FileHandle(forReadingFrom: asset.url)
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
        }
        let copy = try await archive.read(name, limit: bytes) { url in
            try cipher.checkOriginal(at: url, file: file, proof: proof)
            return try LocalMediaStamp(url)
        }
        return source.map { FolderAccess.ArchivedFile(name: name, source: $0.0, copy: copy) }
    }
}
