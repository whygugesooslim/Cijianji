import Foundation
import SQLCipher

/// Provisional cursors and their records commit together. They are never
/// advertised as the last completed sync until all required originals exist.
struct CloudStaging: Codable {
    var cursor: Data?
    var legacy: Data?
    var tracksMedia: Bool?
}

struct CloudIncoming {
    let id: String
    let snapshot: CloudSnapshot
    var legacy: Bool { id.hasPrefix("v1-") }
}

// This stamp stays in the local index, outside CloudSnapshot. It avoids
// hashing unchanged originals again just because a caption was edited.
struct LocalMediaStamp: Codable, Equatable {
    let number: UInt64
    let bytes: UInt64
    let modified: Date

    init(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let length = attrs[.size] as? NSNumber,
              let date = attrs[.modificationDate] as? Date else { throw JournalFailure.invalid }
        number = inode.uint64Value
        bytes = length.uint64Value
        modified = date
    }
}

struct VerifiedOriginal: Codable {
    let proof: AttachmentProof
    let stamp: LocalMediaStamp?
}

extension JournalDatabase {
    func prepareSync(reset: Bool) throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS sync_inbox(
              id TEXT PRIMARY KEY,day TEXT NOT NULL,payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS sync_pending_days ON sync_inbox(day);
            CREATE TABLE IF NOT EXISTS sync_files(
              id TEXT PRIMARY KEY,proof BLOB NOT NULL,unused REAL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS sync_refs(
              owner TEXT NOT NULL,file TEXT NOT NULL,PRIMARY KEY(owner,file)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS sync_retained ON sync_refs(file);
            """)
        if reset {
            try clearStage()
            try execute("DELETE FROM sync_files; DELETE FROM sync_refs")
        }
    }

    var hasOrphans: Bool {
        (try? query("SELECT 1 FROM sync_files WHERE unused IS NOT NULL LIMIT 1")) == 1
    }

    func clearStage() throws {
        try execute("DELETE FROM sync_inbox; DELETE FROM sync_refs WHERE owner='staging'; DELETE FROM meta WHERE key='sync.staged'")
    }

    func stagedMediaIDs() throws -> Set<String>? {
        guard let stage = try metadata("sync.staged", as: CloudStaging.self) else { return [] }
        // An interrupted download from an earlier build has no complete
        // reference index. Defer collection until it finishes.
        guard stage.tracksMedia == true else { return nil }
        var ids = Set<String>()
        try query("SELECT file FROM sync_refs WHERE owner='staging'") { row in
            guard let value = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            ids.insert(String(cString: value))
        }
        return ids
    }

    func restartStage(legacy: Bool) throws {
        let filter = legacy ? "LIKE" : "NOT LIKE"
        try execute("DELETE FROM sync_inbox WHERE id \(filter) 'v1-%'")
    }

    func stage(_ batch: CloudBatch, legacy: Bool, cipher: CloudCipher) throws {
        for (key, value) in batch.records {
            try Task.checkCancellation()
            let id = legacy ? "v1-" + key : key
            let raw = try value.body()
            let payload = try legacy ? cipher.seal(raw, id: id) : raw
            let snapshot = try decodeSnapshot(payload, id: id, cipher: cipher)
            let day = snapshot.entry.day
            // Keep the union across pages and token restarts until the live
            // rows and their final references commit together.
            for file in snapshot.entry.media {
                try query("INSERT OR IGNORE INTO sync_refs VALUES('staging',?)", key: file.id.uuidString)
            }
            // Day is parsed and re-encoded as a canonical numeric civil date.
            try query("INSERT OR REPLACE INTO sync_inbox VALUES(?,'\(day)',?)", key: id, data: payload)
        }
    }

    private func decodeSnapshot(_ data: Data, id: String, cipher: CloudCipher) throws -> CloudSnapshot {
        let legacy = id.hasPrefix("v1-")
        let body = try cipher.open(data, id: id)
        let item = try legacy
            ? CloudSnapshot(entry: JSONDecoder().decode(JournalEntry.self, from: body), proofs: [:])
            : JSONDecoder().decode(CloudSnapshot.self, from: body)
        try item.validate(legacy: legacy)
        return item
    }

    func stagedDays() throws -> [Day] {
        var days = [Day]()
        try query("SELECT DISTINCT day FROM sync_inbox ORDER BY day DESC") { row in
            guard let text = sqlite3_column_text(row, 0), let day = Day(String(cString: text)) else {
                throw JournalFailure.invalid
            }
            days.append(day)
        }
        return days
    }

    func snapshots(_ day: Day, cipher: CloudCipher) throws -> [CloudIncoming] {
        var items = [CloudIncoming]()
        try query("SELECT payload,id FROM sync_inbox WHERE day=?", key: day.description) { row in
            guard let key = sqlite3_column_text(row, 1) else { throw JournalFailure.invalid }
            let id = String(cString: key)
            let snapshot = try decodeSnapshot(bytes(row), id: id, cipher: cipher)
            guard snapshot.entry.day == day else { throw JournalFailure.invalid }
            items.append(CloudIncoming(id: id, snapshot: snapshot))
        }
        // A late delete must see the earliest deliberate seal, even across pages.
        return items.sorted {
            ($0.snapshot.entry.manualSeal ?? .distantFuture, $0.id) <
            ($1.snapshot.entry.manualSeal ?? .distantFuture, $1.id)
        }
    }

    func verified(_ file: MediaFile) throws -> VerifiedOriginal? {
        var result: VerifiedOriginal?
        try query("SELECT proof FROM sync_files WHERE id=?", key: file.id.uuidString) { row in
            let bytes = try self.bytes(row)
            let decoder = JSONDecoder()
            let item: VerifiedOriginal
            if let cached = try? decoder.decode(VerifiedOriginal.self, from: bytes) {
                item = cached
            } else {
                item = VerifiedOriginal(proof: try decoder.decode(AttachmentProof.self, from: bytes), stamp: nil)
            }
            guard item.proof.fileName == file.fileName else { throw JournalFailure.invalid }
            result = item
        }
        return result
    }

    func confirm(_ file: MediaFile, proof: AttachmentProof, stamp: LocalMediaStamp) throws {
        guard file.fileName == proof.fileName else { throw JournalFailure.invalid }
        let value = VerifiedOriginal(proof: proof, stamp: stamp)
        try query("INSERT OR REPLACE INTO sync_files(id,proof,unused) VALUES(?,?,NULL)",
                  key: file.id.uuidString, data: JSONEncoder().encode(value))
    }

    func tracks(_ file: MediaFile, owner: String) throws -> Bool {
        try query("SELECT 1 FROM sync_refs WHERE owner=? AND file=?", key: owner, text: file.id.uuidString) == 1
    }

    func track(_ entry: JournalEntry, owner: String) throws {
        try query("DELETE FROM sync_refs WHERE owner=?", key: owner)
        for id in Set(entry.media.map(\.id)) {
            try query("INSERT INTO sync_refs VALUES(?,?)", key: owner, text: id.uuidString)
            try query("UPDATE sync_files SET unused=NULL WHERE id=? AND unused IS NOT NULL", key: id.uuidString)
        }
    }

    /// Dry run only. A missing local index or any unfinished transfer blocks
    /// consideration. Other installations' latest snapshots remain independent.
    func orphanCandidates(at now: Date) throws -> Set<UUID> {
        guard try query("SELECT 1 FROM meta WHERE key='sync.staged'") == 0,
              try query("SELECT 1 FROM sync_inbox LIMIT 1") == 0,
              try query("SELECT 1 FROM days WHERE dirty=1 LIMIT 1") == 0,
              let references = try mediaReferences() else { return [] }
        let retained = Set(references.compactMap { $0.split(separator: ".").first.map(String.init) })
        var restored = [String]()
        var pending = [String]()
        var eligible = Set<UUID>()
        let grace = 30 * 86_400.0
        try query("""
            SELECT id,unused FROM sync_files WHERE NOT EXISTS
              (SELECT 1 FROM sync_refs WHERE file=sync_files.id)
            """) { row in
            guard let text = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: text)) else {
                throw JournalFailure.invalid
            }
            if retained.contains(id.uuidString) {
                if sqlite3_column_type(row, 1) != SQLITE_NULL { restored.append(id.uuidString) }
                return
            }
            if sqlite3_column_type(row, 1) == SQLITE_NULL { pending.append(id.uuidString) }
            else if now.timeIntervalSince1970 - sqlite3_column_double(row, 1) >= grace { eligible.insert(id) }
        }
        for id in restored { try query("UPDATE sync_files SET unused=NULL WHERE id=?", key: id) }
        for id in pending {
            try query("UPDATE sync_files SET unused=CAST(?2 AS REAL) WHERE id=?1",
                      key: id, text: String(now.timeIntervalSince1970))
        }
        return eligible
    }
}
