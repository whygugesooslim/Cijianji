import CryptoKit
import Foundation
import SQLCipher

struct SyncIncoming {
    let id: String
    let snapshot: SyncSnapshot
}

// This stamp stays in the local index, outside SyncSnapshot. It avoids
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
    let stamp: LocalMediaStamp
}

extension JournalDatabase {
    func prepareSync(reset: Bool) throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS folder_pages(id TEXT PRIMARY KEY) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_heads(
              id TEXT PRIMARY KEY,revision INTEGER NOT NULL,digest BLOB NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_inbox(
              id TEXT PRIMARY KEY,day TEXT NOT NULL,payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS folder_pending_days ON folder_inbox(day);
            CREATE TABLE IF NOT EXISTS folder_files(
              id TEXT PRIMARY KEY,proof BLOB NOT NULL,unused REAL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_refs(
              owner TEXT NOT NULL,file TEXT NOT NULL,PRIMARY KEY(owner,file)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS folder_retained ON folder_refs(file);
            """)
        if reset {
            try clearStage()
            try execute("DELETE FROM folder_files; DELETE FROM folder_refs; DELETE FROM folder_pages; DELETE FROM folder_heads")
        }
    }

    var hasOrphans: Bool {
        (try? query("SELECT 1 FROM folder_files WHERE unused IS NOT NULL LIMIT 1")) == 1
    }

    func clearStage() throws {
        try execute("DELETE FROM folder_inbox; DELETE FROM folder_refs WHERE owner='staging'")
    }

    func stagedMediaIDs() throws -> Set<String>? {
        // An unfinished transfer from an older installation may still hold originals.
        // It has no compatible page index. Never collect those files automatically.
        if try query("SELECT 1 FROM meta WHERE key='sync.staged'") > 0 { return nil }
        guard try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='folder_refs'") == 1 else { return [] }
        var ids = Set<String>()
        try query("SELECT file FROM folder_refs WHERE owner='staging'") { row in
            guard let value = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            ids.insert(String(cString: value))
        }
        return ids
    }

    func knownPages() throws -> Set<String> {
        var result = Set<String>()
        try query("SELECT id FROM folder_pages") { row in
            guard let text = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            result.insert(String(cString: text))
        }
        return result
    }

    // Reserve before publication, including after a crash between a file move and its local acknowledgement.
    func nextFolderRevision() throws -> Int64 {
        let previous = try metadata("folder.serial", as: Int64.self) ?? 0
        guard previous < Int64.max else { throw JournalFailure.invalid }
        try setMetadata("folder.serial", previous + 1)
        return previous + 1
    }

    /// Order only snapshots from the same source and date. Other devices always merge independently.
    @discardableResult
    func advance(_ id: String, revision: Int64, payload: Data) throws -> Bool {
        let digest = Data(SHA256.hash(data: payload))
        var newer = true
        try query("SELECT digest,revision FROM folder_heads WHERE id=?", key: id) { row in
            let last = sqlite3_column_int64(row, 1)
            if revision == last, try bytes(row) != digest { throw FolderFailure.invalidObject }
            newer = revision > last
        }
        if newer {
            try query("INSERT OR REPLACE INTO folder_heads VALUES(?,\(revision),?)", key: id, data: digest)
        }
        return newer
    }

    func rememberPage(_ id: String) throws {
        try query("INSERT OR IGNORE INTO folder_pages VALUES(?)", key: id)
    }

    func stage(_ batch: [String: Data], page: String, cipher: SyncCipher) throws {
        for (id, payload) in batch {
            try Task.checkCancellation()
            let snapshot = try cipher.readSnapshot(payload, id: id)
            guard try advance(id, revision: snapshot.revision, payload: payload) else { continue }
            let day = snapshot.entry.day
            // Keep the union of originals until the entire merge commits.
            for file in snapshot.entry.media {
                try query("INSERT OR IGNORE INTO folder_refs VALUES('staging',?)", key: file.id.uuidString)
            }
            try query("INSERT OR REPLACE INTO folder_inbox VALUES(?,'\(day)',?)", key: id, data: payload)
        }
        try rememberPage(page)
    }

    func stagedDays() throws -> [Day] {
        var days = [Day]()
        try query("SELECT DISTINCT day FROM folder_inbox ORDER BY day DESC") { row in
            guard let text = sqlite3_column_text(row, 0), let day = Day(String(cString: text)) else {
                throw JournalFailure.invalid
            }
            days.append(day)
        }
        return days
    }

    func snapshots(_ day: Day, cipher: SyncCipher) throws -> [SyncIncoming] {
        var items = [SyncIncoming]()
        try query("SELECT payload,id FROM folder_inbox WHERE day=?", key: day.description) { row in
            guard let key = sqlite3_column_text(row, 1) else { throw JournalFailure.invalid }
            let id = String(cString: key)
            let snapshot = try cipher.readSnapshot(bytes(row), id: id)
            guard snapshot.entry.day == day else { throw JournalFailure.invalid }
            items.append(SyncIncoming(id: id, snapshot: snapshot))
        }
        // A late delete must see the earliest deliberate seal, even across pages.
        return items.sorted {
            ($0.snapshot.entry.manualSeal ?? .distantFuture, $0.id) <
            ($1.snapshot.entry.manualSeal ?? .distantFuture, $1.id)
        }
    }

    func verified(_ file: MediaFile) throws -> VerifiedOriginal? {
        var result: VerifiedOriginal?
        try query("SELECT proof FROM folder_files WHERE id=?", key: file.id.uuidString) { row in
            let bytes = try self.bytes(row)
            let item = try JSONDecoder().decode(VerifiedOriginal.self, from: bytes)
            guard item.proof.fileName == file.fileName else { throw JournalFailure.invalid }
            result = item
        }
        return result
    }

    func confirm(_ file: MediaFile, proof: AttachmentProof, stamp: LocalMediaStamp) throws {
        guard file.fileName == proof.fileName else { throw JournalFailure.invalid }
        let value = VerifiedOriginal(proof: proof, stamp: stamp)
        try query("INSERT OR REPLACE INTO folder_files(id,proof,unused) VALUES(?,?,NULL)",
                  key: file.id.uuidString, data: JSONEncoder().encode(value))
    }

    func track(_ entry: JournalEntry, owner: String) throws {
        try query("DELETE FROM folder_refs WHERE owner=?", key: owner)
        for id in Set(entry.media.map(\.id)) {
            try query("INSERT INTO folder_refs VALUES(?,?)", key: owner, text: id.uuidString)
            try query("UPDATE folder_files SET unused=NULL WHERE id=? AND unused IS NOT NULL", key: id.uuidString)
        }
    }

    /// Dry run only. A missing local index or any unfinished transfer blocks
    /// consideration. Other installations' latest snapshots remain independent.
    func orphanCandidates(at now: Date) throws -> Set<UUID> {
        guard try query("SELECT 1 FROM folder_inbox LIMIT 1") == 0,
              try query("SELECT 1 FROM folder_refs WHERE owner='staging' LIMIT 1") == 0,
              try query("SELECT 1 FROM days WHERE dirty=1 LIMIT 1") == 0,
              let references = try mediaReferences() else { return [] }
        let retained = Set(references.compactMap { $0.split(separator: ".").first.map(String.init) })
        var restored = [String]()
        var pending = [String]()
        var eligible = Set<UUID>()
        let grace = 30 * 86_400.0
        try query("""
            SELECT id,unused FROM folder_files WHERE NOT EXISTS
              (SELECT 1 FROM folder_refs WHERE file=folder_files.id)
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
        for id in restored { try query("UPDATE folder_files SET unused=NULL WHERE id=?", key: id) }
        for id in pending {
            try query("UPDATE folder_files SET unused=CAST(?2 AS REAL) WHERE id=?1",
                      key: id, text: String(now.timeIntervalSince1970))
        }
        return eligible
    }
}
