import CryptoKit
import DiaryDomain
import Foundation
import SQLCipher

struct StagedDay {
    let day: Day
    let bytes: Int
    let hasMedia: Bool
}

struct SyncIncoming: Equatable, Sendable {
    let id: String
    let snapshot: SyncSnapshot
}

// A revision can survive under several immutable filenames while a peer
// repacks it. This order is shared by the index and the directory cleaner.
struct FolderPage: Sendable, Equatable {
    let id: String
    let width: Int

    func preferred(to other: Self) -> Bool {
        width == other.width ? id < other.id : width > other.width
    }
}

// A restored SQLite file can still carry a peer's source and revision.
// Pair each reservation with a device-local, non-backed-up receipt. The
// file number also distinguishes two whole-library copies on one volume.
struct FolderWriter: Codable {
    static let name = ".folder-writer"
    private static let key = "folder.writer"
    private let nonce: UUID
    private let number: UInt64
    private let revision: Int64

    /// False means the caller must allocate a new writer in this transaction.
    static func claim(_ folder: URL, db: JournalDatabase) throws -> Bool {
        let file = folder.appending(path: name)
        let serial = try db.folderSerial
        let prior = try db.metadata(key, as: Self.self)
        let exists = FileManager.default.fileExists(atPath: file.path)
        if exists {
            let stamp = try LocalMediaStamp(file)
            guard stamp.bytes == 36, let nonce = UUID(uuidString: try String(contentsOf: file, encoding: .utf8))
            else { throw JournalFailure.invalid }
            if let prior, prior.revision == serial, stamp.number == prior.number, nonce == prior.nonce {
                return true
            }
        }
        // In-place upgrade of an older store with its original credential.
        let legacy = prior == nil && !exists
        try reserve(serial, in: folder, db: db)
        return legacy
    }

    // Leave an unmatched local nonce *before* saving a recovered key. Even
    // after a restart it cannot look like a legacy in-place upgrade. An
    // intentionally disconnected writer can still prove its local binding.
    static func prepareRecovery(in folder: URL, disconnected: Bool) throws {
        let file = folder.appending(path: name)
        if disconnected, FileManager.default.fileExists(atPath: file.path) { return }
        _ = try issue(file)
    }

