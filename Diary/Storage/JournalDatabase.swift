import Foundation
import CryptoKit
import SQLCipher

/// Owned exclusively by JournalStore. Each write updates one civil day, never the full diary.
final class JournalDatabase {
    private let db: OpaquePointer
    private(set) var closed = false
    var access: VaultSession?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private(set) var cloudHours: [Day: Int]?

    init(folder: URL, key: SymmetricKey? = nil) throws {
        let file = folder.appendingPathComponent("Journal.sqlite")
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        let existing = FileManager.default.fileExists(atPath: file.path)
        if existing, try FileFrames.regularSize(file) == 0 { throw JournalFailure.invalid }
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw JournalFailure.storage("无法打开本机日记库。")
        }
        db = connection
        if let key {
            let result = Self.withRawKey(key) { sqlite3_key(db, $0, $1) }
            guard result == SQLITE_OK, try query("PRAGMA cipher_version") == 1 else { throw JournalFailure.invalid }
        }
        // Force authentication before changing the schema or creating an index.
        if existing, try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='days'") != 1 {
            throw JournalFailure.invalid
        }
        // Bound decrypted pages to 16 MiB, allocated on demand. This holds
        // the ten-year search table without decrypting it for each keystroke.
        if key != nil { try execute("PRAGMA cache_size=-16384") }
        encoder.outputFormatting = .sortedKeys
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path)
        try execute("""
            PRAGMA secure_delete=ON;
            PRAGMA temp_store=MEMORY;
            CREATE TABLE IF NOT EXISTS days(
              day TEXT PRIMARY KEY, entry BLOB NOT NULL, visible INTEGER NOT NULL, dirty INTEGER NOT NULL, sealed INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS unsealed ON days(day) WHERE visible=1 AND sealed=0;
            CREATE INDEX IF NOT EXISTS visible_dates ON days(day) WHERE visible=1;
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS day_info(
              day TEXT PRIMARY KEY, hour INTEGER, files TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS search_text(
              day TEXT NOT NULL, part INTEGER NOT NULL, late INTEGER NOT NULL, simple INTEGER NOT NULL, body TEXT NOT NULL,
              PRIMARY KEY(day DESC,part)
            );
            """)
        // Older versions write INSERT OR REPLACE with exactly five values.
        // Keep that format, and invalidate derived data even when an older app writes.
        for (name, event, key) in [("insert", "INSERT", "NEW"), ("edit", "UPDATE OF entry,visible", "OLD"),
                                   ("remove", "DELETE", "OLD")] {
            try execute("""
                CREATE TRIGGER IF NOT EXISTS forget_\(name) AFTER \(event) ON days BEGIN
                  DELETE FROM day_info WHERE day=\(key).day;
                  DELETE FROM search_text WHERE day=\(key).day;
                END;
                """)
        }
    }

    deinit { close() }

    func close() {
        if !closed { sqlite3_close_v2(db) }
        closed = true
        cloudHours = nil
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

    private func checkAccess() throws {
        guard !closed, access?.locked != true else { throw JournalFailure.storage("请先解锁此间集。") }
    }

    private var failure: JournalFailure {
        .storage(String(cString: sqlite3_errmsg(db)))
    }

    private func execute(_ statement: String) throws {
        try checkAccess()
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    @discardableResult
    private func query(_ sql: String, key: String? = nil, data: Data? = nil, cipher: SymmetricKey? = nil,
                       row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
        try checkAccess()
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure }
        defer { sqlite3_finalize(handle) }
        if let key, sqlite3_bind_text(handle, 1, key, Int32(key.utf8.count), transient) != SQLITE_OK { throw failure }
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
            default: throw failure
            }
        }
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

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            cloudHours = nil
            throw error
        }
    }

    private func bytes(_ statement: OpaquePointer) throws -> Data {
        guard let address = sqlite3_column_blob(statement, 0) else { throw JournalFailure.invalid }
        return Data(bytes: address, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    func days(visibleOnly: Bool = true, changedOnly: Bool = false) throws -> [Day] {
        let predicate = (visibleOnly ? " AND visible=1" : "") + (changedOnly ? " AND dirty=1" : "")
        var result: [Day] = []
        try query("SELECT day FROM days WHERE 1" + predicate + " ORDER BY day DESC") { statement in
            guard let text = sqlite3_column_text(statement, 0),
                  let day = Day(String(cString: text)) else { throw JournalFailure.invalid }
            result.append(day)
        }
        return result
    }

    func pendingSeals(before day: Day) throws -> [JournalEntry] {
        var entries = [JournalEntry]()
        try query("SELECT entry FROM days WHERE visible=1 AND sealed=0 AND day<?", key: day.description) { handle in
            entries.append(try decoder.decode(JournalEntry.self, from: bytes(handle)))
        }
        return entries
    }

    // During an upgrade only rows still awaiting indexing need their JSON read.
    func loadCloudHours() throws -> [Day: Int] {
        try checkAccess()
        if let cloudHours { return cloudHours }
        var hours = [Day: Int]()
        try query("SELECT day,hour FROM day_info WHERE hour IS NOT NULL") { handle in
            try Task.checkCancellation()
            guard let key = sqlite3_column_text(handle, 0), let day = Day(String(cString: key)) else {
                throw JournalFailure.invalid
            }
            hours[day] = Int(sqlite3_column_int(handle, 1))
        }
        try query("SELECT entry FROM days WHERE " + missing) { handle in
            try Task.checkCancellation()
            let entry = try decoder.decode(JournalEntry.self, from: bytes(handle))
            hours[entry.day] = entry.cloudHour
        }
        cloudHours = hours
        return hours
    }

    func entry(_ day: Day) throws -> JournalEntry? {
        var result: JournalEntry?
        try query("SELECT entry FROM days WHERE day=?", key: day.description) { handle in
            let entry = try decoder.decode(JournalEntry.self, from: bytes(handle))
            guard entry.day == day else { throw JournalFailure.invalid }
            result = entry
        }
        return result
    }

    func put(_ entry: JournalEntry, dirty: Bool = true) throws {
        // Moves, restores, sync and automatic seals already own a transaction.
        try checkAccess()
        if sqlite3_get_autocommit(db) != 0 {
            try transaction { try write(entry, dirty: dirty) }
        } else {
            try write(entry, dirty: dirty)
        }
    }

    private func write(_ entry: JournalEntry, dirty: Bool) throws {
        let visible = entry.isEmpty ? 0 : 1
        let sql = "INSERT OR REPLACE INTO days VALUES(?,?,\(visible),\(dirty ? 1 : 0),\(entry.sealedAt == nil ? 0 : 1))"
        try query(sql, key: entry.day.description, data: encoder.encode(entry))
        if !entry.isEmpty { try index(entry) }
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

    // In plain Chinese and ASCII, literal prefiltering cannot lose a match.
    // A variation selector belongs to the preceding emoji. On other characters
    // it may participate in Foundation's diacritic-insensitive comparison.
    private func isSimple(_ text: String) -> Bool {
        var emoji = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 1...127, 0x2010...0x2027, 0x3000...0x301F, 0x3400...0x9FFF, 0xFF01...0xFF65:
                emoji = false
            case 0x200D, 0xFE0E, 0xFE0F:
                if !emoji { return false }
            default:
                guard scalar.properties.isEmoji else { return false }
                emoji = true
            }
        }
        return true
    }

    private func index(_ entry: JournalEntry) throws {
        let key = entry.day.description
        for (part, passage) in (entry.passages + entry.late).enumerated() {
            let text = passage.plainText
            guard !text.isEmpty else { continue }
            let late = part >= entry.passages.count
            let simple = isSimple(text)
            try query("INSERT INTO search_text VALUES(?,\(part),\(late ? 1 : 0),\(simple ? 1 : 0),CAST(? AS TEXT))",
                      key: key, data: Data(text.utf8))
        }
        // Insert this marker last, including for days with only audio or pictures.
        // fileName is a generated UUID + alphanumeric extension, never a user path.
        let files = entry.media.map(\.fileName).joined(separator: "\n")
        let hour = entry.cloudHour.map(String.init) ?? "NULL"
        try query("INSERT INTO day_info VALUES(?,\(hour),COALESCE(CAST(? AS TEXT),''))",
                  key: key, data: Data(files.utf8))
    }

    // A batch never spans an actor suspension. If interrupted, both the entry
    // and its dirty / sealed flags stay intact and the next visit can resume.
    func indexBatch() throws -> Bool {
        let limit = 64
        guard try query("SELECT 1 FROM days WHERE " + missing + " LIMIT 1") > 0 else { return false }
        return try transaction {
            var entries = [JournalEntry]()
            try query("SELECT entry,day FROM days WHERE " + missing + " ORDER BY day DESC LIMIT \(limit)") { row in
                try Task.checkCancellation()
                let entry = try decoder.decode(JournalEntry.self, from: bytes(row))
                guard let key = sqlite3_column_text(row, 1), entry.day.description == String(cString: key),
                      !entry.isEmpty else { throw JournalFailure.invalid }
                entries.append(entry)
            }
            for entry in entries {
                try Task.checkCancellation()
                try index(entry)
            }
            return entries.count == limit
        }
    }

    // Incomplete reference lists must never authorize removal of a file.
    func mediaReferences() throws -> Set<String>? {
        guard try query("SELECT 1 FROM days WHERE " + missing + " LIMIT 1") == 0 else { return nil }
        var files = Set<String>()
        try query("SELECT files FROM day_info WHERE files<>''") { row in
            guard let text = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
            files.formUnion(String(cString: text).split(separator: "\n").map(String.init))
        }
        return files
    }

    func matches(_ word: String, indexed: Bool) throws -> [Match] {
        let letters = word.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
        let han = letters.allSatisfy(\.properties.isIdeographic) ? Array(letters) : []
        let literalHan = !han.isEmpty && word.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) }
        let predicate: String
        if literalHan {
            // A near match must still contain both ends of the query.
            predicate = han.count == 1 || han.first == han.last
                ? " WHERE simple=0 OR instr(body,substr(?1,1,1))"
                : " WHERE simple=0 OR (instr(body,substr(?1,1,1)) AND instr(body,substr(?1,-1,1)))"
        } else if word.utf8.allSatisfy({ $0 > 0 && $0 < 128 }) {
            predicate = " WHERE simple=0 OR instr(lower(body),lower(?))"
        } else {
            predicate = ""
        }
        var exact = [Match](), nearby = [Match]()
        var pending: Match?
        var lastExact: String?
        func consider(_ text: String, key: String, late: Bool, simple: Bool) throws {
            if let hit = pending, hit.id.description != key {
                nearby.append(hit)
                pending = nil
            }
            let literal = literalHan && simple
            let range = text.range(of: word, options: literal ? .literal : [.caseInsensitive, .diacriticInsensitive])
            let start = range?.lowerBound ?? (pending == nil ? nearbyStart(han, in: text, literal: literal) : nil)
            guard let start else { return }
            guard let day = Day(key) else { throw JournalFailure.invalid }
            let snippet = String(text[..<start].suffix(8) + text[start...].prefix(58))
                .replacingOccurrences(of: "\n", with: " ")
            let result = Match(id: day, excerpt: snippet, late: late)
            // A later passage on this day may still contain the exact phrase.
            if range != nil {
                exact.append(result)
                pending = nil
                lastExact = key
            } else {
                pending = result
            }
        }
        if indexed {
            let sql = "SELECT day,late,body,simple FROM search_text" + predicate + " ORDER BY day DESC,part"
            try query(sql, key: predicate.isEmpty ? nil : word) { row in
                try Task.checkCancellation()
                guard let raw = sqlite3_column_text(row, 0) else { throw JournalFailure.invalid }
                let key = String(cString: raw)
                guard key != lastExact else { return }
                guard let body = sqlite3_column_text(row, 2) else { throw JournalFailure.invalid }
                let size = Int(sqlite3_column_bytes(row, 2))
                let text = String(decoding: UnsafeBufferPointer(start: body, count: size), as: UTF8.self)
                try consider(text, key: key, late: sqlite3_column_int(row, 1) != 0, simple: sqlite3_column_int(row, 3) != 0)
            }
        } else {
            try query("SELECT entry,day FROM days WHERE visible=1 ORDER BY day DESC") { row in
                try Task.checkCancellation()
                let entry = try decoder.decode(JournalEntry.self, from: bytes(row))
                let key = entry.day.description
                guard let raw = sqlite3_column_text(row, 1), key == String(cString: raw) else { throw JournalFailure.invalid }
                for (part, passage) in (entry.passages + entry.late).enumerated() {
                    if key == lastExact { break }
                    let text = passage.plainText
                    try consider(text, key: key, late: part >= entry.passages.count, simple: isSimple(text))
                }
            }
        }
        if let pending { nearby.append(pending) }
        return exact + nearby
    }

    private func nearbyStart(_ word: [Unicode.Scalar], in text: String, literal: Bool) -> String.Index? {
        guard word.count >= 2 else { return nil }
        // Compare compatibility ideographs by canonical equivalence, keeping
        // original string indices for the excerpt even with variation selectors.
        func same(_ c: Unicode.Scalar, _ i: Int) -> Bool {
            c == word[i] || (!literal && Character(c) == Character(word[i]))
        }
        let chars = text.unicodeScalars
        var cursor = chars.startIndex
        while let start = chars[cursor...].firstIndex(where: { same($0, 0) }) {
            cursor = chars.index(after: start)
            var next = 1, skipped = 0
            for c in chars[cursor...] {
                if !literal, c.properties.generalCategory == .nonspacingMark { continue }
                if same(c, next) {
                    next += 1
                    if next == word.count { return start }
                } else {
                    guard skipped < 3, c.properties.isIdeographic else { break }
                    skipped += 1
                }
            }
        }
        return nil
    }
}
