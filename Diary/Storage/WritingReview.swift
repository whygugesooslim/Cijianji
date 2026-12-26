import CryptoKit
import Foundation

/// A review belongs to the exact open library, connection and pending versions shown.
struct WritingReview: Identifiable, Sendable {
    let day: Day
    var id: Day { day }
    let local: JournalEntry?
    var incoming: [JournalEntry] { items.map(\.snapshot.entry) }
    let canKeepAll: Bool
    fileprivate let items: [SyncIncoming]
    fileprivate let plan: SyncAgreement
    fileprivate let access: UUID
    fileprivate let connection: ObjectIdentifier
    fileprivate let version: UInt64
    fileprivate let external: Int64
}

extension JournalStore {
    func hasIncomingWriting() throws -> Bool { try db.hasStagedDays() }

    func conflictDays(cipher: SyncCipher) throws -> [Day] {
        try db.stagedDays().compactMap { try pendingReview($0.day, cipher: cipher)?.day }.sorted(by: >)
    }

    func review(_ day: Day, cipher: SyncCipher) throws -> WritingReview {
        guard let review = try pendingReview(day, cipher: cipher) else { throw FolderFailure.reviewChanged }
        return review
    }

    private func pendingReview(_ day: Day, cipher: SyncCipher) throws -> WritingReview? {
        try Task.checkCancellation()
        guard writing == nil, session == nil, let access = media.session.openID,
              let plan = try agreement(), plan.link != nil, plan.folderID == cipher.folderID else {
            throw FolderFailure.access
        }
        let external = try db.externalVersion
        let items = try db.snapshots(day, cipher: cipher)
        guard !items.isEmpty else { return nil }
        let local = try db.entry(day)
        var allowed = false
        do {
            let result = try combine(local, items, joining: plan.joiningDrafts?.contains(day) == true)
            let decision = try FolderHistory.read(day, from: db)
                .merging(local, with: items, result: result, owner: plan.objectID(for: day), db: db, keeping: true)
            guard !decision.branches.isEmpty else { return nil }
            allowed = true
        } catch FolderFailure.sealConflict, FolderFailure.writingConflict {
            // Seals and ambiguous source identities can be reviewed but never rewritten here.
        }
        guard try db.externalVersion == external, media.session.openID == access else {
            throw FolderFailure.reviewChanged
        }
        return WritingReview(day: day, local: local, canKeepAll: allowed, items: items, plan: plan,
                             access: access, connection: ObjectIdentifier(db), version: db.contentVersion, external: external)
    }

    private func checkReview(_ review: WritingReview) throws {
        try Task.checkCancellation()
        guard writing == nil, session == nil, !db.writesReserved, media.session.openID == review.access,
              ObjectIdentifier(db) == review.connection, db.contentVersion == review.version,
              try db.externalVersion == review.external, try agreement() == review.plan else {
            throw FolderFailure.reviewChanged
        }
    }

    func keepAll(_ review: WritingReview, with remote: any SyncRepository, cipher: SyncCipher) async throws {
        guard review.canKeepAll else {
            if review.local?.manualSeal != nil || review.incoming.contains(where: { $0.manualSeal != nil }) {
                throw FolderFailure.sealConflict(review.day)
            }
            throw FolderFailure.writingConflict(review.day)
        }
        guard !synchronizing, canMaintainLibrary else { throw JournalFailure.busy }
        guard review.plan.folderID == cipher.folderID else { throw FolderFailure.invalidSecret }
        try checkReview(review)
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }

        let day = review.day
        let items = try db.snapshots(day, cipher: cipher)
        guard items == review.items, try db.entry(day) == review.local else { throw FolderFailure.reviewChanged }
        let merged = try combine(review.local, items, joining: false)
        let owner = review.plan.objectID(for: day)
        let decision = try FolderHistory.read(day, from: db)
            .merging(review.local, with: items, result: merged, owner: owner, db: db, keeping: true)
        guard !decision.branches.isEmpty else { throw FolderFailure.reviewChanged }
        let resolved = try PreservedWriting(merged, branches: decision.branches, review: review)
        let pages = try db.knownPages()
        try await remote.verify(cipher)
        guard try await remote.inventory().completePages == pages else { throw FolderFailure.reviewChanged }
        try checkReview(review)

