import DiaryDomain
import Foundation
import CryptoKit
import SQLCipher

/// A connection stays on one executor. Only the main connection owns schema changes.
final class JournalDatabase {
    private let db: OpaquePointer
    private(set) var lease: DirectoryLease?
    private(set) var closed = false
    var access: VaultSession?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private(set) var cloudHours: [Day: Int]?
    private(set) var contentVersion: UInt64 = 0
    private var verifiedEdit: (id: UUID, local: UInt64, external: Int64)?
    private var draftParts = [UUID: (part: Passage, json: Data)]()
    #if DEBUG
    private(set) var reusedPassages = 0
    #endif

    enum Role { case library, reader, maintenance }
    var writesReserved = false

    func didRestore() {
        draftParts.removeAll()
        cloudHours = nil
        contentVersion &+= 1
    }

    init(folder: URL, key: SymmetricKey? = nil, memoryOnly: Bool = false, role: Role = .library,
         lease: DirectoryLease? = nil) throws {
        let file = folder.appendingPathComponent("Journal.sqlite")
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        if role == .library && !memoryOnly {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        }
        if !memoryOnly { self.lease = try lease ?? DirectoryLease(folder) }
        let existing = !memoryOnly && FileManager.default.fileExists(atPath: file.path)
        if existing, try FileFrames.regularSize(file) == 0 { throw JournalFailure.invalid }
        guard existing || role == .library else { throw JournalFailure.invalid }
        var connection: OpaquePointer?
        let flags = role == .reader ? SQLITE_OPEN_READONLY :
            (role == .maintenance ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let status = sqlite3_open_v2(memoryOnly ? ":memory:" : file.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw JournalFailure.storage("无法打开本机日记库。")
        }
        db = connection
        // A transfer may briefly hold a shared lock while copying one row.
        // Give its cursor time to close before reporting a failed autosave.
        sqlite3_busy_timeout(db, role == .library ? 100 : 500)
        if let key {
            let result = Self.withRawKey(key) { sqlite3_key(db, $0, $1) }
            guard result == SQLITE_OK, try query("PRAGMA cipher_version") == 1 else { throw JournalFailure.invalid }
        }
        // Force authentication before changing the schema or creating an index.
        if existing, try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='days'") != 1 {
            throw JournalFailure.invalid
        }
        // Bound the decrypted page cache independently of the library size.
        encoder.outputFormatting = .sortedKeys
        if role != .library {
            // No migrations or journal changes on a transfer connection. Its
            // page cache is independent of the active reader's working set.
            try execute("PRAGMA cache_size=-2048; PRAGMA temp_store=MEMORY")
            if role == .maintenance { try execute("PRAGMA secure_delete=ON") }
            return
        }
        if key != nil { try execute("PRAGMA cache_size=-16384") }
        if !memoryOnly { try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path) }
        try execute("""
            PRAGMA secure_delete=ON;
            PRAGMA temp_store=MEMORY;
            CREATE TABLE IF NOT EXISTS days(
              day TEXT PRIMARY KEY, entry BLOB NOT NULL, visible INTEGER NOT NULL, dirty INTEGER NOT NULL, sealed INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS unsealed ON days(day) WHERE visible=1 AND sealed=0;
            CREATE INDEX IF NOT EXISTS visible_dates ON days(day) WHERE visible=1;
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS original_proofs(
              id TEXT PRIMARY KEY, proof BLOB NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS folder_files(
              id TEXT PRIMARY KEY,proof BLOB NOT NULL,unused REAL
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS retain_original_proof BEFORE DELETE ON folder_files BEGIN
              INSERT OR IGNORE INTO original_proofs(id,proof) VALUES(OLD.id,OLD.proof);
            END;
            CREATE TABLE IF NOT EXISTS day_info(
              day TEXT PRIMARY KEY, hour INTEGER, files TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS draft_info(
              day TEXT PRIMARY KEY, hour INTEGER, files TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TRIGGER IF NOT EXISTS finish_draft AFTER INSERT ON day_info BEGIN
              DELETE FROM draft_info WHERE day=NEW.day;
            END;
            CREATE TABLE IF NOT EXISTS search_media(
              day TEXT PRIMARY KEY, ordinary INTEGER NOT NULL, additional INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS search_text(
              day TEXT NOT NULL, part INTEGER NOT NULL, late INTEGER NOT NULL, simple INTEGER NOT NULL, body TEXT NOT NULL,
              PRIMARY KEY(day DESC,part)
            );
            """)
        if try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='search_caption'") == 0 {
            // Only photo and drawing days need the existing background indexer.
            // Keep the original entries, their media references and sync state intact.
            let images = MediaFilter.photo.rawValue | MediaFilter.drawing.rawValue
            try transaction {
                try execute("""
                    CREATE TABLE search_caption(
                      day TEXT NOT NULL, kind INTEGER NOT NULL, body TEXT NOT NULL, late INTEGER NOT NULL,
                      PRIMARY KEY(day,kind)
                    ) WITHOUT ROWID;
                    CREATE TRIGGER forget_caption AFTER DELETE ON search_media BEGIN
                      DELETE FROM search_caption WHERE day=OLD.day;
                    END;
                    DELETE FROM search_media WHERE (ordinary | additional) & \(images);
                    """)
            }
        }
        if !existing { try setMetadata("search.spelling.2", Int64(-1)) }
        // Older versions write INSERT OR REPLACE with exactly five values.
        // Keep that format, and invalidate derived data even when an older app writes.
        for (name, event, key) in [("insert", "INSERT", "NEW"), ("edit", "UPDATE OF entry,visible", "OLD"),
                                   ("remove", "DELETE", "OLD")] {
            try execute("""
                CREATE TRIGGER IF NOT EXISTS forget_\(name) AFTER \(event) ON days BEGIN
                  DELETE FROM day_info WHERE day=\(key).day;
                  DELETE FROM search_text WHERE day=\(key).day;
                END;
                CREATE TRIGGER IF NOT EXISTS forget_search_media_\(name) AFTER \(event) ON days BEGIN
                  DELETE FROM search_media WHERE day=\(key).day;
                END;
                CREATE TRIGGER IF NOT EXISTS forget_draft_\(name) AFTER \(event) ON days BEGIN
                  DELETE FROM draft_info WHERE day=\(key).day;
                END;
                """)
        }
    }

    func daysWithPossibleMedia(changedOnly: Bool = false) throws -> [Day] {
        var days = [Day]()
        try query("""
            SELECT day FROM days WHERE visible=1 \(changedOnly ? "AND dirty=1" : "")
            AND NOT EXISTS (SELECT 1 FROM day_info WHERE day_info.day=days.day AND files='')
            AND NOT EXISTS (SELECT 1 FROM draft_info WHERE draft_info.day=days.day AND files='')
            ORDER BY day DESC
            """) { row in
            guard let key = sqlite3_column_text(row, 0), let day = Day(String(cString: key)) else {
                throw JournalFailure.invalid
            }
            days.append(day)
        }
        return days
    }

    #if DEBUG
    func journalMode() throws -> String {
        var mode = ""
        try query("PRAGMA journal_mode") { row in
            if let text = sqlite3_column_text(row, 0) { mode = String(cString: text) }
        }
        return mode
    }
    #endif

    deinit { close() }

    func close() {
        if !closed { sqlite3_close_v2(db) }
        lease = nil
        closed = true
        draftParts.removeAll()
        cloudHours = nil
    }

    func reserveDirectory() throws -> DirectoryLease {
        try checkAccess()
        guard let lease else { throw JournalFailure.busy }
        do { try lease.reserve() }
        catch {
            // An unsuccessful lock conversion need not retain the previous mode.
            finishMaintenance(lease)
            throw error
        }
        return lease
    }

    func finishMaintenance(_ held: DirectoryLease) {
        guard lease === held else { return }
        do { try held.share() }
        catch { close() }
    }

    // SQLCipher accepts a raw 256-bit key in x'…' form. Never interpolate
    // secret bytes into SQL, logs, error messages or a Swift String.
    private static func withRawKey(_ master: SymmetricKey, _ body: (UnsafePointer<CChar>, Int32) -> Int32) -> Int32 {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("diary.database.v1".utf8), outputByteCount: 32)
        let hex = Array("0123456789abcdef".utf8)
        var bytes = [UInt8](repeating: 39, count: 67)
        bytes[0] = 120
        key.withUnsafeBytes { raw in
            for i in raw.indices {
                bytes[2 + 2 * i] = hex[Int(raw[i] >> 4)]
                bytes[3 + 2 * i] = hex[Int(raw[i] & 15)]
            }
        }
        return bytes.withUnsafeMutableBytes { raw in
            defer { memset_s(raw.baseAddress, raw.count, 0, raw.count) }
            return body(raw.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(raw.count))
        }
    }

    func checkAccess() throws {
        guard !closed, access?.locked != true else { throw JournalFailure.storage("请先解锁此间集。") }
    }

    private var failure: JournalFailure {
        if writesReserved && sqlite3_errcode(db) == SQLITE_BUSY { return .busy }
        return .storage(String(cString: sqlite3_errmsg(db)))
    }

    func execute(_ statement: String) throws {
        try checkAccess()
        guard !writesReserved else { throw JournalFailure.busy }
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    @discardableResult
    func query(_ sql: String, key: String? = nil, data: Data? = nil, cipher: SymmetricKey? = nil, text: String? = nil,
               parameters: [String] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
        try checkAccess()
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure }
        defer { sqlite3_finalize(handle) }
        if writesReserved && sqlite3_stmt_readonly(handle) == 0 { throw JournalFailure.busy }
        for (index, value) in parameters.enumerated() {
            guard sqlite3_bind_text(handle, Int32(index + 1), value, Int32(value.utf8.count), transient) == SQLITE_OK else {
                throw failure
            }
        }
        if let key, sqlite3_bind_text(handle, 1, key, Int32(key.utf8.count), transient) != SQLITE_OK { throw failure }
        if let text, sqlite3_bind_text(handle, 2, text, Int32(text.utf8.count), transient) != SQLITE_OK { throw failure }
        if let cipher {
            let bound = Self.withRawKey(cipher) { sqlite3_bind_text(handle, 2, $0, $1, transient) }
            guard bound == SQLITE_OK else { throw failure }
        }
        if let data {
            let bound = data.withUnsafeBytes {
                sqlite3_bind_blob64(handle, 2, $0.baseAddress, UInt64($0.count), transient)
            }
            guard bound == SQLITE_OK else { throw failure }
        }
        var count = 0
        while true {
            switch sqlite3_step(handle) {
            case SQLITE_ROW: try row(handle); count += 1
            case SQLITE_DONE: return count
            case SQLITE_INTERRUPT where Task.isCancelled: throw CancellationError()
            default: throw failure
            }
        }
    }

    // Validate SQLite's structure on demand. JSON and referenced files need separate checks.
    func quickCheck() throws {
        try checkAccess()
        try Task.checkCancellation()
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let rows = try query("PRAGMA quick_check(1)") { row in
            guard let text = sqlite3_column_text(row, 0), String(cString: text) == "ok" else {
                throw JournalFailure.invalid
            }
        }
        guard rows == 1 else { throw JournalFailure.invalid }
        try checkAccess()
    }

    // Use SQLCipher's own logical export so a change of protection preserves
    // even tombstones, opaque JSON, sync cursors, triggers and search rows.
    func export(to file: URL, key: SymmetricKey?) throws {
        let target = key == nil ? "''" : "?"
        try query("ATTACH DATABASE ? AS converted KEY " + target, key: file.path, cipher: key)
        do {
            try query("SELECT sqlcipher_export('converted')")
            let checks = try query("PRAGMA converted.integrity_check") { row in
                guard let value = sqlite3_column_text(row, 0), String(cString: value) == "ok" else {
                    throw JournalFailure.invalid
                }
            }
            guard checks == 1, try query("PRAGMA converted.cipher_integrity_check") == 0 else {
                throw JournalFailure.invalid
            }
            try execute("DETACH DATABASE converted")
        } catch {
            sqlite3_exec(db, "DETACH DATABASE converted", nil, nil, nil)
            throw error
        }
    }

    func transaction<T>(ifCurrent expected: Version? = nil, _ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        let originalVersion = contentVersion
        do {
            // A second writer can commit between the last read and BEGIN IMMEDIATE.
            if let expected, try version != expected { throw JournalFailure.busy }
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            contentVersion = originalVersion
            draftParts.removeAll()
            cloudHours = nil
            throw error
        }
    }

    // Compare both counters on the original connection. Its own journal edits
    // advance contentVersion, while data_version reports other connections.
    struct Version: Equatable, Sendable {
        let connection: ObjectIdentifier
        var content: UInt64
        let external: Int64
    }

    var version: Version {
        get throws { try Version(connection: ObjectIdentifier(self), content: contentVersion, external: externalVersion) }
    }

    var externalVersion: Int64 {
        get throws {
            var version: Int64 = 0
            guard try query("PRAGMA data_version", row: { version = sqlite3_column_int64($0, 0) }) == 1
            else { throw JournalFailure.invalid }
            return version
        }
    }

    // BEGIN IMMEDIATE excludes other writers until the check and edit both finish.
    func editTransaction<T>(_ current: EditSession, _ body: () throws -> T) throws -> T {
        let (result, version) = try transaction {
            let external = try externalVersion
            if verifiedEdit?.id != current.id || verifiedEdit?.local != contentVersion ||
                verifiedEdit?.external != external {
                let stored = try entry(current.day) ?? JournalEntry(day: current.day)
                guard stored == current.entry else { throw EditConflict() }
            }
            return (try body(), external)
        }
        verifiedEdit = (current.id, contentVersion, version)
        return result
    }

    func bytes(_ statement: OpaquePointer, column: Int32 = 0) throws -> Data {
        guard let address = sqlite3_column_blob(statement, column) else { throw JournalFailure.invalid }
        return Data(bytes: address, count: Int(sqlite3_column_bytes(statement, column)))
    }

    func days(visibleOnly: Bool = true, changedOnly: Bool = false, unsealedOnly: Bool = false) throws -> [Day] {
        let predicate = (visibleOnly ? " AND visible=1" : "") + (changedOnly ? " AND dirty=1" : "") +
            (unsealedOnly ? " AND sealed=0" : "")
        var result: [Day] = []
        try query("SELECT day FROM days WHERE 1" + predicate + " ORDER BY day DESC") { statement in
            guard let text = sqlite3_column_text(statement, 0),
                  let day = Day(String(cString: text)) else { throw JournalFailure.invalid }
            result.append(day)
        }
        return result
    }

    func pendingSeals(before day: Day) throws -> [Day] {
        var dates = [Day]()
        try query("SELECT day FROM days WHERE visible=1 AND sealed=0 AND day<?", key: day.description) { handle in
            guard let text = sqlite3_column_text(handle, 0), let date = Day(String(cString: text)) else {
                throw JournalFailure.invalid
            }
            dates.append(date)
        }
        return dates
    }

    // During an upgrade only rows still awaiting indexing need their JSON read.
    func loadCloudHours() throws -> [Day: Int] {
        try checkAccess()
        if let cloudHours { return cloudHours }
        var hours = [Day: Int]()
        try query("SELECT day,hour FROM day_info WHERE hour IS NOT NULL UNION ALL " +
                  "SELECT day,hour FROM draft_info WHERE hour IS NOT NULL") { handle in
            try Task.checkCancellation()
            guard let key = sqlite3_column_text(handle, 0), let day = Day(String(cString: key)) else {
                throw JournalFailure.invalid
            }
            hours[day] = Int(sqlite3_column_int(handle, 1))
        }
        try query("SELECT entry FROM days WHERE " + missingReferences) { handle in
            try Task.checkCancellation()
            let entry = try decoder.decode(JournalEntry.self, from: bytes(handle))
            hours[entry.day] = entry.cloudHour
        }
        cloudHours = hours
        return hours
    }

    func entry(_ day: Day) throws -> JournalEntry? {
        // Release the SQLite cursor before decoding a long day. A simultaneous
        // backup must not hold a read lock for the duration of JSON decoding.
        var data: Data?
        try query("SELECT entry FROM days WHERE day=?", key: day.description) { data = try bytes($0) }
        guard let data else { return nil }
        let entry = try decoder.decode(JournalEntry.self, from: data)
        guard entry.day == day else { throw JournalFailure.invalid }
        return entry
    }

    func put(_ entry: JournalEntry, dirty: Bool = true, draft: Bool = false,
             originals: [AttachmentProof] = []) throws {
        // Moves, restores, sync and automatic seals already own a transaction.
        try checkAccess()
        func save() throws {
            for proof in originals { try rememberOriginal(proof) }
            try write(entry, dirty: dirty, draft: draft)
        }
        if sqlite3_get_autocommit(db) != 0 { try transaction(save) }
        else { try save() }
    }

    // Only the live, multi-passage draft keeps encoded fragments. Codable
    // owns every value and the envelope. The only join is an array of its
    // complete JSON objects, never text from a diary or a filename.
    private func encode(_ entry: JournalEntry, draft: Bool) throws -> Data {
        #if DEBUG
        reusedPassages = 0
        #endif
        guard draft, entry.passages.count > 1, entry.late.isEmpty, entry.sealedAt == nil else {
            draftParts.removeAll()
            return try encoder.encode(entry)
        }
        var shell = entry
        shell.passages = []
        let header = try encoder.encode(shell)
        guard let range = header.range(of: Data(#""passages":[]"#.utf8)) else {
            draftParts.removeAll()
            return try encoder.encode(entry)
        }
        let closing = range.upperBound - 1
        var result = Data(header[..<closing])
        var next = [UUID: (Passage, Data)]()
        var budget = 512 * 1024
        for (i, part) in entry.passages.enumerated() {
            if i > 0 { result.append(0x2C) }
            let bytes: Data
            if let cached = draftParts[part.id], cached.part == part {
                #if DEBUG
                reusedPassages += 1
                #endif
                bytes = cached.json
            } else {
                bytes = try encoder.encode(part)
            }
            result.append(bytes)
            if bytes.count <= budget {
                next[part.id] = (part, bytes)
                budget -= bytes.count
            }
        }
        result.append(header[closing...])
        draftParts = next
        return result
    }

    private func write(_ entry: JournalEntry, dirty: Bool, draft: Bool) throws {
        let visible = entry.isEmpty ? 0 : 1
        let sql = """
            INSERT INTO days VALUES(?,?,\(visible),\(dirty ? 1 : 0),\(entry.sealedAt == nil ? 0 : 1))
            ON CONFLICT(day) DO UPDATE SET entry=excluded.entry, visible=excluded.visible,
              dirty=excluded.dirty, sealed=excluded.sealed
            """
        try query(sql, key: entry.day.description, data: encode(entry, draft: draft))
        contentVersion &+= 1
        if entry.isEmpty { try forgetSkyDay(entry.day) }
        else {
            if draft { try indexReferences(entry, draft: true) }
            else { try index(entry) }
        }
        if cloudHours != nil {
            let hour = entry.cloudHour
            if cloudHours?[entry.day] != hour { cloudHours?[entry.day] = hour }
        }
    }

    func metadata<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        var value: T?
        try query("SELECT value FROM meta WHERE key=?", key: key) { handle in
            value = try decoder.decode(T.self, from: bytes(handle))
        }
        return value
    }

    func setMetadata(_ key: String, _ value: some Encodable) throws {
        try query("INSERT OR REPLACE INTO meta VALUES(?,?)", key: key, data: encoder.encode(value))
    }

    func needsUpload(_ day: Day) throws -> Bool {
        try query("SELECT 1 FROM days WHERE day=? AND dirty=1", key: day.description) > 0
    }

    func acknowledge(_ entry: JournalEntry) throws {
        guard try self.entry(entry.day) == entry else { return }
        try query("UPDATE days SET dirty=0 WHERE day=? AND dirty=1", key: entry.day.description)
    }

    func markAllChanged() throws {
        try execute("UPDATE days SET dirty=1")
    }

    func clearClosing() throws {
        try execute("DELETE FROM meta WHERE key='closing'")
    }
}

