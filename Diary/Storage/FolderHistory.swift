import CryptoKit
import DiaryDomain
import Foundation

/// A day travels as one page, but independent edits to different passages
/// must still merge. Keep one frontier per passage, not a log of keystrokes.
struct FolderHistory: Codable {
    typealias Clock = [String: Int64]
    private struct Receipt: Codable {
        var clock: Clock
        // Empty means removed. Nil means not yet published.
        var writing: Set<Data>?
        var movedAt: Date?
    }
    private var receipts = [UUID: Receipt]()
    var isEmpty: Bool { receipts.isEmpty }
    private static func key(_ day: Day) -> String { "folder.history.\(day)" }

    static func read(_ day: Day, from db: JournalDatabase) throws -> Self {
        try db.metadata(key(day), as: Self.self) ?? Self()
    }

    func save(_ day: Day, to db: JournalDatabase) throws {
        try db.setMetadata(Self.key(day), self)
    }

    // Moving withdraws only the writing the user saw, even when a newer
    // edit crosses it offline. A deletion has different intent.
    static func noteMove(_ id: UUID, from entry: JournalEntry, in db: JournalDatabase) throws {
        var history = try read(entry.day, from: db)
        history.receipts[id, default: Receipt(clock: [:])].movedAt = entry.removals[id]
        try history.save(entry.day, to: db)
    }

