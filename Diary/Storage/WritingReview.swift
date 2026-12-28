import CryptoKit
import DiaryDomain
import Foundation

/// A review belongs to the exact open library, connection and pending versions shown.
struct WritingReview: Identifiable, Sendable {
    let day: Day
    var id: Day { day }
    let local: JournalEntry?
    var incoming: [JournalEntry] { items.map(\.snapshot.entry) }
    fileprivate let disputed: Set<UUID>
    var canKeepAll: Bool { !disputed.isEmpty }
    func includesDeletion(in entry: JournalEntry) -> Bool {
        !disputed.isDisjoint(with: entry.removals.keys)
    }
    fileprivate let items: [SyncIncoming]
    fileprivate struct Source: Sendable {
        let plan: SyncAgreement
        let access: UUID
        let version: JournalDatabase.Version
    }
    fileprivate let source: Source
}

extension JournalStore {
    func hasIncomingWriting() throws -> Bool { try db.hasStagedDays() }

    func conflictDays(cipher: SyncCipher) throws -> [Day] {
        try readReviews(cipher: cipher) { pending in
            try db.stagedDays().compactMap { try pending($0.day)?.day }.sorted(by: >)
        }
    }

    func review(_ day: Day, cipher: SyncCipher) throws -> WritingReview {
        let result = try readReviews(cipher: cipher) { try $0(day) }
        guard let review = result else { throw FolderFailure.reviewChanged }
        return review
    }

    // One source covers the whole list, even if every lookup returns nil.
    func readReviews<T>(cipher: SyncCipher,
                        _ read: (_ pending: (Day) throws -> WritingReview?) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard writing == nil, session == nil, let access = media.session.openID else { throw FolderFailure.access }
        let version = try db.version
        guard let plan = try agreement(), plan.link != nil, plan.folderID == cipher.folderID else {
            throw FolderFailure.access
        }
        let source = WritingReview.Source(plan: plan, access: access, version: version)
        let result = try read { try pendingReview($0, cipher: cipher, source: source) }
        try checkReview(source)
        return result
    }

    private func pendingReview(_ day: Day, cipher: SyncCipher, source: WritingReview.Source) throws -> WritingReview? {
        try Task.checkCancellation()
        let items = try db.snapshots(day, cipher: cipher)
        guard !items.isEmpty else { return nil }
        let local = try db.entry(day)
        var disputed = Set<UUID>()
        do {
            let decision = try combine(local, items, plan: source.plan, keeping: true)
            guard !decision.branches.isEmpty else { return nil }
            // Resolve the exact same choices as confirmation, without file I/O.
            _ = try PreservedWriting(decision)
            disputed = Set(decision.branches.keys)
        } catch FolderFailure.sealConflict, FolderFailure.writingConflict {
            // Seals and ambiguous source identities can be reviewed but never rewritten here.
        }
        return WritingReview(day: day, local: local, disputed: disputed, items: items, source: source)
    }