    private static func issue(_ url: URL) throws -> UUID {
        let nonce = UUID()
        var file = url
        try Data(nonce.uuidString.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try file.setResourceValues(flags)
        return nonce
    }

    static func reserve(_ revision: Int64, in folder: URL, db: JournalDatabase) throws {
        let file = folder.appending(path: name)
        let nonce = try issue(file)
        let number = try LocalMediaStamp(file).number
        try db.setMetadata(key, Self(nonce: nonce, number: number, revision: revision))
    }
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

// Forgetting a folder or archiving its files preserves its proof in
// original_proofs. The old acknowledgement's extra stamp is ignored:
// knowing the correct bytes does not imply that a new folder has them.
struct OriginalRecord: Codable {
    let proof: AttachmentProof
    var stamp: LocalMediaStamp?
}

extension JournalDatabase {
    // Even a fast path reusing an unchanged file stamp must not choose
    // between two disagreeing records for the same original.
    func originalRecord(_ id: UUID, named name: String? = nil) throws -> OriginalRecord? {
        var result: OriginalRecord?
        try query("""
            SELECT proof,0 FROM original_proofs WHERE id=?1
            UNION ALL SELECT proof,1 FROM folder_files WHERE id=?1
            """, key: id.uuidString) { row in
            let data = try self.bytes(row)
            guard var record = try? JSONDecoder().decode(OriginalRecord.self, from: data),
                  record.proof.valid(for: name ?? MediaFile(id: id, name: record.proof.fileName).fileName),
                  result == nil || result?.proof == record.proof else { throw JournalFailure.invalid }
            if sqlite3_column_int(row, 1) == 0 { record.stamp = nil }
            else if record.stamp == nil { throw JournalFailure.invalid }
            if result?.stamp == nil { result = record }
        }
        return result
    }

    func originalProof(_ name: String) throws -> AttachmentProof? {
        guard let id = UUID(uuidString: (name as NSString).deletingPathExtension),
              MediaFile(id: id, name: name).fileName == name else { throw JournalFailure.invalid }
        return try originalRecord(id, named: name)?.proof
    }

    func rememberOriginal(_ proof: AttachmentProof) throws {
        if let existing = try originalProof(proof.fileName) {
            guard existing == proof else { throw JournalFailure.invalid }
            return
        }
        guard proof.valid() else { throw JournalFailure.invalid }
        try query("INSERT INTO original_proofs VALUES(?,?)",
                  key: (proof.fileName as NSString).deletingPathExtension,
                  data: JSONEncoder().encode(OriginalRecord(proof: proof)))
    }

    func prepareSync(reset: Bool) throws {
        try execute("""
            CREATE INDEX IF NOT EXISTS dirty_days ON days(day) WHERE dirty=1;
            CREATE TABLE IF NOT EXISTS folder_pages(id TEXT PRIMARY KEY) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_heads(
              id TEXT PRIMARY KEY,revision INTEGER NOT NULL,digest BLOB NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_sources(
              id TEXT PRIMARY KEY,page TEXT NOT NULL,day TEXT NOT NULL,media INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS forget_folder_source AFTER INSERT ON folder_heads BEGIN
              DELETE FROM folder_sources WHERE id=NEW.id;
            END;
            CREATE TABLE IF NOT EXISTS folder_copies(
              id TEXT NOT NULL,page TEXT NOT NULL,width INTEGER NOT NULL,PRIMARY KEY(id,page)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS copies_by_page ON folder_copies(page);
            CREATE TRIGGER IF NOT EXISTS new_folder_revision AFTER INSERT ON folder_heads BEGIN
              DELETE FROM folder_copies WHERE id=NEW.id;
            END;
            CREATE TRIGGER IF NOT EXISTS drop_folder_copies AFTER DELETE ON folder_pages BEGIN
              DELETE FROM folder_copies WHERE page=OLD.id;
            END;
            CREATE TABLE IF NOT EXISTS folder_inbox(
              id TEXT PRIMARY KEY,day TEXT NOT NULL,payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS folder_pending_days ON folder_inbox(day);
            CREATE INDEX IF NOT EXISTS folder_unused ON folder_files(unused) WHERE unused IS NOT NULL;
            CREATE TABLE IF NOT EXISTS folder_refs(
              owner TEXT NOT NULL,file TEXT NOT NULL,PRIMARY KEY(owner,file)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS folder_retained ON folder_refs(file);
            """)
        if reset {
            try execute("DELETE FROM folder_inbox; DELETE FROM meta WHERE key GLOB 'folder.history.*'")
            try execute("DELETE FROM folder_files; DELETE FROM folder_refs; DELETE FROM folder_pages; DELETE FROM folder_heads; DELETE FROM folder_sources")
        }
    }

    func ensureSyncSchema() throws {
        if try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name IN ('folder_sources','folder_copies')") < 2 {
            try transaction { try prepareSync(reset: false) }
        }
    }

    var hasOrphans: Bool {
        (try? query("SELECT 1 FROM folder_files WHERE unused IS NOT NULL LIMIT 1")) == 1
    }

    // Only a folder reset can discard the inbox. New snapshots and their
    // references leave it individually in finishIncoming, with the day's text.
    func releaseLegacyStage() throws {
        try execute("DELETE FROM folder_refs WHERE owner='staging' AND NOT EXISTS (SELECT 1 FROM folder_inbox)")
    }

    func stagedMediaIDs() throws -> Set<String>? {
        // An unfinished transfer from an older installation may still hold originals.
        // It has no compatible page index. Never collect those files automatically.
        if try query("SELECT 1 FROM meta WHERE key='sync.staged'") > 0 { return nil }
        guard try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='folder_refs'") == 1 else { return [] }
        var ids = Set<String>()
        try query("SELECT file FROM folder_refs WHERE owner='staging' OR owner GLOB 'pending-*'") { row in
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

    var folderSerial: Int64 {
        get throws { try metadata("folder.serial", as: Int64.self) ?? 0 }
    }

    func hasLaterPublication(of plan: SyncAgreement) throws -> Bool {
        let serial = try folderSerial
        var found = false
        try query("""
            SELECT i.day,i.id FROM folder_inbox i CROSS JOIN folder_heads h
            ON h.id=i.id WHERE h.revision>\(serial)
            """) { row in
            try Task.checkCancellation()
            guard let date = sqlite3_column_text(row, 0), let day = Day(String(cString: date)),
                  let id = sqlite3_column_text(row, 1) else { throw JournalFailure.invalid }
            if !found { found = plan.objectID(for: day) == String(cString: id) }
        }
        return found
    }

    // Reserve before publication, including after a crash between a file move and its local acknowledgement.
    func nextFolderRevision(in folder: URL) throws -> Int64 {
        try transaction {
            let previous = try folderSerial
            guard previous < Int64.max else { throw JournalFailure.invalid }
            try setMetadata("folder.serial", previous + 1)
            // A crash or rollback before the commit can only cause a new
            // source to be allocated. No page is published until both succeed.
            try FolderWriter.reserve(previous + 1, in: folder, db: self)
            return previous + 1
        }
    }

    /// Order only snapshots from the same source and date. Other devices always merge independently.
    @discardableResult
    func advance(_ id: String, snapshot: SyncSnapshot, payload: Data, page: FolderPage) throws -> Bool {
        let revision = snapshot.revision
        var previous: Int64 = 0
        var priorDigest: Data?
        try query("SELECT digest,revision FROM folder_heads WHERE id=?", key: id) { row in
            previous = sqlite3_column_int64(row, 1)
            if revision == previous { priorDigest = try bytes(row) }
        }
        guard revision >= previous else { return false }
        let digest = Data(SHA256.hash(data: payload))
        let flag = snapshot.entry.media.isEmpty ? 0 : 1
        if let priorDigest {
            guard priorDigest == digest else { throw FolderFailure.invalidObject }
            if flag != 0, try query("SELECT 1 FROM folder_sources WHERE id=? AND page=''", key: id) > 0 {
                // A returning page must protect the original without replaying edits.
                try track(snapshot.entry, owner: id)
            }
        } else {
            try query("INSERT OR REPLACE INTO folder_heads VALUES(?,\(revision),?)", key: id, data: digest)
        }
        try rememberCopy(page, owner: id)
        let selected = priorDigest == nil ? page : try preferredCopy(id) ?? page
        try query("INSERT OR REPLACE INTO folder_sources VALUES(?,?,'\(snapshot.entry.day)',\(flag))",
                  key: id, text: selected.id)
        return revision > previous
    }

    func rememberCopy(_ page: FolderPage, owner: String) throws {
        try query("INSERT OR IGNORE INTO folder_copies VALUES(?,?,\(page.width))", key: owner, text: page.id)
    }

    private func preferredCopy(_ owner: String, excluding missing: Set<String> = []) throws -> FolderPage? {
        var best: FolderPage?
        try query("SELECT page,width FROM folder_copies WHERE id=?", key: owner) { row in
            guard let value = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            let page = FolderPage(id: String(cString: value), width: Int(sqlite3_column_int(row, 1)))
            guard !missing.contains(page.id) else { return }
            if let best, best.preferred(to: page) { return }
            best = page
        }
        return best
    }

    /// Restore the preferred pointer from authenticated copies. A legacy
    /// index may lack any record of the original location or its aliases.
    func relinkMissingPages(_ missing: Set<String>) throws -> Bool {
        var affected = [String]()
        try query("SELECT id,page FROM folder_sources") { row in
            guard let owner = sqlite3_column_text(row, 0), let page = sqlite3_column_text(row, 1)
            else { throw JournalFailure.invalid }
            if missing.contains(String(cString: page)) { affected.append(String(cString: owner)) }
        }
        var legacy = false
        for owner in affected {
            try Task.checkCancellation()
            if let copy = try preferredCopy(owner, excluding: missing) {
                try query("UPDATE folder_sources SET page=?2 WHERE id=?1", key: owner, text: copy.id)
            } else if try preferredCopy(owner) == nil {
                legacy = true
            }
        }
        return legacy
    }

    func rememberPage(_ id: String) throws {
        try query("INSERT OR IGNORE INTO folder_pages VALUES(?)", key: id)
    }

    func stage(_ batch: [String: Data], page: String, cipher: SyncCipher) throws {
        let copy = FolderPage(id: page, width: batch.count)
        for (id, payload) in batch {
            try Task.checkCancellation()
            let snapshot = try cipher.readSnapshot(payload, id: id)
            guard try advance(id, snapshot: snapshot, payload: payload, page: copy) else { continue }
            let day = snapshot.entry.day
            try track(snapshot.entry, owner: "pending-" + id)
            try query("INSERT OR REPLACE INTO folder_inbox VALUES(?,'\(day)',?)", key: id, data: payload)
        }
        try rememberPage(page)
    }

    // Old indexes only recorded hashes, without an owner-to-page mapping.
    // Recover that mapping lazily if a page disappears or cleanup is requested.
    var hasUnknownSources: Bool {
        get throws {
            try query("SELECT 1 FROM folder_heads h LEFT JOIN folder_sources s ON h.id=s.id WHERE s.id IS NULL LIMIT 1") > 0
        }
    }

    func currentPages() throws -> Set<String> {
        var pages = Set<String>()
        try query("SELECT page FROM folder_sources") { row in
            guard let text = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            pages.insert(String(cString: text))
        }
        return pages
    }

    func sourcePage(_ id: String) throws -> String {
        var page: String?
        try query("SELECT page FROM folder_sources WHERE id=?", key: id) { row in
            if let value = sqlite3_column_text(row, 0) { page = String(cString: value) }
        }
        guard let page, !page.isEmpty else { throw FolderFailure.reviewChanged }
        return page
    }

    func forgetPages(_ pages: Set<String>) throws {
        for id in pages { try query("DELETE FROM folder_pages WHERE id=?", key: id) }
    }

    // Only after explicit reselection, a full rescan and an empty inbox.
    // Keep each missing source's high-water mark to reject stale replays.
    // Its content will be published under this replica's own identity.
    func reseedMissingSources() throws {
        try execute("""
            UPDATE folder_sources SET page='' WHERE page<>''
                AND NOT EXISTS (SELECT 1 FROM folder_pages WHERE id=folder_sources.page);
            INSERT OR IGNORE INTO folder_sources(id,page,day,media)
                SELECT id,'','',0 FROM folder_heads;
            DELETE FROM folder_refs WHERE owner IN (SELECT id FROM folder_sources WHERE page='');
            """)
    }

    func hasStagedDays() throws -> Bool {
        try query("SELECT 1 FROM folder_inbox LIMIT 1") > 0
    }

    func stagedDays() throws -> [StagedDay] {
        var days = [StagedDay]()
        try query("""
            SELECT i.day,SUM(length(i.payload)),MAX(COALESCE(s.media,1))
            FROM folder_inbox i LEFT JOIN folder_sources s ON i.id=s.id
            GROUP BY i.day ORDER BY 3,i.day DESC
            """) { row in
            guard let text = sqlite3_column_text(row, 0), let day = Day(String(cString: text)) else {
                throw JournalFailure.invalid
            }
            days.append(StagedDay(day: day, bytes: Int(sqlite3_column_int64(row, 1)),
                                  hasMedia: sqlite3_column_int(row, 2) != 0))
        }
        return days
    }

    func finishIncoming(_ item: SyncIncoming) throws {
        try track(item.snapshot.entry, owner: item.id)
        try query("DELETE FROM folder_refs WHERE owner=?", key: "pending-" + item.id)
        try query("DELETE FROM folder_inbox WHERE id=?", key: item.id)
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

    func verified(_ file: MediaFile) throws -> OriginalRecord? {
        let record = try originalRecord(file.id, named: file.fileName)
        return record?.stamp == nil ? nil : record
    }

    // The covering index holds IDs only. Defer reading proofs and the local
    // reference list until a currently referenced original is actually absent.
    func missingOriginals(among present: Set<String>, excluding blocked: Set<UUID>) throws -> [MediaFile] {
        var missing = Set<UUID>()
        try query("SELECT DISTINCT file FROM folder_refs") { row in
            guard let value = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            let id = String(cString: value)
            guard !present.contains("media-" + id) else { return }
            if let uuid = UUID(uuidString: id), !blocked.contains(uuid) { missing.insert(uuid) }
        }
        guard !missing.isEmpty, let retained = try mediaReferences(readUnindexed: true) else { return [] }
        return try proofs(for: missing).compactMap { id, proof in
            retained.contains(proof.fileName) ? MediaFile(id: id, name: proof.fileName) : nil
        }
    }

    func proofs(for ids: Set<UUID>) throws -> [UUID: AttachmentProof] {
        var proofs = [UUID: AttachmentProof]()
        for id in ids {
            try Task.checkCancellation()
            guard let record = try originalRecord(id), record.stamp != nil else { continue }
            proofs[id] = record.proof
        }
        return proofs
    }

    func confirm(_ file: MediaFile, proof: AttachmentProof, stamp: LocalMediaStamp) throws {
        guard proof.valid(for: file.fileName) else { throw JournalFailure.invalid }
        if let known = try originalProof(file.fileName), known != proof { throw JournalFailure.invalid }
        let value = OriginalRecord(proof: proof, stamp: stamp)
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

    // Receiving a peer's deletion should not produce an automatic echo.
    // Explicit maintenance can advance our own obsolete snapshot once, so
    // its historical reference does not pin the original forever.
    func retireOwnReferences(_ plan: SyncAgreement, version: Version) throws {
        var days = [String]()
        try query("""
            SELECT s.id,s.day FROM folder_sources s
            JOIN days d ON d.day=s.day
            LEFT JOIN day_info i ON i.day=d.day
            LEFT JOIN draft_info p ON p.day=d.day
            WHERE s.media=1 AND s.page<>'' AND d.dirty=0
              AND EXISTS (SELECT 1 FROM folder_refs r WHERE r.owner=s.id
                AND (d.visible=0 OR instr(COALESCE(i.files,p.files),r.file||'.')=0))
            """) { row in
            try Task.checkCancellation()
            guard let source = sqlite3_column_text(row, 0),
                  let value = sqlite3_column_text(row, 1),
                  let day = Day(String(cString: value)) else { throw JournalFailure.invalid }
            if plan.objectID(for: day) == String(cString: source) { days.append(day.description) }
        }
        guard !days.isEmpty else { return }
        try transaction(ifCurrent: version) {
            for day in days {
                try Task.checkCancellation()
                try query("UPDATE days SET dirty=1 WHERE day=?", key: day)
            }
        }
    }

    /// Eligibility only. A missing local index or any unfinished transfer blocks
    /// consideration. Other installations' latest snapshots remain independent.
    func orphanCandidates(at now: Date, present: Set<String>? = nil) throws -> Set<UUID> {
        guard try !hasStagedDays(),
              try query("SELECT 1 FROM folder_refs WHERE owner='staging' LIMIT 1") == 0,
              try query("SELECT 1 FROM days WHERE dirty=1 LIMIT 1") == 0,
              try query("SELECT 1 FROM folder_files WHERE NOT EXISTS (SELECT 1 FROM folder_refs WHERE file=folder_files.id) LIMIT 1") > 0,
              let references = try mediaReferences() else { return [] }
        let retained = Set(references.compactMap { $0.split(separator: ".").first.map(String.init) })
        var restored = [String]()
        var pending = [String]()
        var absent = [String]()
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
            else if now.timeIntervalSince1970 - sqlite3_column_double(row, 1) >= grace {
                if let present, !present.contains("media-" + id.uuidString) { absent.append(id.uuidString) }
                else { eligible.insert(id) }
            }
        }
        // Drop only the directory acknowledgement. The database trigger
        // retains the proof for a future repair from a different source.
        for id in absent { try query("DELETE FROM folder_files WHERE id=?", key: id) }
        for id in restored { try query("UPDATE folder_files SET unused=NULL WHERE id=?", key: id) }
        for id in pending {
            try query("UPDATE folder_files SET unused=CAST(?2 AS REAL) WHERE id=?1",
                      key: id, text: String(now.timeIntervalSince1970))
        }
        return eligible
    }
}
