import CryptoKit
import DiaryDomain
import Foundation

/// Only the directory named Notebook is live. One same-volume swap changes
/// both the database and its attachments, even if the process exits mid-copy.
enum LibraryProtection {
    enum Failure: LocalizedError {
        case unavailable, interruptedEnable, committed, full, space(required: UInt64, available: UInt64)
        var errorDescription: String? {
            switch self {
            case .unavailable: "转换未完成，原件已保留。请确认有空间另存一份日记和附件，再重试。"
            case .interruptedEnable: "上次加锁未完成，原日记库仍未加密。"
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

    private static func isPlain(_ file: URL) throws -> Bool {
        guard try FileFrames.regularSize(file) >= 16 else { throw JournalFailure.invalid }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        return try input.read(upToCount: 16) == Data("SQLite format 3\0".utf8)
    }

    // A failed disable has an encrypted original. Only its rollback path may
    // touch that generation, even if the live database has a SQLite header.
    static func checkInterruptedEnable(_ folder: URL) throws {
        let area = workArea(folder)
        if FileManager.default.fileExists(atPath: area.path) {
            guard try FileManager.default.contentsOfDirectory(atPath: area.path).allSatisfy({ $0 == "Enabling" }) else {
                throw Failure.unavailable
            }
        }
        guard try isPlain(folder.appending(path: "Journal.sqlite")) else { throw Failure.unavailable }
    }

    static func claim(_ folder: URL) throws -> DirectoryLease {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            guard !fm.fileExists(atPath: workArea(folder).path) else { throw Failure.unavailable }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
        }
        return try DirectoryLease(folder)
    }

    static func open(_ folder: URL, access: VaultSession, lease held: DirectoryLease? = nil) throws -> JournalDatabase {
        try LibraryLog.database.recordFailure {
            let key = try access.read()
            let fm = FileManager.default
            let area = workArea(folder)
            let file = folder.appending(path: "Journal.sqlite")
            var lease = try held ?? claim(folder)
            let pending = fm.fileExists(atPath: area.path)
            // A live conversion owns both directories. Only a later opener
            // after an interruption may recover or discard the other copy.
            if pending { try lease.reserve() }
            let exists = fm.fileExists(atPath: file.path)
            let attachments = folder.appending(path: "Media")
            guard exists || (!pending && !fm.fileExists(atPath: attachments.path)) else { throw Failure.unavailable }
            if exists {
                let plain = try isPlain(file)
                if plain, let key {
                    let previous = area.appending(path: "Disabling")
                    if pending, fm.fileExists(atPath: previous.appending(path: "Journal.sqlite").path) {
                        // Killed between the swap and deletion of the Keychain item.
                        let original = try DirectoryLease(previous, exclusive: true)
                        try JournalDatabase(folder: previous, key: key, lease: original).close()
                        try withExtendedLifetime(lease) { try rollbackDisable(folder) }
                        lease = original
                    } else {
                        // Never start an uninterruptible full-library copy on launch.
                        throw Failure.interruptedEnable
                    }
                } else if !plain && key == nil {
                    throw JournalFailure.storage("本机缺少此日记库的解锁凭据。原件已保留，请在原设备上导出 .diary 备份。")
                }
            }
            let database = try JournalDatabase(folder: folder, key: key, lease: lease)
            // Only discard the other generation after the live one authenticates.
            if pending, fm.fileExists(atPath: area.path) { try fm.removeItem(at: area) }
            if pending { try lease.share() }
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
        let lease = try source.reserveDirectory()
        defer { source.finishMaintenance(lease) }
        let version = try source.version
        let stage = try prepare(folder, source: source, media: media, to: key,
                                progress: progress, availableBytes: availableBytes)
        let result = try commit(stage, folder: folder, source: source, version: version, media: media, to: key,
                                holdingOriginal: holdingOriginal, progress: progress)
        if let held = result.lease {
            result.finishMaintenance(held)
            if result.closed { throw Failure.committed }
        }
        return result
    }

    fileprivate static func prepare(_ folder: URL, source: JournalDatabase, media: MediaVault,
                                    to key: SymmetricKey?, progress: Progress?, availableBytes: UInt64? = nil) throws -> URL {
        try LibraryLog.protection.recordFailure {
            let fm = FileManager.default
            var area = workArea(folder)
            let stage = area.appending(path: key == nil ? "Disabling" : "Enabling", directoryHint: .isDirectory)
            let file = stage.appending(path: "Journal.sqlite")
            let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
            do {
                let known = LibraryUsage.databaseFiles + ["Media", ".DS_Store", FolderWriter.name]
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
                // The worker opens the source without SQLITE_OPEN_CREATE.
                try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtection])
                try source.export(to: file, key: key)
                try JournalDatabase(folder: stage, key: key).close()
                // Keep the device-only nonce's inode across the directory swap.
                if contents.contains(FolderWriter.name) {
                    let receipt = folder.appending(path: FolderWriter.name)
                    guard try FileFrames.regularSize(receipt) == 36 else { throw Failure.unavailable }
                    try fm.linkItem(at: receipt, to: stage.appending(path: FolderWriter.name))
                }
                let target = MediaVault(directory: stage.appending(path: "Media"), session: VaultSession(key))
                progress?.completedUnitCount = Int64(clamping: journal)
                try media.copyContents(to: target, files: files, progress: progress)
                guard !media.hasActiveWrites, Set(files) == Set(try media.storedFiles()) else { throw Failure.unavailable }
                _ = try media.session.read()
                try Task.checkCancellation()
                if progress?.isCancelled == true { throw CancellationError() }
                return stage
            } catch {
                try? fm.removeItem(at: area)
                if error is CancellationError { throw CancellationError() }
                if (error as? CocoaError)?.code == .fileWriteOutOfSpace ||
                    (error as? POSIXError)?.code == .ENOSPC { throw Failure.full }
                if let reason = error as? Failure { throw reason }
                throw Failure.unavailable
            }

        }
    }