// Rebuildable reading aids live in the same protected database as their source.
// Only days.entry is authoritative for editing, backup, export and synchronisation.
extension JournalDatabase {
    private var missing: String {
        "visible=1 AND NOT EXISTS (SELECT 1 FROM day_info WHERE day_info.day=days.day)"
    }

    // A media mask also certifies that location fields are indexed. The legacy
    // marker stays available for attachment cleanup while the new rows are built.
    private var missingSearch: String {
        "visible=1 AND NOT EXISTS (SELECT 1 FROM search_media WHERE search_media.day=days.day)"
    }

    private var missingReferences: String {
        missing + " AND NOT EXISTS (SELECT 1 FROM draft_info WHERE draft_info.day=days.day)"
    }

    func finishIndex(_ entry: JournalEntry) throws {
        draftParts.removeAll()
        guard !entry.isEmpty, try query("SELECT 1 FROM days WHERE day=? AND " + missingSearch,
                                        key: entry.day.description) == 1 else { return }
        if sqlite3_get_autocommit(db) != 0 {
            try transaction {
                guard try self.entry(entry.day) == entry else { throw EditConflict() }
                try index(entry, upgrading: true)
            }
        } else {
            try index(entry, upgrading: true)
        }
    }

    // 0 needs Unicode comparison, 1 is literal, 2 includes decorated keys.
    // Foundation matches "12" in "1️⃣2", while SQLite's instr cannot.
    private func spelling(_ text: String) throws -> Int {
        var emoji = false, key = false, decorated = false
        for (index, scalar) in text.unicodeScalars.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            switch scalar.value {
            case 0x23, 0x2A, 0x30...0x39:
                emoji = false
                key = true
                continue
            case 0xFE0E, 0xFE0F:
                guard emoji || key else { return 0 }
                if key { decorated = true }
                continue
            case 0x20E3:
                guard key else { return 0 }
                decorated = true
                emoji = false
            case 0x200D:
                guard emoji else { return 0 }
            case 1...127, 0x3400...0x9FFF:
                emoji = false
            default:
                emoji = scalar.properties.isEmoji
                guard emoji || JournalQuery.symbol(scalar) else { return 0 }
            }
            key = false
        }
        return decorated ? 2 : 1
    }

    // Older installations wrote 0 for many common symbols. Only reclassify
    // those rows. Save the cursor with the updates, never rewrite the diary.
    func upgradeSpelling() throws -> Bool {
        let key = "search.spelling.2"
        var cursor = try metadata(key, as: Int64.self) ?? 0
        guard cursor >= 0 else { return false }
        return try transaction {
            var changes = [(Int64, Int)]()
            var rows = 0, budget = 2 << 20
            enum Batch: Error { case full }
            do {
                try query("SELECT rowid,simple,body FROM search_text WHERE rowid>\(cursor) ORDER BY rowid LIMIT 64") { row in
                    try Task.checkCancellation()
                    let id = sqlite3_column_int64(row, 0)
                    if sqlite3_column_int(row, 1) == 0 {
                        let length = Int(sqlite3_column_bytes(row, 2))
                        guard rows == 0 || length <= budget else { throw Batch.full }
                        guard let text = sqlite3_column_text(row, 2) else { throw JournalFailure.invalid }
                        let bytes = UnsafeBufferPointer(start: text, count: length)
                        let flag = try spelling(String(decoding: bytes, as: UTF8.self))
                        if flag > 0 { changes.append((id, flag)) }
                        budget -= length
                    }
                    rows += 1
                    cursor = id
                }
                if rows < 64 { cursor = -1 }
            } catch Batch.full {}
            for (id, flag) in changes {
                try query("UPDATE search_text SET simple=\(flag) WHERE rowid=\(id) AND simple=0")
            }
            try setMetadata(key, cursor)
            return cursor >= 0
        }
    }

    private func index(_ entry: JournalEntry, upgrading: Bool = false) throws {
        let key = entry.day.description
        if upgrading {
            try query("DELETE FROM search_text WHERE day=?", key: key)
            try query("DELETE FROM day_info WHERE day=?", key: key)
        }
        for (part, passage) in (entry.passages + entry.late).enumerated() {
            let late = part >= entry.passages.count
            // Keep field boundaries. Neither pasting nor fuzzy matching can turn
            // the end of a caption and the start of a city into a phrase.
            for (field, text) in passage.searchFields.enumerated() where !text.isEmpty {
                let ordinal = part * 3 + field
                try query("INSERT INTO search_text VALUES(?,\(ordinal),\(late ? 1 : 0),\(try spelling(text)),CAST(? AS TEXT))",
                          key: key, data: Data(text.utf8))
            }
        }
        let ordinary = MediaFilter.kinds(entry.passages)
        let additional = MediaFilter.kinds(entry.late)
        for kind in [MediaFilter.photo, .drawing] where (ordinary | additional) & kind.rawValue != 0 {
            if let caption = kind.firstCaption(in: entry) {
                try query("INSERT INTO search_caption VALUES(?,\(kind.rawValue),?,\(caption.late ? 1 : 0))",
                          key: key, text: caption.text)
            }
        }
        try query("INSERT INTO search_media VALUES(?,\(ordinary),\(additional))", key: key)
        // Older clients treat day_info as the search completion marker. Drafts
        // must keep it absent so they can rebuild the index after an interruption.
        try indexReferences(entry, draft: false)
    }

    private func indexReferences(_ entry: JournalEntry, draft: Bool) throws {
        let key = entry.day.description
        let table = draft ? "draft_info" : "day_info"
        // fileName is a generated UUID + alphanumeric extension, never a user path.
        let files = entry.media.map(\.fileName).joined(separator: "\n")
        let hour = entry.cloudHour.map(String.init) ?? "NULL"
        try query("INSERT INTO \(table) VALUES(?,\(hour),COALESCE(CAST(? AS TEXT),''))",
                  key: key, data: Data(files.utf8))
    }

    // A batch never spans an actor suspension. If interrupted, both the entry
    // and its dirty / sealed flags stay intact and the next visit can resume.
    func indexBatch() throws -> Bool {
        let limit = 64
        guard try query("SELECT 1 FROM days WHERE " + missingSearch + " LIMIT 1") > 0 else { return false }
        return try transaction {
            var entries = [JournalEntry]()
            var bytesLeft = 2 * 1024 * 1024
            enum Batch: Error { case full }
            var more = false
            do {
                try query("SELECT entry,day FROM days WHERE " + missingSearch + " ORDER BY day DESC LIMIT \(limit)") { row in
                    try Task.checkCancellation()
                    let length = Int(sqlite3_column_bytes(row, 0))
                    guard entries.isEmpty || length <= bytesLeft else { throw Batch.full }
                    let entry = try decoder.decode(JournalEntry.self, from: bytes(row))
                    guard let key = sqlite3_column_text(row, 1), entry.day.description == String(cString: key),
                          !entry.isEmpty else { throw JournalFailure.invalid }
                    entries.append(entry)
                    bytesLeft -= length
                }
            } catch Batch.full { more = true }
            for entry in entries {
                try Task.checkCancellation()
                try index(entry, upgrading: true)
            }
            return more || entries.count == limit
        }
    }

    // Cleanup defers on an incomplete index. An explicit repair can read
    // only the missing rows, without starting or modifying the indexer.
    func mediaReferences(readUnindexed: Bool = false) throws -> Set<String>? {
        var files = Set<String>()
        if readUnindexed {
            try query("SELECT entry FROM days WHERE " + missingReferences) { row in
                try Task.checkCancellation()
                let entry = try self.decoder.decode(JournalEntry.self, from: self.bytes(row))
                try entry.validate()
                files.formUnion(entry.media.map(\.fileName))
            }
        } else if try query("SELECT 1 FROM days WHERE " + missingReferences + " LIMIT 1") > 0 { return nil }
        try query("SELECT files FROM day_info WHERE files<>'' UNION ALL SELECT files FROM draft_info WHERE files<>''") { row in
            try Task.checkCancellation()
            guard let text = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            files.formUnion(String(cString: text).split(separator: "\n").map(String.init))
        }
        return files
    }

    // Seek by the indexed date, not by the number of matches. A search with
    // no hits must also release the database between batches. Never split a
    // day: its last field can still veto an otherwise exact result.
    func searchWindow(_ dates: ClosedRange<Day>?, before: Day?, count: Int) throws
        -> (dates: ClosedRange<Day>, more: Bool)? {
        var keys = [String]()
        var bounds = ""
        if let dates {
            bounds += " AND day BETWEEN ? AND ?"
            keys = [dates.lowerBound.description, dates.upperBound.description]
        }
        if let before {
            bounds += " AND day<?"
            keys.append(before.description)
        }
        var window: (ClosedRange<Day>, Bool)?
        try query("""
            SELECT min(day),max(day),count(*) FROM (
                SELECT day FROM days WHERE visible=1\(bounds) ORDER BY day DESC LIMIT \(count)
            )
            """, parameters: keys) { row in
            let size = sqlite3_column_int(row, 2)
            guard size > 0 else { return }
            guard let a = sqlite3_column_text(row, 0), let b = sqlite3_column_text(row, 1),
                  let start = Day(String(cString: a)), let end = Day(String(cString: b)), start <= end
            else { throw JournalFailure.invalid }
            window = (start...end, size == count)
        }
        return window
    }

    struct SearchHits {
        var exact = [Match](), nearby = [Match]()
        var all: [Match] { nearby.isEmpty ? exact : exact + nearby }
    }

    func matches(_ input: String, media: MediaFilter = .all, dates: ClosedRange<Day>? = nil,
                 limit: Int? = nil) throws -> [Match] {
        var hits = SearchHits()
        try collect(JournalQuery(input), media: media, dates: dates, limit: limit, into: &hits)
        if let limit { return Array(hits.all.prefix(max(0, limit))) }
        return hits.all
    }

    func collect(_ search: JournalQuery, media: MediaFilter, dates: ClosedRange<Day>?,
                 limit: Int?, into hits: inout SearchHits, preview: (([Match]) -> Void)? = nil) throws {
        try Task.checkCancellation()
        guard !search.empty || media != .all || dates != nil, limit.map({ $0 > 0 }) ?? true else { return }
        let statement = search.statement(media: media, dates: dates, missing: missingSearch)
        let single = search.included.count == 1 && search.excluded.isEmpty
        // Cancel scans that have not yet found even one matching row.
        try checkAccess()
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        var active: SearchDay?
        var completed: String?
        enum Stop: Error { case full }

        func finish() throws {
            guard let day = active else { return }
            active = nil
            completed = day.key
            guard let match = try day.result() else { return }
            if day.exact {
                hits.exact.append(match)
                if hits.exact.count == limit {
                    guard let preview else { throw Stop.full }
                    preview(hits.exact)
                }
            } else if preview != nil || hits.nearby.count < (limit ?? Int.max) {
                hits.nearby.append(match)
            }
        }

        do {
            try query(statement.sql, parameters: statement.values) { row in
                try Task.checkCancellation()
                try checkAccess()
                guard let raw = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
                let key = String(cString: raw)
                guard key != completed else { return }
                if active?.key != key { try finish() }

                if let blob = sqlite3_column_blob(row, 4) {
                    // Drafts and old indexes have no reliable masks or search fields.
                    let bytes = Data(bytes: blob, count: Int(sqlite3_column_bytes(row, 4)))
                    let entry = try decoder.decode(JournalEntry.self, from: bytes)
                    guard key == entry.day.description else { throw JournalFailure.invalid }
                    let ordinary = MediaFilter.kinds(entry.passages), additional = MediaFilter.kinds(entry.late)
                    guard media == .all || (ordinary | additional) & media.rawValue != 0 else { return }
                    active = SearchDay(key: key, query: search, media: media, ordinary: ordinary, additional: additional,
                                       caption: statement.captions ? media.firstCaption(in: entry) : nil)
                    if !search.empty || media == .all {
                        parts: for (part, passage) in (entry.passages + entry.late).enumerated() {
                            try Task.checkCancellation()
                            for (i, field) in passage.searchFields.enumerated() where !field.isEmpty {
                                try active?.consider(field, part: part * 3 + i, late: part >= entry.passages.count, simple: false)
                                if active?.finished == true { break parts }
                            }
                        }
                    }
                    try finish()
                    return
                }
                let flag = sqlite3_column_int(row, 3)
                let simple = flag > 0
                let body = sqlite3_column_text(row, 2)
                let size = Int(sqlite3_column_bytes(row, 2))
                if let body, simple, single, try !search.included[0].possibleMatch(body, size) { return }
                if active == nil {
                    var caption: (String, Bool)?
                    if statement.captions, let text = sqlite3_column_text(row, 8) {
                        let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(row, 8)))
                        caption = (String(decoding: bytes, as: UTF8.self), sqlite3_column_int(row, 9) != 0)
                    }
                    active = SearchDay(key: key, query: search, media: media,
                                       ordinary: Int(sqlite3_column_int(row, 6)), additional: Int(sqlite3_column_int(row, 7)),
                                       caption: caption)
                }
                if let body {
                    let bytes = UnsafeBufferPointer(start: body, count: size)
                    let late = sqlite3_column_int(row, 1) != 0
                    if search.empty || flag < 0 {
                        try active?.preview(bytes, late: late)
                    } else {
                        try active?.consider(String(decoding: bytes, as: UTF8.self), part: Int(sqlite3_column_int(row, 5)),
                                             late: late, simple: simple, bytes: single ? nil : bytes)
                    }
                }
                // With an exclusion the last field can still veto the day.
                if active?.finished == true { try finish() }
            }
            try Task.checkCancellation()
            try finish()
        } catch Stop.full { return }
    }
}


private extension Passage {
    var searchFields: [String] { [plainText, city ?? "", place ?? ""] }
}
