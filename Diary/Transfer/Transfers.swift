import DiaryDomain
import Foundation

struct RestoreReport: Equatable, Sendable {
    var added = 0
    var unchanged = 0
    var repaired = 0
    var recoveryFingerprint: Data?
    var conflicts = [Day]()

    private var differences: String {
        guard !conflicts.isEmpty else { return "" }
        return "\n以下 \(conflicts.count) 天的内容或封存记录不同，已保留本机版本。\n"
            + conflicts.prefix(8).map(\.description).joined(separator: "、")
            + (conflicts.count > 8 ? "…" : "")
    }

    var message: String {
        "补入 \(added) 天，跳过 \(unchanged) 天相同的日记。" + differences
    }

    var repairMessage: String {
        "已补回 \(repaired) 份原件。日记和已有附件保持原样。" + differences
    }
}

enum ExportKind: String, CaseIterable, Identifiable, Sendable {
    case text = "纯文字"
    case originals = "文字和原始媒体"
    case pdf = "日记册 PDF"
    var id: Self { self }
}

struct ExportSelectionChanged: LocalizedError {
    let availableDays: [Day]
    var errorDescription: String? { "所选日记有缺失，请重新选择导出日期。" }
}

private extension LibraryIO {
    func readArchive<T: Sendable>(_ file: URL, restoring: Bool = false,
                                  _ body: @Sendable (URL) throws -> T) async throws -> T {
        // Only cancel() can cross executors. Foundation explicitly permits it
        // from any thread, including while a file provider has not replied.
        nonisolated(unsafe) let coordinator = NSFileCoordinator()
        func read() throws -> T {
            try Task.checkCancellation()
            let scope = file.startAccessingSecurityScopedResource()
            defer { if scope { file.stopAccessingSecurityScopedResource() } }
            var failure: NSError?
            var result: Result<T, Error>?
            coordinator.coordinate(readingItemAt: file, options: .withoutChanges, error: &failure) { source in
                result = Result {
                    try Task.checkCancellation()
                    return try body(source)
                }
            }
            // A committed restore wins a cancellation that arrives after the accessor.
            if let result { return try result.get() }
            try Task.checkCancellation()
            if let failure { throw failure }
            throw JournalFailure.invalid
        }
        return try await withTaskCancellationHandler {
            try restoring ? LibraryLog.restore.recordFailure(read) : read()
        } onCancel: { coordinator.cancel() }
    }
}

extension JournalStore {
    func verifyBackup(_ file: URL, password: String, progress: Progress? = nil) async throws -> BackupSummary {
        try db.checkAccess()
        guard let access = media.session.openID else { throw CancellationError() }
        return try await transferIO.readArchive(file) { [media] source in
            let permit = try media.borrowing(access)
            return try DiaryBackup.verify(from: source, password: password, session: permit.session, progress: progress)
        }
    }

    func backup(password: String, progress: Progress? = nil) async throws -> TransferFile {
        try requireMergedWriting()
        return try await makeDocument(progress: progress) { try $0.backup(password: password, progress: progress) }
    }

    func export(_ kind: ExportKind, days: Set<Day>, progress: Progress? = nil) async throws -> TransferFile {
        try await makeDocument(progress: progress) { try $0.export(kind, days: days, progress: progress) }
    }

    private func makeDocument(progress: Progress?,
                              _ write: @Sendable (TransferLibrary) throws -> TransferFile) async throws -> TransferFile {
        try db.checkAccess()
        guard session == nil, writing == nil, !db.writesReserved, !media.hasActiveWrites,
              let access = media.session.openID else { throw JournalFailure.busy }
        let version = try db.version
        beginTransfer()
        defer { endTransfer() }
        var cancelled: Bool { Task.isCancelled || progress?.isCancelled == true || media.session.openID != access }
        var pending: TransferFile?
        do {
            let file = try await transferIO.run { [folder, media] in
                let library = try TransferLibrary(folder: folder, media: media, access: access, writing: false)
                defer { library.db.close() }
                return try write(library)
            }
            // Each day releases its cursor. A move between two reads can duplicate
            // or omit a passage even when the writer used a different connection.
            pending = file
            guard try db.version == version else { throw JournalFailure.busy }
            if cancelled { throw CancellationError() }
            return file
        } catch {
            pending?.discardInBackground()
            if cancelled { throw CancellationError() }
            throw error
        }
    }

