import CryptoKit
import Foundation

/// Only the directory named Notebook is live. One same-volume swap changes
/// both the database and its attachments, even if the process exits mid-copy.
enum LibraryProtection {
    enum Failure: LocalizedError {
        case unavailable, committed, full, space(required: UInt64, available: UInt64)
        var errorDescription: String? {
            switch self {
            case .unavailable: "转换未完成，原件已保留。请确认有空间另存一份日记和附件，再重试。"
            case .full: "转换过程中存储空间已用完，原库已保留。请腾出空间后重试。"
            case .committed: "日记库已切换，请重新解锁以完成检查。"
            case let .space(required, available):
                "需临时使用约 \(LibraryUsage.label(required))，请再腾出 \(LibraryUsage.label(required - available)) 后重试。"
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
        try LibraryLog.database.recordFailure {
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
    }

    // Estimate the target generation. SQLite page encryption and the journal
    // need headroom. Media is written and verified one file at a time.
    private static func preflight(_ folder: URL, files: [URL], encrypt: Bool, progress: Progress?,
                                  availableBytes: UInt64?) throws -> UInt64 {
        let journal = try LibraryUsage.journalSize(folder)
        var required = journal + journal / 4 + (16 << 20)
        var attachments: UInt64 = 0
        for file in files {
            try Task.checkCancellation()
            if progress?.isCancelled == true { throw CancellationError() }
            let bytes = try FileFrames.regularSize(file)
            let target = try encrypt ? FileFrames.encryptedSize(bytes) : bytes
            required += (target + 4095) / 4096 * 4096
            attachments += bytes
        }
        let available: UInt64?
        if let availableBytes { available = availableBytes }
        else if let bytes = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            available = UInt64(clamping: bytes)
        } else {
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
            available = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value
        }
        if let available, required > available { throw Failure.space(required: required, available: available) }
        progress?.totalUnitCount = Int64(clamping: journal + 2 * attachments + 1)
        return journal
    }

    static func convert(_ folder: URL, source: JournalDatabase, media: MediaVault,
                        to key: SymmetricKey?, holdingOriginal: Bool = false,
                        progress: Progress? = nil, availableBytes: UInt64? = nil) throws -> JournalDatabase {
        try LibraryLog.protection.recordFailure {
            let fm = FileManager.default
            var area = workArea(folder)
            let stage = area.appending(path: key == nil ? "Disabling" : "Enabling", directoryHint: .isDirectory)
            let file = stage.appending(path: "Journal.sqlite")
            let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
            do {
                let known = LibraryUsage.databaseFiles + ["Media", ".DS_Store"]
                let contents = try fm.contentsOfDirectory(atPath: folder.path)
                guard Set(contents).isSubset(of: known) else { throw Failure.unavailable }
                if fm.fileExists(atPath: area.path) { try fm.removeItem(at: area) }
                let files = try media.storedFiles()
                let journal = try preflight(folder, files: files, encrypt: key != nil,
                                            progress: progress, availableBytes: availableBytes)
                try Task.checkCancellation()
                if progress?.isCancelled == true { throw CancellationError() }
                try fm.createDirectory(at: area, withIntermediateDirectories: false, attributes: protection)
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try area.setResourceValues(flags)
                try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: protection)
                try source.export(to: file, key: key)
                try JournalDatabase(folder: stage, key: key).close()
                let target = MediaVault(directory: stage.appending(path: "Media"), session: VaultSession(key))
                progress?.completedUnitCount = Int64(clamping: journal)
                try media.copyContents(to: target, files: files, progress: progress)
                guard !media.hasActiveWrites, Set(files) == Set(try media.storedFiles()) else { throw Failure.unavailable }
                _ = try media.session.read()
                progress?.isCancellable = false
                try Task.checkCancellation()
                if progress?.isCancelled == true { throw CancellationError() }
                try exchange(folder, stage)
            } catch {
                try? fm.removeItem(at: area)
                if error is CancellationError { throw CancellationError() }
                if (error as? CocoaError)?.code == .fileWriteOutOfSpace ||
                    (error as? POSIXError)?.code == .ENOSPC { throw Failure.full }
                if let reason = error as? Failure { throw reason }
                throw Failure.unavailable
            }

            // After this point the key for the new copy must be retained. Reopen
            // by the final path so SQLite never journals to the staging directory.
            source.close()
            do {
                let result = try JournalDatabase(folder: folder, key: key)
                if !holdingOriginal { try fm.removeItem(at: area) }
                if let progress { progress.completedUnitCount = progress.totalUnitCount }
                return result
            } catch {
                throw Failure.committed
            }
        }
    }
}

extension JournalStore {
    func protect(with key: SymmetricKey?, progress: Progress? = nil) throws {
        guard canMaintainLibrary else { throw JournalFailure.busy }
        let access = media.session
        if try access.read() == key { return }
        try requireMergedWriting()
        db = try LibraryProtection.convert(folder, source: db, media: media, to: key, progress: progress)
        db.access = access
        access.changeIfOpen(key)
        if access.locked { db.close() }
    }

    // Keep the ciphertext intact until the Keychain confirms removal.
    // Block access across the suspension so no write can land in the wrong copy.
    func removeProtection(progress: Progress? = nil, removingKey: @Sendable () async throws -> Void) async throws {
        guard canMaintainLibrary, try media.session.read() != nil else { throw JournalFailure.busy }
        try requireMergedWriting()
        let plain = try LibraryProtection.convert(folder, source: db, media: media, to: nil,
                                                  holdingOriginal: true, progress: progress)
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
