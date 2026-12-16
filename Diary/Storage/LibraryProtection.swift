import CryptoKit
import Foundation

/// Only the directory named Notebook is live. One same-volume swap changes
/// both the database and its attachments, even if the process exits mid-copy.
enum LibraryProtection {
    enum Failure: LocalizedError {
        case unavailable, committed
        var errorDescription: String? {
            switch self {
            case .unavailable: "转换未完成，原件已保留。请确认有空间另存一份日记和附件，再重试。"
            case .committed: "日记库已切换，请重新解锁以完成检查。"
            }
        }
    }

    static func workArea(_ folder: URL) -> URL {
        folder.deletingLastPathComponent().appending(path: ".\(folder.lastPathComponent).changing-lock",
                                                     directoryHint: .isDirectory)
    }

    private static func exchange(_ folder: URL, _ stage: URL) throws {
        guard renamex_np(folder.path, stage.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.unavailable }
    }

    static func rollbackDisable(_ folder: URL) throws {
        let area = workArea(folder)
        try exchange(folder, area.appending(path: "Disabling"))
        try FileManager.default.removeItem(at: area)
    }

    static func open(_ folder: URL, access: VaultSession) throws -> JournalDatabase {
        let key = try access.read()
        let fm = FileManager.default
        let area = workArea(folder)
        let file = folder.appending(path: "Journal.sqlite")
        let pending = fm.fileExists(atPath: area.path)
        let exists = fm.fileExists(atPath: file.path)
        let attachments = folder.appending(path: "Media")
        guard exists || (!pending && !fm.fileExists(atPath: attachments.path)) else { throw Failure.unavailable }
        if exists {
            let input = try FileHandle(forReadingFrom: file)
            let header = try input.read(upToCount: 16)
            try input.close()
            guard header?.count == 16 else { throw JournalFailure.invalid }
            let plain = header == Data("SQLite format 3\0".utf8)
            if plain, let key {
                let previous = area.appending(path: "Disabling")
                if pending, fm.fileExists(atPath: previous.appending(path: "Journal.sqlite").path) {
                    // Killed between the swap and deletion of the Keychain item.
                    try JournalDatabase(folder: previous, key: key).close()
                    try rollbackDisable(folder)
                } else {
                    // The first open with an existing app lock, or an interrupted enable.
                    let source = try JournalDatabase(folder: folder)
                    let media = MediaVault(directory: attachments)
                    return try convert(folder, source: source, media: media, to: key)
                }
            } else if !plain && key == nil {
                throw JournalFailure.storage("本机缺少此日记库的解锁凭据。原件已保留，请在原设备上导出 .diary 备份。")
            }
        }
        let database = try JournalDatabase(folder: folder, key: key)
        // Only discard the other generation after the live one authenticates.
        if pending, fm.fileExists(atPath: area.path) { try fm.removeItem(at: area) }
        return database
    }

    static func convert(_ folder: URL, source: JournalDatabase, media: MediaVault,
                        to key: SymmetricKey?, holdingOriginal: Bool = false) throws -> JournalDatabase {
        let fm = FileManager.default
        var area = workArea(folder)
        let stage = area.appending(path: key == nil ? "Disabling" : "Enabling", directoryHint: .isDirectory)
        let file = stage.appending(path: "Journal.sqlite")
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        do {
            let known = ["Journal.sqlite", "Journal.sqlite-journal", "Journal.sqlite-wal", "Journal.sqlite-shm",
                         "Media", ".DS_Store"]
            let contents = try fm.contentsOfDirectory(atPath: folder.path)
            guard Set(contents).isSubset(of: known) else { throw Failure.unavailable }
            if fm.fileExists(atPath: area.path) { try fm.removeItem(at: area) }
            try fm.createDirectory(at: area, withIntermediateDirectories: false, attributes: protection)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try area.setResourceValues(flags)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: protection)
            try source.export(to: file, key: key)
            try JournalDatabase(folder: stage, key: key).close()
            let target = MediaVault(directory: stage.appending(path: "Media"), session: VaultSession(key))
            try media.copyContents(to: target)
            try Task.checkCancellation()
            _ = try media.session.read()
            try exchange(folder, stage)
        } catch {
            try? fm.removeItem(at: area)
            throw Failure.unavailable
        }

        // After this point the key for the new copy must be retained. Reopen
        // by the final path so SQLite never journals to the staging directory.
        source.close()
        do {
            let result = try JournalDatabase(folder: folder, key: key)
            if !holdingOriginal { try fm.removeItem(at: area) }
            return result
        } catch {
            throw Failure.committed
        }
    }
}

extension JournalStore {
    func protect(with key: SymmetricKey?) throws {
        guard session == nil else { throw JournalFailure.busy }
        let access = media.session
        if try access.read() == key { return }
        db = try LibraryProtection.convert(folder, source: db, media: media, to: key)
        db.access = access
        access.changeIfOpen(key)
        if access.locked { db.close() }
    }

    // Keep the ciphertext intact until the Keychain confirms removal.
    // Block access across the suspension so no write can land in the wrong copy.
    func removeProtection(removingKey: @Sendable () async throws -> Void) async throws {
        guard session == nil, try media.session.read() != nil else { throw JournalFailure.busy }
        let plain = try LibraryProtection.convert(folder, source: db, media: media, to: nil, holdingOriginal: true)
        media.session.lock()
        do {
            try Task.checkCancellation()
            try await removingKey()
        } catch {
            plain.close()
            try LibraryProtection.rollbackDisable(folder)
            throw error
        }
        db = plain
        db.access = media.session
        media.session.activate(nil)
        // Only the retired encrypted copy remains. Retry cleanup on next launch.
        try? FileManager.default.removeItem(at: LibraryProtection.workArea(folder))
    }

    func closeIfLocked() {
        if media.session.locked { db.close() }
    }

    func resume() throws {
        if db.closed {
            db = try LibraryProtection.open(folder, access: media.session)
            db.access = media.session
        }
    }
}