    fileprivate static func commit(_ stage: URL, folder: URL, source: JournalDatabase,
                                   version: JournalDatabase.Version, media: MediaVault,
                                   to key: SymmetricKey?, holdingOriginal: Bool = false,
                                   progress: Progress?) throws -> JournalDatabase {
        try LibraryLog.protection.recordFailure {
            let area = workArea(folder)
            let fm = FileManager.default
            let destination: DirectoryLease
            do {
                destination = try DirectoryLease(stage, exclusive: true)
                guard try source.version == version else { throw JournalFailure.busy }
                _ = try media.session.read()
                guard !media.hasActiveWrites else { throw Failure.unavailable }
                progress?.isCancellable = false
                try Task.checkCancellation()
                if progress?.isCancelled == true { throw CancellationError() }
                try exchange(folder, stage)
            } catch {
                try? fm.removeItem(at: area)
                throw error
            }
            // After this point the key for the new copy must be retained. Reopen
            // by the final path so SQLite never journals to the staging directory.
            source.close()
            do {
                let result = try JournalDatabase(folder: folder, key: key, lease: destination)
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
    // Keep only the short, irreversible exchange on the store. The worker
    // owns a separate connection and never publishes the prepared folder.
    private func prepareConversion(to key: SymmetricKey?, progress: Progress?, lease: DirectoryLease) async throws -> URL {
        try db.checkAccess()
        guard let id = media.session.openID else { throw CancellationError() }
        let source = db
        let stage = try await transferIO.run { [folder, media] in
            let library = try TransferLibrary(folder: folder, media: media, access: id, writing: true, lease: lease)
            defer { library.db.close() }
            return try LibraryProtection.prepare(folder, source: library.db, media: library.media,
                                                 to: key, progress: progress)
        }
        guard media.session.openID == id, source === db, !Task.isCancelled, progress?.isCancelled != true else {
            try? FileManager.default.removeItem(at: LibraryProtection.workArea(folder))
            throw CancellationError()
        }
        return stage
    }

    func protect(with key: SymmetricKey, progress: Progress? = nil, continuing: Bool = false,
                 persist: @Sendable () async throws -> Void) async throws {
        guard canMaintainLibrary, try media.session.read() == nil else { throw JournalFailure.busy }
        let source = db
        let lease = try source.reserveDirectory()
        defer { source.finishMaintenance(lease) }
        let version = try db.version
        if continuing {
            // Locked visits are already encrypted to this same master. Keep
            // them out of the plaintext source until after the successful swap.
            try LibraryProtection.checkInterruptedEnable(folder)
            guard try RecordingDraft.pending(in: folder).isEmpty else { throw JournalFailure.storage(Self.pendingNotice) }
        } else {
            try requireMergedWriting()
        }
        let access = media.session
        beginTransfer()
        source.writesReserved = true
        defer { source.writesReserved = false; endTransfer() }
        let stage = try await prepareConversion(to: key, progress: progress, lease: lease)
        do {
            guard try source.version == version else { throw JournalFailure.busy }
            try access.freeze()
            defer { access.thaw() }
            try await persist()
        } catch {
            try? FileManager.default.removeItem(at: LibraryProtection.workArea(folder))
            throw error
        }
        db = try LibraryProtection.commit(stage, folder: folder, source: db, version: version,
                                          media: media, to: key, progress: progress)
        db.access = access
        access.changeIfOpen(key)
        if access.locked { db.close() }
        else if let held = db.lease {
            db.finishMaintenance(held)
            if db.closed { throw LibraryProtection.Failure.committed }
        }
    }

    // Keep the ciphertext intact until the Keychain confirms removal.
    // Block access across the suspension so no write can land in the wrong copy.
    func removeProtection(progress: Progress? = nil, recovery: Data? = nil,
                          removingKey: @Sendable () async throws -> Void) async throws {
        guard canMaintainLibrary, try media.session.read() != nil else { throw JournalFailure.busy }
        let source = db
        let lease = try source.reserveDirectory()
        defer { source.finishMaintenance(lease) }
        try requireMergedWriting()
        if let recovery { try registerRecovery(recovery, replacing: true) }
        let version = try db.version
        beginTransfer()
        source.writesReserved = true
        defer { source.writesReserved = false; endTransfer() }
        let stage = try await prepareConversion(to: nil, progress: progress, lease: lease)
        let plain = try LibraryProtection.commit(stage, folder: folder, source: db, version: version, media: media, to: nil,
                                                 holdingOriginal: true, progress: progress)
        media.session.lock()
        do {
            try Task.checkCancellation()
            try await removingKey()
        } catch {
            let replacement = plain.lease
            defer { withExtendedLifetime(replacement) {} }
            plain.close()
            try LibraryProtection.rollbackDisable(folder)
            throw error
        }
        db = plain
        db.access = media.session
        media.session.activate(nil)
        // Only the retired encrypted copy remains. Retry cleanup on next launch.
        try? FileManager.default.removeItem(at: LibraryProtection.workArea(folder))
        if let held = plain.lease { plain.finishMaintenance(held) }
    }

    func closeIfLocked() {
        if media.session.locked { db.close() }
    }

    func resume(lease: DirectoryLease? = nil) async throws {
        if db.closed && db.writesReserved { await transferIO.barrier() }
        if db.closed {
            db = try LibraryProtection.open(folder, access: media.session, lease: lease)
            db.access = media.session
        }
    }
}
