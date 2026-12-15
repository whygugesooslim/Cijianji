import Foundation
import CryptoKit

protocol JournalCloud: Actor {
    func accountID() async throws -> String
    func changes(since token: Data?) async throws -> CloudBatch
    func put(_ data: Data, id: String) async throws
    func fetch(id: String) async throws -> Data?
}

extension CloudVault: JournalCloud {}

struct CloudAgreement: Codable, Equatable, Sendable {
    let account: String
    let installation: UUID
    var enabled: Bool
    var cursor: Data?
    var media: Set<UUID> = []

    func objectID(for day: Day) -> String {
        let source = Data((installation.uuidString + day.description).utf8)
        return "entry-" + SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
    }
}

extension JournalStore {
    func agreement() throws -> CloudAgreement? {
        try db.metadata("sync", as: CloudAgreement.self)
    }

    func chooseSync(enabled: Bool, account: String) throws {
        var plan = try agreement()
        if plan?.account != account {
            plan = CloudAgreement(account: account, installation: UUID(), enabled: enabled)
            try db.markAllChanged()
        }
        plan?.enabled = enabled
        if let plan { try db.setMetadata("sync", plan) }
    }

    func synchronize(with remote: any JournalCloud) async throws {
        guard var plan = try agreement(), plan.enabled else { return }
        func stillCurrent() throws {
            guard try agreement() == plan else { throw CloudVault.Failure.changedAccount }
            guard session == nil else { throw JournalFailure.busy }
            try Task.checkCancellation()
        }
        let account = try await remote.accountID()
        guard plan.account == account else { throw CloudVault.Failure.changedAccount }
        try stillCurrent()
        let batch = try await remote.changes(since: plan.cursor)
        try stillCurrent()
        var incoming: [(key: String, entry: JournalEntry)] = []
        var included = Set<UUID>()
        let decoder = JSONDecoder()
        for (key, data) in batch.records {
            let item = try decoder.decode(JournalEntry.self, from: data)
            try item.validate()
            for asset in item.media {
                included.insert(asset.id)
                if !FileManager.default.fileExists(atPath: media.url(for: asset).path) {
                    guard let bytes = try await remote.fetch(id: "media-" + asset.id.uuidString) else {
                        throw JournalFailure.unavailableMedia
                    }
                    try stillCurrent()
                    try media.save(bytes, as: asset)
                }
            }
            incoming.append((key, item))
        }
        if !incoming.isEmpty || batch.token != plan.cursor {
            // Compute the deliberate seal boundary before considering any
            // deletions in this batch. CloudKit dictionary order is arbitrary.
            incoming.sort {
                ($0.entry.manualSeal ?? .distantFuture, $0.key) < ($1.entry.manualSeal ?? .distantFuture, $1.key)
            }
            try db.transaction {
                for (_, item) in incoming {
                    if let local = try db.entry(item.day) {
                        let result = local.merging(item)
                        if result != local { try db.put(result) }
                    } else {
                        try db.put(item, dirty: false)
                    }
                }
                plan.cursor = batch.token
                plan.media.formUnion(included)
                try db.setMetadata("sync", plan)
            }
        }
        for day in try db.days(visibleOnly: false, changedOnly: true) {
            try stillCurrent()
            guard let item = try db.entry(day) else { continue }
            var sent = Set<UUID>()
            for asset in item.media where !plan.media.contains(asset.id) && !sent.contains(asset.id) {
                try await remote.put(media.load(asset), id: "media-" + asset.id.uuidString)
                try stillCurrent()
                sent.insert(asset.id)
            }
            try await remote.put(JSONEncoder().encode(item), id: plan.objectID(for: day))
            try stillCurrent()
            if try db.entry(day) == item {
                try db.transaction {
                    try db.put(item, dirty: false)
                    if !sent.isEmpty {
                        plan.media.formUnion(sent)
                        try db.setMetadata("sync", plan)
                    }
                }
            }
        }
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
                guard ids.insert(block.id).inserted, (block.kind == .text) == block.assets.isEmpty else {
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