    private func checkReview(_ source: WritingReview.Source) throws {
        try Task.checkCancellation()
        guard writing == nil, session == nil, !db.writesReserved, media.session.openID == source.access,
              try agreement() == source.plan, try db.version == source.version else {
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
        let source = review.source
        guard source.plan.folderID == cipher.folderID else { throw FolderFailure.invalidSecret }
        try checkReview(source)
        synchronizing = true
        beginTransfer()
        defer { endTransfer(); synchronizing = false }

        let day = review.day
        let items = try db.snapshots(day, cipher: cipher)
        guard items == review.items, try db.entry(day) == review.local else { throw FolderFailure.reviewChanged }
        let decision = try combine(review.local, items, plan: source.plan, keeping: true)
        guard review.disputed == Set(decision.branches.keys) else { throw FolderFailure.reviewChanged }
        let resolved = try PreservedWriting(decision)
        let pages = try db.knownPages()
        try await remote.verify(cipher)
        guard try await remote.inventory().completePages == pages else { throw FolderFailure.reviewChanged }
        try checkReview(source)

        let sources = resolved.entry.media.map { resolved.copies[$0.id] ?? $0 }
        let proofs = try await reviewOriginals(sources, items: items, remote: remote, cipher: cipher) {
            try self.checkReview(source)
        }
        let vault = try media.borrowing(source.access)
        // These copies belong to this review, not to a later editor. Even a
        // cancelled review must release them for normal collection.
        let lease = try resolved.copies.isEmpty ? nil : vault.holdOriginals()
        defer { withExtendedLifetime(lease) {} }
        let checked = try await transferIO.run { try resolved.verify(in: vault, proofs: proofs) }
        try checkReview(source)
        // A provider can report a filename even when the page is damaged or
        // still online-only. Authenticate each participating page once.
        for (page, group) in try Dictionary(grouping: items, by: { try db.sourcePage($0.id) }) {
            let records = try await remote.readPage(page)
            try checkReview(source)
            for item in group {
                guard let record = records[item.id], try cipher.readSnapshot(record, id: item.id) == item.snapshot
                else { throw FolderFailure.reviewChanged }
            }
        }
        guard try await remote.inventory().completePages == pages else { throw FolderFailure.reviewChanged }
        try await remote.verify(cipher)
        try db.transaction {
            try checkReview(source)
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
            var plan = source.plan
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
    let copies: [UUID: MediaFile]

    init(_ decision: JournalStore.IncomingDay) throws {
        let merged = decision.merged
        let sources = decision.items.map(\.snapshot.entry) + [decision.local].compactMap { $0 }
        var copies = [UUID: MediaFile]()
        func distinct(_ old: UUID, _ signature: Data) -> UUID {
            let hash = SHA256.hash(data: signature + Data((merged.day.description + old.uuidString).utf8))
            var bytes = Array(hash.prefix(16))
            bytes[6] = (bytes[6] & 15) | 128
            bytes[8] = (bytes[8] & 63) | 128
            return UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        }
        func retained(_ source: Passage, signature: Data, as id: UUID, using used: inout Set<UUID>) throws -> Passage {
            var part = source
            part.id = id
            for i in part.blocks.indices {
                if id != source.id { part.blocks[i].id = distinct(source.blocks[i].id, signature) }
                for (j, file) in source.blocks[i].assets.enumerated() where !used.insert(file.id).inserted {
                    let replacement = distinct(file.id, signature)
                    guard used.insert(replacement).inserted else { throw FolderFailure.writingConflict(merged.day) }
                    part.blocks[i].assets[j].id = replacement
                    copies[replacement] = file
                }
            }
            return part
        }
        // Advance only the logical receipt for each confirmed choice. The physical
        // writing dates, original timezone, edits and unaffected tombstones stay intact.
        var decisions = JournalEntry(day: merged.day)
        var prior = [UUID: Date]()
        var winners = [UUID: (signature: Data, part: Passage)]()
        var extras = [(Data, Passage)]()
        for (id, values) in decision.branches {
            let ordered = values.sorted {
                if $0.value.revision != $1.value.revision { return $0.value.revision > $1.value.revision }
                return $0.key.lexicographicallyPrecedes($1.key)
            }
            guard let winner = ordered.first else { throw JournalFailure.invalid }
            winners[id] = (winner.key, winner.value)
            decisions.passages.append(winner.value)
            for source in sources {
                let edit = source.late.first { $0.id == id }?.revision ?? source.passages.first { $0.id == id }?.revision
                let stamps = [edit, source.restored?[id], source.removals[id]].compactMap { $0 }
                if let latest = stamps.max() { prior[id] = max(prior[id] ?? .distantPast, latest) }
            }
            extras.append(contentsOf: ordered.dropFirst().map { ($0.key, $0.value) })
        }
        decisions.reinstating(over: JournalEntry(day: merged.day, removals: prior), at: .distantPast)
        var result = merged.merging(decisions)
        guard decisions.passages.allSatisfy({ result.passages.contains($0) || result.late.contains($0) }) else {
            throw FolderFailure.sealConflict(merged.day)
        }
        // A winner can bring back a file from a previous keep-all. Only
        // separate actual collisions on its final page, in reading order.
        func separate(_ page: inout [Passage]) throws {
            var used = Set<UUID>()
            for part in page where winners[part.id]?.part != part {
                for file in part.media {
                    guard used.insert(file.id).inserted else { throw FolderFailure.sealConflict(merged.day) }
                }
            }
            for i in page.indices {
                let part = page[i]
                guard let winner = winners[part.id], winner.part == part else { continue }
                page[i] = try retained(part, signature: winner.signature, as: part.id, using: &used)
            }
        }
        try separate(&result.passages)
        try separate(&result.late)
        var used = Set(result.media.map(\.id))
        let existing = Dictionary(grouping: result.passages + result.late, by: \.id)
        var additions = [Passage]()
        for (signature, source) in extras.sorted(by: { $0.0.lexicographicallyPrecedes($1.0) }) {
            let id = distinct(source.id, signature)
            if existing[id] != nil || result.removals[id] != nil {
                // Overlapping confirmations can already contain this exact
                // derivative, including its subsequent edits or deletion.
                // The signature omits modifiedAt. A later rewrite of the same
                // words advances beyond the source's confirmation receipt.
                let confirmed = sources.contains { entry in
                    guard let stamp = entry.restored?[source.id], stamp > source.revision else { return false }
                    return (entry.late.first { $0.id == source.id } ?? entry.passages.first { $0.id == source.id }) == source
                }
                let sameOrigin = (existing[id] ?? []).allSatisfy {
                    $0.beganAt == source.beganAt && $0.offsetSeconds == source.offsetSeconds &&
                    $0.dateOnly == source.dateOnly && $0.revision >= source.revision
                }
                guard confirmed, sameOrigin, (result.removals[id] ?? .distantFuture) > source.revision else {
                    throw FolderFailure.writingConflict(merged.day)
                }
                continue
            }
            additions.append(try retained(source, signature: signature, as: id, using: &used))
        }
        self.copies = copies
        result.appendUnsealed(additions)
        try result.validate()
        guard let checked = result.preservingSeals(from: sources) else { throw FolderFailure.sealConflict(merged.day) }
        entry = checked
    }

    func verify(in media: MediaVault, proofs: [UUID: AttachmentProof]) throws -> [(AttachmentProof, LocalMediaStamp)] {
        try entry.media.map { file in
            try Task.checkCancellation()
            let original = copies[file.id] ?? file
            guard let source = proofs[original.id] else { throw FolderFailure.localOriginal }
            let target = media.url(for: file)
            if file.id != original.id, try media.isMissing(file.fileName) {
                try media.withOriginal(original.fileName, expected: source) { count, read in
                    try media.write(target, size: count, read: read)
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