    // A move back, an automatic seal or finishing an identical draft must
    // not manufacture a new edit. Include stamps, runs, captions and files.
    private static func signatures(_ parts: [Passage], removals: [UUID: Date] = [:]) throws -> [UUID: Set<Data>] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var values = removals.mapValues { _ in Set<Data>() }
        for var passage in parts {
            passage.modifiedAt = nil
            let digest = Data(SHA256.hash(data: try encoder.encode(passage)))
            values[passage.id, default: []].insert(digest)
        }
        return values
    }

    private static func signatures(_ entry: JournalEntry) throws -> [UUID: Set<Data>] {
        try signatures(entry.passages + entry.late, removals: entry.removals)
    }

    func publishing(_ entry: JournalEntry, proofs: [String: AttachmentProof], owner: String,
                    revision: Int64) throws -> SyncSnapshot {
        var result = [UUID: Clock]()
        for (id, writing) in try Self.signatures(entry) {
            var clock = receipts[id]?.clock ?? [:]
            if receipts[id]?.writing != writing || clock.isEmpty {
                guard revision > clock[owner, default: 0] else { throw JournalFailure.invalid }
                clock[owner] = revision
            }
            result[id] = clock
        }
        let moved = Set(entry.removals.compactMap { receipts[$0.key]?.movedAt == $0.value ? $0.key : nil })
        return SyncSnapshot(entry: entry, proofs: proofs, revision: revision, clocks: result,
                            moved: moved.isEmpty ? nil : moved)
    }

    static func acknowledge(_ item: SyncSnapshot, in db: JournalDatabase) throws {
        guard let clocks = item.clocks else { throw JournalFailure.invalid }
        var history = Self()
        for (id, writing) in try signatures(item.entry) {
            guard let clock = clocks[id] else { throw JournalFailure.invalid }
            let moved = item.moved?.contains(id) == true ? item.entry.removals[id] : nil
            history.receipts[id] = Receipt(clock: clock, writing: writing, movedAt: moved)
        }
        try history.save(item.entry.day, to: db)
    }

    private struct Version {
        var writing: Set<Data>
        let clock: Clock
        let source: String?
        let deleted: Bool
        var pending = false
        var legacy = false
        var movedAt: Date?

        func excluding(_ original: Set<Data>) -> Self? {
            var draft = self
            draft.writing.subtract(original)
            return draft.writing.isEmpty && !deleted ? nil : draft
        }

        func follows(_ prior: Version, owner: String) -> Bool {
            // Our earlier upload can arrive after an interrupted acknowledgement.
            if pending && prior.source == owner { return true }
            guard !prior.pending, !prior.clock.isEmpty, pending || clock != prior.clock else { return false }
            return prior.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
        }
    }

    // Only a user-confirmed resolution may split concurrent versions into passages.
    func merging(_ local: JournalEntry?, with items: [SyncIncoming], result: JournalEntry, sharing: Set<UUID>,
                 owner: String, reserved: Int64, legacyPending: Bool, keeping: Bool) throws
        -> (history: Self, branches: [UUID: [Data: Passage]]) {
        var versions = [UUID: [Version]]()
        if let local {
            // Existing v1 installations have no per-passage receipts. Only a
            // clean day can safely be treated as already acknowledged.
            let cleanLegacy = isEmpty && !legacyPending
            for (id, writing) in try Self.signatures(local) {
                let known = receipts[id]
                let moved = known?.movedAt == local.removals[id] ? known?.movedAt : nil
                versions[id] = [Version(writing: writing, clock: known?.clock ?? [:],
                                        source: nil, deleted: local.removals[id] != nil,
                                        pending: !cleanLegacy && known?.writing != writing,
                                        legacy: cleanLegacy, movedAt: moved)]
            }
        }
        for item in items {
            let page = item.snapshot
            if item.id == owner {
                // A copied installation can reuse this identity. An unreserved
                // serial cannot be one of our interrupted publications.
                guard page.revision <= reserved else { throw FolderFailure.writingConflict(result.day) }
            }
            for (id, writing) in try Self.signatures(page.entry) {
                let clock = page.clocks?[id] ?? [item.id: page.revision]
                let moved = page.moved?.contains(id) == true ? page.entry.removals[id] : nil
                versions[id, default: []].append(Version(writing: writing, clock: clock, source: item.id,
                                                         deleted: page.entry.removals[id] != nil,
                                                         legacy: page.clocks == nil, movedAt: moved))
            }
        }
        let retained = try Self.signatures(result)
        let protection = result.draftProtection
        let originals = try Self.signatures(protection.originals)
        var merged = Self()
        var branches = [UUID: [Data: Passage]]()
        for (id, all) in versions {
            guard let full = retained[id] else { throw FolderFailure.writingConflict(result.day) }
            // Frozen writing was already checked by preservingSeals. Only
            // the draft and actual removals contribute to its edit clock.
            let candidates = originals[id].map { frozen in all.compactMap { $0.excluding(frozen) } } ?? all
            let writing = originals[id].map { full.subtracting($0) } ?? full
            let canDecide = !protection.locked.contains(id)
            let kept = candidates.filter { $0.writing.isSubset(of: writing) && $0.writing.isEmpty == writing.isEmpty }
            var conflict = sharing.contains(id)
            if !writing.isEmpty, result.removals[id] == nil, canDecide {
                for removed in candidates where removed.writing.isEmpty && removed.movedAt == nil && !removed.legacy {
                    if !kept.contains(where: { $0.follows(removed, owner: owner) }) { conflict = true }
                }
            }
            for lost in candidates where !lost.writing.isSubset(of: writing) {
                // A v1 deletion can retire an unedited, acknowledged original.
                if writing.isEmpty, !lost.pending, kept.contains(where: \.legacy),
                   !Self.hasRevision(id, in: local, items: items) { continue }
                if !kept.contains(where: { $0.follows(lost, owner: owner) }) { conflict = true }
            }
            if conflict {
                guard keeping, canDecide else {
                    throw FolderFailure.writingConflict(result.day)
                }
                var distinct = [Data: Passage]()
                for version in candidates where !version.writing.isEmpty {
                    // A fresh reader can see both an old base and the two edits made from it.
                    if candidates.contains(where: { $0.follows(version, owner: owner) }) { continue }
                    let source = version.source == nil ? local : items.first { $0.id == version.source }?.snapshot.entry
                    guard version.writing.count == 1, let signature = version.writing.first,
                          let part = source?.late.first(where: { $0.id == id }) ??
                            source?.passages.first(where: { $0.id == id }) else { throw JournalFailure.invalid }
                    if let old = distinct[signature], old.revision >= part.revision { continue }
                    distinct[signature] = part
                }
                guard !distinct.isEmpty else { throw FolderFailure.writingConflict(result.day) }
                branches[id] = distinct
            }
            var clock = Clock()
            for item in candidates { clock.merge(item.clock, uniquingKeysWith: max) }
            let published = !conflict && kept.contains { !$0.pending && $0.writing == writing }
            let moved = conflict ? nil : candidates.compactMap(\.movedAt).first { $0 == result.removals[id] }
            merged.receipts[id] = Receipt(clock: clock, writing: published ? full : nil, movedAt: moved)
        }
        return (merged, branches)
    }

    private static func hasRevision(_ id: UUID, in local: JournalEntry?, items: [SyncIncoming]) -> Bool {
        ([local].compactMap { $0 } + items.map(\.snapshot.entry)).contains { entry in
            entry.restored?[id] != nil || (entry.passages + entry.late).contains {
                $0.id == id && $0.modifiedAt != nil && $0.modifiedAt != $0.beganAt
            }
        }
    }
}