    func restore(_ file: URL, password: String, progress: Progress? = nil,
                 repairOnly: Bool = false) async throws -> RestoreReport {
        try db.checkAccess()
        guard writing == nil, canMaintainLibrary, !synchronizing, let access = media.session.openID else {
            throw JournalFailure.busy
        }
        let source = db
        beginTransfer()
        source.writesReserved = true
        restoreReaders = [:]
        defer {
            source.writesReserved = false
            endTransfer()
            restoreReaders?.values.forEach { $0.finish() }
            restoreReaders = nil
        }
        let report = try await transferIO.readArchive(file, restoring: true) { [folder, media] url in
            let library = try TransferLibrary(folder: folder, media: media, access: access, writing: true)
            defer { library.db.close() }
            let stage = try TransferFile(name: "Records", directory: true)
            defer { stage.discard() }
            let staging = MediaVault(directory: stage.file, session: library.media.session)
            return try library.restoreContents(of: url, password: password, staging: staging,
                                               progress: progress, repairOnly: repairOnly)
        }
        if report.added > 0 { db.didRestore() }
        return report
    }
}

private extension TransferLibrary {
    private func transferEntry(_ day: Day) throws -> JournalEntry {
        try Task.checkCancellation()
        guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
        return entry
    }

    func backup(password: String, progress: Progress? = nil) throws -> TransferFile {
        try LibraryLog.backup.recordFailure {
            let days = Array(try db.days().reversed())
            let result = try TransferFile(name: "日记-\(Day(.now)).diary")
            do {
                try DiaryBackup.write(count: days.count, media: media, password: password, to: result.file,
                                       progress: progress, expected: db.originalProof) { index in
                    let day = days[index]
                    do { return try transferEntry(day) }
                    catch JournalFailure.invalid, is DecodingError { throw BackupSourceIssue.entry(day) }
                }
                return result
            } catch {
                result.discard()
                throw error
            }
        }
    }

    func restoreContents(of source: URL, password: String, staging: MediaVault,
                         progress: Progress?, repairOnly: Bool) throws -> RestoreReport {
        var report = RestoreReport()
        var created = [URL]()
        try media.checkDirectory()
        var matching = Set<String>()
        var references: Set<String>?
        var independent = [String: AttachmentProof]()
        var measured = [String: AttachmentProof]()
        var verified = [String: LocalMediaStamp]()
        func check() throws {
            if Task.isCancelled || progress?.isCancelled == true { throw CancellationError() }
            try db.checkAccess()
        }
        func restore(_ entry: JournalEntry) throws {
            try check()
            var restored = entry
            restored.reinstating(over: try db.entry(entry.day), at: .now)
            try db.put(restored)
            report.added += 1
        }
        func perform() throws {
            let vault = media, database = db
            let select: ((String) throws -> Bool)? = repairOnly ? { name in
                try check()
                if matching.contains(name) { return try vault.isMissing(name) }
                // A move or a new caption can change every page in the
                // backup. In that case only a live reference AND a prior
                // local proof can identify a missing original independently.
                if references == nil { references = try database.mediaReferences(readUnindexed: true) }
                guard references?.contains(name) == true, try vault.isMissing(name),
                      let known = try database.originalProof(name) else { return false }
                independent[name] = known
                return true
            } : nil
            let files = try DiaryBackup.read(from: source, password: password, staging: staging,
                                             progress: progress, select: select, onStaged: {
                let name = $0.fileName
                measured[name] = $0
                if !repairOnly, try !vault.isMissing(name) {
                    let url = vault.directory.appendingPathComponent(name)
                    verified[name] = try LocalMediaStamp(url)
                    _ = try vault.proof(name, expected: $0, checking: check)
                }
            }, onVerified: {
                report.recoveryFingerprint = $0.recoveryFingerprint
            }, restore: repairOnly ? nil : restore) { entry in
                guard !entry.isEmpty else { return false }
                let current = try db.entry(entry.day)
                if let current, !current.isEmpty {
                    if current.matchesBackup(entry) || (repairOnly && current.matchesOriginals(in: entry)) {
                        report.unchanged += 1
                        if repairOnly { matching.formUnion(current.media.map(\.fileName)) }
                    } else {
                        report.conflicts.append(entry.day)
                    }
                    return repairOnly
                }
                return true
            }

            // Only publish after the authenticated terminator AND physical EOF.
            let fm = FileManager.default
            for from in files {
                try check()
                let name = from.lastPathComponent
                let to = media.directory.appendingPathComponent(name)
                let missing = try media.isMissing(name)
                if !missing && repairOnly { continue }
                guard let proof = measured[name] else { throw JournalFailure.invalid }
                // Differing pages may only contribute exact byte matches.
                // On matching pages a mismatch is damage and aborts the import.
                if let known = independent[name], known != proof { continue }
                try db.rememberOriginal(proof)
                if !missing {
                    guard try verified[name] == LocalMediaStamp(to) else { throw JournalFailure.invalid }
                } else {
                    try fm.createDirectory(at: media.directory, withIntermediateDirectories: true,
                                           attributes: [.protectionKey: FileProtectionType.complete])
                    try media.checkDirectory()
                    try fm.moveItem(at: from, to: to)
                    created.append(to)
                    if repairOnly { report.repaired += 1 }
                }
            }
            try check()
        }
        do {
            // Repair may record a missing original's proof, never a day or
            // a sync acknowledgement. Both paths roll back as a unit.
            try db.transaction(perform)
        } catch {
            for item in created { try? FileManager.default.removeItem(at: item) }
            throw error
        }
        if let progress { progress.completedUnitCount = progress.totalUnitCount }
        return report
    }

