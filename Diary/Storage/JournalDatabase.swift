import Foundation
import SQLite3

/// Owned exclusively by JournalStore. Each write updates one civil day, never the full diary.
final class JournalDatabase {
    private let db: OpaquePointer
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private(set) var cloudHours: [Day: Int]?

    init(folder: URL) throws {
        let file = folder.appendingPathComponent("Journal.sqlite")
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw JournalFailure.storage("无法打开本机日记库。")
        }
        db = connection
        encoder.outputFormatting = .sortedKeys
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path)
        try execute("""
            PRAGMA secure_delete=ON;
            PRAGMA temp_store=MEMORY;
            CREATE TABLE IF NOT EXISTS days(
              day TEXT PRIMARY KEY, entry BLOB NOT NULL, visible INTEGER NOT NULL, dirty INTEGER NOT NULL, sealed INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS unsealed ON days(day) WHERE visible=1 AND sealed=0;
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value BLOB NOT NULL);
            """)
    }

    deinit { sqlite3_close(db) }

    private var failure: JournalFailure {
        .storage(String(cString: sqlite3_errmsg(db)))
    }

    private func execute(_ statement: String) throws {
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    @discardableResult
    private func query(_ sql: String, key: String? = nil, data: Data? = nil,
                       row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure }
        defer { sqlite3_finalize(handle) }
        if let key, sqlite3_bind_text(handle, 1, key, -1, transient) != SQLITE_OK { throw failure }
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

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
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

    // Only the twilight theme requests this scan. Keep hours, never journal bodies.
    func loadCloudHours() throws -> [Day: Int] {
        if let cloudHours { return cloudHours }
        var hours = [Day: Int]()
        try query("SELECT entry FROM days WHERE visible=1") { handle in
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
        let visible = entry.isEmpty ? 0 : 1
        let sql = "INSERT OR REPLACE INTO days VALUES(?,?,\(visible),\(dirty ? 1 : 0),\(entry.sealedAt == nil ? 0 : 1))"
        try query(sql, key: entry.day.description, data: encoder.encode(entry))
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