        let sources = resolved.entry.media.map { resolved.copies[$0.id] ?? $0 }
        let proofs = try await reviewOriginals(sources, items: items, remote: remote, cipher: cipher) {
            try self.checkReview(review)
        }
        let vault = try media.borrowing(review.access)
        let checked = try await transferIO.run { try resolved.verify(in: vault, proofs: proofs) }
        try checkReview(review)
        // A provider can report a filename even when the page is damaged or
        // still online-only. Authenticate each participating page once.
        for (page, group) in try Dictionary(grouping: items, by: { try db.sourcePage($0.id) }) {
            let records = try await remote.readPage(page)
            try checkReview(review)
            for item in group {
                guard let record = records[item.id], try cipher.readSnapshot(record, id: item.id) == item.snapshot
                else { throw FolderFailure.reviewChanged }
            }
        }
        guard try await remote.inventory().completePages == pages else { throw FolderFailure.reviewChanged }
        try await remote.verify(cipher)
        try db.transaction {
            try checkReview(review)
            guard try db.snapshots(day, cipher: cipher) == items, try db.knownPages() == pages else {
                throw FolderFailure.reviewChanged
            }
            for (proof, stamp) in checked {
                try Task.checkCancellation()
                guard try LocalMediaStamp(media.directory.appending(path: proof.fileName)) == stamp else {
                    throw FolderFailure.localOriginal
                }
            }
            for item in items { try db.finishIncoming(item) }
            var plan = review.plan
            if plan.joiningDrafts?.remove(day) != nil {
                if plan.joiningDrafts?.isEmpty == true { plan.joiningDrafts = nil }
                try db.setMetadata(Self.folderPlan, plan)
            }
            try decision.history.save(day, to: db)
            try db.put(resolved.entry, dirty: true, originals: checked.map(\.0))
            try Task.checkCancellation()
        }
        media.committed(checked.map(\.0))
    }
}

private struct PreservedWriting: Sendable {
    let entry: JournalEntry
    private(set) var copies = [UUID: MediaFile]()

    init(_ merged: JournalEntry, branches: [UUID: [Data: Passage]], review: WritingReview) throws {
        let sources = review.incoming + [review.local].compactMap { $0 }
        guard sources.allSatisfy({ $0.manualSeal == nil && $0.late.isEmpty }) else {
            throw FolderFailure.sealConflict(merged.day)
        }
        // Advance only the logical receipt for each confirmed choice. The physical
        // writing dates, original timezone, edits and unaffected tombstones stay intact.
        var decisions = JournalEntry(day: merged.day)
        var prior = JournalEntry(day: merged.day)
        var extras = [(Data, Passage)]()
        for (id, values) in branches {
            let ordered = values.sorted {
                if $0.value.revision != $1.value.revision { return $0.value.revision > $1.value.revision }
                return $0.key.lexicographicallyPrecedes($1.key)
            }
            guard let winner = ordered.first else { throw JournalFailure.invalid }
            decisions.passages.append(winner.value)
            for source in sources {
                let edit = source.passages.first { $0.id == id }?.revision
                let stamps = [edit, source.restored?[id], source.removals[id]].compactMap { $0 }
                if let latest = stamps.max() { prior.removals[id] = max(prior.removals[id] ?? .distantPast, latest) }
            }
            extras.append(contentsOf: ordered.dropFirst().map { ($0.key, $0.value) })
        }
        decisions.reinstating(over: prior, at: .distantPast)
        var result = merged.merging(decisions)
        guard decisions.passages.allSatisfy(result.passages.contains) else { throw JournalFailure.invalid }
        var used = Set(result.media.map(\.id))
        for (signature, source) in extras.sorted(by: { $0.0.lexicographicallyPrecedes($1.0) }) {
            // Peers can confirm the same two versions independently. Give the
            // extra passage and its repeated IDs the same identity on both.
            func distinct(_ old: UUID) -> UUID {
                let hash = SHA256.hash(data: signature + Data((merged.day.description + old.uuidString).utf8))
                var bytes = Array(hash.prefix(16))
                bytes[6] = (bytes[6] & 15) | 128
                bytes[8] = (bytes[8] & 63) | 128
                return UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
            }
            var extra = source
            extra.id = distinct(source.id)
            for i in extra.blocks.indices {
                extra.blocks[i].id = distinct(source.blocks[i].id)
                for (j, file) in source.blocks[i].assets.enumerated() where !used.insert(file.id).inserted {
                    let replacement = distinct(file.id)
                    extra.blocks[i].assets[j].id = replacement
                    copies[replacement] = file
                }
            }
            result.passages.append(extra)
        }
        result.passages.sort(by: Passage.chronological)
        try result.validate()
        entry = result
    }

    func verify(in media: MediaVault, proofs: [UUID: AttachmentProof]) throws -> [(AttachmentProof, LocalMediaStamp)] {
        try entry.media.map { file in
            try Task.checkCancellation()
            let original = copies[file.id] ?? file
            guard let source = proofs[original.id] else { throw FolderFailure.localOriginal }
            let target = media.url(for: file)
            if file.id != original.id, try media.isMissing(file.fileName) {
                try media.withOriginal(original.fileName, expected: source) { count, read in
                    try media.writeOriginal(file, size: count, read: read)
                }
            }
            let stamp = try LocalMediaStamp(target)
            let expected = AttachmentProof(fileName: file.fileName, size: source.size, digest: source.digest)
            let proof = try media.proof(file.fileName, expected: expected)
            guard try LocalMediaStamp(target) == stamp else { throw FolderFailure.localOriginal }
            return (proof, stamp)
        }
    }
}