    private func exportOriginals(_ entry: JournalEntry, to folder: URL, progress: Progress?) throws {
        let files = entry.media
        try Data(entry.presentation.utf8).write(to: folder.appending(path: "日记.txt"),
                                                 options: [.withoutOverwriting, .completeFileProtection])
        guard !files.isEmpty else {
            progress?.completedUnitCount += 1
            return
        }
        let part = progress?.transferPart(Int64(files.count) + 1)
        part?.completedUnitCount += 1
        let output = MediaVault(directory: folder)
        for (index, asset) in files.enumerated() {
            try autoreleasepool {
                try Task.checkCancellation()
                if progress?.isCancelled == true { throw CancellationError() }
                // An original name never selects the output directory.
                let suffix = (asset.fileName as NSString).pathExtension
                let target = folder.appending(path: String(format: "%03d.", index + 1) + suffix)
                try media.withOriginal(asset.fileName, expected: db.originalProof(asset.fileName)) { size, read in
                    try output.write(target, size: size, durable: false, progress: part?.transferPart(Int64(clamping: size))) { count in
                        if progress?.isCancelled == true { throw CancellationError() }
                        return try read(count)
                    }
                }
            }
        }
    }

    func export(_ kind: ExportKind, days: Set<Day>, progress: Progress? = nil) throws -> TransferFile {
        func check() throws {
            try Task.checkCancellation()
            if progress?.isCancelled == true { throw CancellationError() }
            try db.checkAccess()
        }
        try check()
        let available = try db.days()
        let selected = available.reversed().filter(days.contains)
        guard selected.count == days.count else { throw ExportSelectionChanged(availableDays: available) }
        guard let first = selected.first, let last = selected.last else { throw JournalFailure.invalid }
        let title = selected.count == 1 ? first.description : "\(first) 至 \(last)"
        let suffix = kind == .pdf ? ".pdf" : kind == .text ? ".txt" : ""
        let result = try TransferFile(name: title + suffix, directory: kind == .originals)
        // The last unit belongs to closing and validating the output.
        progress?.totalUnitCount = Int64(selected.count) + 1
        do {
            switch kind {
            case .pdf:
                try DiaryPDF.write(count: selected.count, media: media, to: result.file,
                                   progress: progress) { index in
                    try check()
                    return try transferEntry(selected[index])
                }
            case .text:
                try Data().write(to: result.file, options: [.withoutOverwriting, .completeFileProtection])
                let output = try FileHandle(forWritingTo: result.file)
                defer { try? output.close() }
                for day in selected {
                    try autoreleasepool {
                        try check()
                        let entry = try transferEntry(day)
                        if day != first { try output.write(contentsOf: Data("\n\n\n".utf8)) }
                        try output.write(contentsOf: Data(entry.presentation.utf8))
                    }
                    progress?.completedUnitCount += 1
                }
                try output.close()
            case .originals:
                for day in selected {
                    try autoreleasepool {
                        try check()
                        var folder = result.file
                        if selected.count > 1 {
                            folder = folder.appending(path: day.description, directoryHint: .isDirectory)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                                   attributes: [.protectionKey: FileProtectionType.complete])
                        }
                        try exportOriginals(transferEntry(day), to: folder, progress: progress)
                    }
                }
            }
            try check()
            progress?.completedUnitCount += 1
            return result
        } catch {
            result.discardInBackground()
            throw error
        }
    }
}

private extension JournalEntry {
    var presentation: String {
        var fragments = [day.description]
        var number = 0
        for (after, parts) in [(false, passages), (true, late)] {
            guard !parts.isEmpty else { continue }
            if after { fragments.append(additionalTitle) }
            for p in parts {
                var lines = [String]()
                for block in p.blocks {
                    if block.kind == .text {
                        if !block.isEmpty { lines.append(block.text) }
                    } else {
                        for asset in block.assets {
                            number += 1
                            let suffix = (asset.fileName as NSString).pathExtension
                            lines.append("〔\(block.mediaLabel) \(String(format: "%03d.", number))\(suffix)〕")
                        }
                        if !block.caption.isEmpty { lines.append(block.caption) }
                    }
                }
                lines.append(p.fullSignature)
                fragments.append(lines.joined(separator: "\n"))
            }
        }
        return fragments.joined(separator: "\n\n")
    }
}
